import Foundation
import AppKit
import ApplicationServices

/// 手游键鼠映射核心引擎：
/// - 使用 macOS CGEventTap（需要辅助功能权限）在游戏窗口获得焦点时低延迟拦截键盘按键
/// - 实时驱动 WASD 8方向平滑摇杆（Slot 0）+ 多技能并发触发（Slot 1..9）+ 连点器
/// - 自动吞掉已映射按键事件，避免误触安卓系统默认快捷键
@MainActor
final class KeymapEngine: ObservableObject {
    @Published var isActive: Bool = false
    @Published var isEditMode: Bool = false
    @Published var activeProfile: KeymapProfile = KeymapProfile.builtInPresets[0]
    @Published var pressedControlIDs: Set<String> = []
    @Published var joystickVector: CGVector = .zero
    @Published var hasAccessibilityPermission: Bool = false
    @Published var statusMessage: String = "未开启"

    private let touchInjector = TouchInjector()
    private var syncedInjectors: [Int: TouchInjector] = [:] // 多开同步器：额外从机端口 -> 触控通道
    private let windowTracker = EmulatorWindowTracker()
    private let adbService = ADBService()

    private var eventTap: CFMachPort?
    private var runLoopSource: CFRunLoopSource?
    private var rapidTimers: [String: Timer] = [:]
    private var geometryTimer: Timer?

    private var targetSerial: String?
    private var targetPort: Int?
    private var targetAvdHint: String?
    private var hasFetchedAxisBounds = false
    private var isFetchingGeometry = false
    private var lastADBGeometryPoll: Date = .distantPast
    private var cachedMaxX: Int = 32767
    private var cachedMaxY: Int = 32767

    // 摇杆状态（固定使用 Slot 0）
    private var pressedWASD: Set<UInt16> = []
    private var isJoystickDown = false
    private var controlSlotMap: [String: Int] = [:]

    var onWindowFrameChanged: ((EmulatorWindowTracker.TrackedWindow?) -> Void)?

    init() {
        checkAccessibilityPermission(prompt: false)
    }

    @discardableResult
    func checkAccessibilityPermission(prompt: Bool) -> Bool {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        let options = [key: prompt] as CFDictionary
        let trusted = AXIsProcessTrustedWithOptions(options)
        hasAccessibilityPermission = trusted
        return trusted
    }

    func start(
        serial: String,
        consolePort: Int,
        avdHint: String,
        profile: KeymapProfile,
        syncPorts: [Int] = []
    ) {
        stop()
        self.targetSerial = serial
        self.targetPort = consolePort
        self.targetAvdHint = avdHint
        self.activeProfile = profile
        self.hasFetchedAxisBounds = false
        self.isFetchingGeometry = false
        self.lastADBGeometryPoll = .distantPast
        assignSlots(for: profile)

        guard checkAccessibilityPermission(prompt: true) else {
            statusMessage = "请先在「系统设置 -> 隐私与安全性 -> 辅助功能」中授权 DroidBox 后重试"
            return
        }

        touchInjector.connect(port: consolePort) { [weak self] ok, msg in
            Task { @MainActor in
                let syncNote = syncPorts.isEmpty ? "" : "（同步 \(syncPorts.count) 台分身）"
                self?.statusMessage = msg + syncNote
                if !ok {
                    self?.isActive = false
                }
            }
        }

        for p in syncPorts where p != consolePort {
            let inj = TouchInjector()
            inj.connect(port: p)
            syncedInjectors[p] = inj
        }

        refreshGeometryAndWindow()
        installEventTap()
        isActive = true

        // 定时同步屏幕旋转方向与模拟器窗口位置（每 0.4s）
        geometryTimer = Timer.scheduledTimer(withTimeInterval: 0.4, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.refreshGeometryAndWindow()
            }
        }
    }

    func updateSyncPorts(_ syncPorts: [Int]) {
        guard isActive, let primary = targetPort else { return }
        let desired = Set(syncPorts.filter { $0 != primary })
        for (port, inj) in syncedInjectors where !desired.contains(port) {
            inj.disconnect()
            syncedInjectors.removeValue(forKey: port)
        }
        for port in desired where syncedInjectors[port] == nil {
            let inj = TouchInjector()
            inj.connect(port: port)
            syncedInjectors[port] = inj
        }
    }

    func updateProfile(_ profile: KeymapProfile) {
        self.activeProfile = profile
        assignSlots(for: profile)
    }

    func stop() {
        geometryTimer?.invalidate()
        geometryTimer = nil
        for (_, t) in rapidTimers { t.invalidate() }
        rapidTimers.removeAll()
        removeEventTap()
        touchInjector.disconnect()
        for (_, inj) in syncedInjectors { inj.disconnect() }
        syncedInjectors.removeAll()
        pressedWASD.removeAll()
        pressedControlIDs.removeAll()
        joystickVector = .zero
        isJoystickDown = false
        isActive = false
        statusMessage = "已关闭"
        onWindowFrameChanged?(nil)
    }

    private func assignSlots(for profile: KeymapProfile) {
        controlSlotMap.removeAll()
        var nextSlot = 1
        for ctrl in profile.controls {
            if ctrl.kind == .joystick {
                controlSlotMap[ctrl.id] = 0
            } else {
                controlSlotMap[ctrl.id] = min(nextSlot, 9)
                nextSlot += 1
            }
        }
    }

    private func refreshGeometryAndWindow() {
        let tracked = windowTracker.findEmulatorWindow(matchingName: targetAvdHint)
        onWindowFrameChanged?(tracked)

        // 窗口坐标每 0.4s 纯本地追踪，但 ADB 旋转角限流为每 2.5s 且防重入（轴最大值仅启动时读取一次），杜绝高频子进程堆积
        guard let serial = targetSerial, !isFetchingGeometry else { return }
        let now = Date()
        guard !hasFetchedAxisBounds || now.timeIntervalSince(lastADBGeometryPoll) >= 2.5 else { return }
        isFetchingGeometry = true
        lastADBGeometryPoll = now
        let needAxisBounds = !hasFetchedAxisBounds

        Task {
            defer { self.isFetchingGeometry = false }
            if needAxisBounds {
                let geo = await adbService.fetchTouchGeometry(serial: serial)
                self.cachedMaxX = geo.maxX
                self.cachedMaxY = geo.maxY
                self.hasFetchedAxisBounds = true
                touchInjector.updateGeometry(maxX: geo.maxX, maxY: geo.maxY, rotation: geo.rotation)
                for (_, inj) in syncedInjectors {
                    inj.updateGeometry(maxX: geo.maxX, maxY: geo.maxY, rotation: geo.rotation)
                }
            } else {
                // 仅轻量查询旋转角，不再反复跑重型的 `getevent -lp`
                let rotRes = await ShellRunner.run(
                    executable: DroidBoxPaths.adbPath.path,
                    arguments: ["-s", serial, "shell", "dumpsys window displays | grep -E 'SurfaceOrientation|mCurrentOrientation|rotation=' | head -n 4"]
                )
                var rotation = 0
                let patterns = [#"SurfaceOrientation:\s*([0-3])"#, #"mCurrentOrientation=([0-3])"#, #"rotation\s*([0-3])"#, #"rotation=([0-3])"#]
                for pat in patterns {
                    if let m = rotRes.stdout.range(of: pat, options: .regularExpression),
                       let digit = rotRes.stdout[m].last, let val = Int(String(digit)) {
                        rotation = val
                        break
                    }
                }
                touchInjector.updateGeometry(maxX: self.cachedMaxX, maxY: self.cachedMaxY, rotation: rotation)
                for (_, inj) in syncedInjectors {
                    inj.updateGeometry(maxX: self.cachedMaxX, maxY: self.cachedMaxY, rotation: rotation)
                }
            }
        }
    }

    private func broadcastTouchDown(slot: Int, nx: Double, ny: Double) {
        touchInjector.touchDown(slot: slot, normalizedX: nx, normalizedY: ny)
        for (_, inj) in syncedInjectors {
            inj.touchDown(slot: slot, normalizedX: nx, normalizedY: ny)
        }
    }

    private func broadcastTouchMove(slot: Int, nx: Double, ny: Double) {
        touchInjector.touchMove(slot: slot, normalizedX: nx, normalizedY: ny)
        for (_, inj) in syncedInjectors {
            inj.touchMove(slot: slot, normalizedX: nx, normalizedY: ny)
        }
    }

    private func broadcastTouchUp(slot: Int) {
        touchInjector.touchUp(slot: slot)
        for (_, inj) in syncedInjectors {
            inj.touchUp(slot: slot)
        }
    }

    // MARK: - 全局低延迟键盘事件拦截（仅在模拟器窗口置顶且非编辑模式时生效）

    private func installEventTap() {
        let mask = (1 << CGEventType.keyDown.rawValue) | (1 << CGEventType.keyUp.rawValue)
        let refcon = Unmanaged.passUnretained(self).toOpaque()

        let callback: CGEventTapCallBack = { _, type, event, userInfo in
            guard let userInfo else { return Unmanaged.passUnretained(event) }
            let engine = Unmanaged<KeymapEngine>.fromOpaque(userInfo).takeUnretainedValue()

            if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
                if let tap = engine.eventTap {
                    CGEvent.tapEnable(tap: tap, enable: true)
                }
                return Unmanaged.passUnretained(event)
            }

            let keyCode = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
            let isAutoRepeat = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
            let isDown = (type == .keyDown)

            let shouldConsume = engine.handleKeyEventSync(keyCode: keyCode, isDown: isDown, isAutoRepeat: isAutoRepeat)
            return shouldConsume ? nil : Unmanaged.passUnretained(event)
        }

        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap,
            place: .headInsertEventTap,
            options: .defaultTap,
            eventsOfInterest: CGEventMask(mask),
            callback: callback,
            userInfo: refcon
        ) else {
            statusMessage = "无法创建按键监听，请确认已开启辅助功能权限"
            return
        }

        self.eventTap = tap
        let source = CFMachPortCreateRunLoopSource(kCFAllocatorDefault, tap, 0)
        self.runLoopSource = source
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
    }

    private func removeEventTap() {
        if let tap = eventTap {
            CGEvent.tapEnable(tap: tap, enable: false)
        }
        if let source = runLoopSource {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), source, .commonModes)
        }
        eventTap = nil
        runLoopSource = nil
    }

    /// 运行在 Main RunLoop 上的极速按键分发
    private func handleKeyEventSync(keyCode: UInt16, isDown: Bool, isAutoRepeat: Bool) -> Bool {
        guard isActive, !isEditMode else { return false }

        // 仅当 Android 手机画面窗口（DroidBox Phone / scrcpy 或原生 Emulator）处于前台时才拦截映射，避免影响其他软件打字！
        let frontApp = NSWorkspace.shared.frontmostApplication
        let frontBundleId = frontApp?.bundleIdentifier?.lowercased() ?? ""
        let frontName = frontApp?.localizedName?.lowercased() ?? ""
        let isEmulatorFocused = frontBundleId == "com.droidbox.display" ||
                                frontName.contains("droidbox phone") ||
                                frontName.contains("droidboxdisplay") ||
                                frontName.contains("scrcpy") ||
                                frontName.contains("qemu") ||
                                frontName.contains("emulator") ||
                                frontName.contains("android")
        guard isEmulatorFocused else { return false }

        // 1. 检查 WASD 虚拟摇杆
        if let joystick = activeProfile.controls.first(where: { $0.kind == .joystick }),
           [KeymapProfile.MacKeyCode.w, KeymapProfile.MacKeyCode.a, KeymapProfile.MacKeyCode.s, KeymapProfile.MacKeyCode.d].contains(keyCode) {
            if isAutoRepeat { return true }
            if isDown {
                pressedWASD.insert(keyCode)
            } else {
                pressedWASD.remove(keyCode)
            }
            updateJoystickState(joystick)
            return true
        }

        // 2. 检查单点 / 连点技能按键
        if let ctrl = activeProfile.controls.first(where: { $0.kind != .joystick && $0.keyCode == keyCode }) {
            if isAutoRepeat { return true }
            let slot = controlSlotMap[ctrl.id] ?? 1
            if ctrl.kind == .tapKey {
                if isDown {
                    pressedControlIDs.insert(ctrl.id)
                    broadcastTouchDown(slot: slot, nx: ctrl.normalizedX, ny: ctrl.normalizedY)
                } else {
                    pressedControlIDs.remove(ctrl.id)
                    broadcastTouchUp(slot: slot)
                }
            } else if ctrl.kind == .rapidTap {
                if isDown {
                    pressedControlIDs.insert(ctrl.id)
                    startRapidTap(control: ctrl, slot: slot)
                } else {
                    pressedControlIDs.remove(ctrl.id)
                    stopRapidTap(controlId: ctrl.id, slot: slot)
                }
            }
            return true
        }

        return false
    }

    private func updateJoystickState(_ joystick: KeymapControl) {
        var dx: Double = 0
        var dy: Double = 0
        if pressedWASD.contains(KeymapProfile.MacKeyCode.a) { dx -= 1 }
        if pressedWASD.contains(KeymapProfile.MacKeyCode.d) { dx += 1 }
        if pressedWASD.contains(KeymapProfile.MacKeyCode.w) { dy -= 1 }
        if pressedWASD.contains(KeymapProfile.MacKeyCode.s) { dy += 1 }

        if dx == 0 && dy == 0 {
            joystickVector = .zero
            pressedControlIDs.remove(joystick.id)
            if isJoystickDown {
                broadcastTouchUp(slot: 0)
                isJoystickDown = false
            }
            return
        }

        // 归一化斜向向量（45° 对角线移动速度与正方向一致）
        let len = sqrt(dx * dx + dy * dy)
        let ux = dx / len
        let uy = dy / len
        joystickVector = CGVector(dx: ux, dy: uy)
        pressedControlIDs.insert(joystick.id)

        // 横屏宽高比修正：X 半径适当缩放，保证视觉圆盘推动轨迹自然
        let targetX = joystick.normalizedX + ux * joystick.radius * 0.65
        let targetY = joystick.normalizedY + uy * joystick.radius

        if !isJoystickDown {
            // 先落在圆心再快速滑向目标方向，确保各类手游摇杆 100% 触发拖拽判定
            broadcastTouchDown(slot: 0, nx: joystick.normalizedX, ny: joystick.normalizedY)
            isJoystickDown = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.012) { [weak self] in
                guard let self, self.isJoystickDown else { return }
                self.broadcastTouchMove(slot: 0, nx: targetX, ny: targetY)
            }
        } else {
            broadcastTouchMove(slot: 0, nx: targetX, ny: targetY)
        }
    }

    private func startRapidTap(control: KeymapControl, slot: Int) {
        stopRapidTap(controlId: control.id, slot: slot)
        let interval = 1.0 / max(2.0, min(25.0, control.rapidHz))

        let fireOnce = { [weak self] in
            self?.broadcastTouchDown(slot: slot, nx: control.normalizedX, ny: control.normalizedY)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.025) {
                self?.broadcastTouchUp(slot: slot)
            }
        }
        fireOnce()
        rapidTimers[control.id] = Timer.scheduledTimer(withTimeInterval: interval, repeats: true) { _ in
            fireOnce()
        }
    }

    private func stopRapidTap(controlId: String, slot: Int) {
        rapidTimers[controlId]?.invalidate()
        rapidTimers.removeValue(forKey: controlId)
        broadcastTouchUp(slot: slot)
    }
}
