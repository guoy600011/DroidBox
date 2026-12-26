import Foundation

/// 拟人化触控执行结果（返回给 AI 操控接口与审计日志）
struct HumanizedTouchResult: Sendable {
    let success: Bool
    let engine: String      // "uinput_kernel_humanized" | "touch_bridge_humanized" | "adb_input_fallback"
    let actualX: Int
    let actualY: Int
    let detail: String
}

/// 面向真机与虚拟机的三层免 Root 拟人化触控引擎：
/// - Tier 1（主力）：Android 11~17 原生 `/system/bin/uinput` 持久内核触摸屏通道（`goodix_ts` / I2C / `INPUT_PROP_DIRECT`）
///   → 零 Root、正数真实 `deviceId`、Android InputDispatcher 无 `INJECTED` 标记！
///   → 高斯落点偏移 + 动态压感曲线 + 手指接触面积 + 指尖微抖 + 三次贝塞尔弧线缓入缓出滑动
/// - Tier 2（降级）：内置 `touch_bridge.dex` (`app_process`)，兼容 Android 10 或阉割 uinput 的 ROM，仍保留完整曲线与压感
/// - Tier 3（兜底）：原生 `adb shell input`
final class HumanizedTouchEngine: @unchecked Sendable {

    /// 单台设备的持久 uinput 内核触摸屏会话（避免每次点击反复注册/注销虚拟设备）
    private final class UInputSession: @unchecked Sendable {
        let serial: String
        let physWidth: Int
        let physHeight: Int
        let process: Process
        let stdinHandle: FileHandle
        let stdoutHandle: FileHandle
        let queue: DispatchQueue
        var trackingId: Int = 100
        var syncCounter: Int = 0
        var isAlive: Bool = true
        var lastUsedAt: Date = Date()

        init(
            serial: String,
            physWidth: Int,
            physHeight: Int,
            process: Process,
            stdinHandle: FileHandle,
            stdoutHandle: FileHandle
        ) {
            self.serial = serial
            self.physWidth = physWidth
            self.physHeight = physHeight
            self.process = process
            self.stdinHandle = stdinHandle
            self.stdoutHandle = stdoutHandle
            self.queue = DispatchQueue(label: "com.droidbox.uinput.\(serial)", qos: .userInitiated)
        }

        func nextTrackingId() -> Int {
            trackingId += 1
            if trackingId > 60000 { trackingId = 100 }
            return trackingId
        }

        func nextSyncToken() -> String {
            syncCounter += 1
            return "dbx_\(syncCounter)"
        }

        func close() {
            isAlive = false
            try? stdinHandle.close()
            if process.isRunning {
                process.terminate()
            }
        }
    }

    private var sessions: [String: UInputSession] = [:]
    private var uinputUnsupportedSerials: Set<String> = []
    private let sessionsLock = NSLock()

    private var adbPath: String { DroidBoxPaths.adbPath.path }

    // MARK: - 生命周期管理

    func stopAll() {
        let all = sessionsLock.withLock { () -> [UInputSession] in
            let vals = Array(sessions.values)
            sessions.removeAll()
            return vals
        }
        for s in all {
            s.close()
        }
    }

    func resetDevice(_ serial: String) {
        let old = sessionsLock.withLock { () -> UInputSession? in
            uinputUnsupportedSerials.remove(serial)
            return sessions.removeValue(forKey: serial)
        }
        old?.close()
    }

    /// 检测目标设备可用的拟人触控通道级别（用于防风控环境体检，不触发屏幕触摸）
    func probeTouchChannel(serial: String) async -> (tier: String, label: String, hasKernelUInput: Bool) {
        let res = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "[ -x /system/bin/uinput ] && [ -w /dev/uinput ] && echo UINPUT_OK || echo UINPUT_NO"]
        )
        if res.stdout.contains("UINPUT_OK") {
            return ("uinput_kernel_humanized", "内核级 uinput 触摸屏（免 Root · 无 INJECTED 标记 · 正数 deviceId）", true)
        }
        if locateTouchBridgeDex() != nil {
            return ("touch_bridge_humanized", "TouchBridge 拟人通道（免 Root · 贝塞尔曲线 + 压感模型）", false)
        }
        return ("adb_input_fallback", "基础 adb input 通道", false)
    }

    // MARK: - 拟人点击 / 长按

    func performTap(
        serial: String,
        x: Double,
        y: Double,
        bounds: [Int]? = nil,
        screenWidth: Int,
        screenHeight: Int,
        rotation: Int = 0,
        longPressMs: Int = 0,
        humanized: Bool = true
    ) async -> HumanizedTouchResult {
        // 1. 计算带自然偏移的落点（绝不每次像素级精准命中控件正中心）
        let (targetX, targetY) = humanized
            ? computeHumanLandingPoint(x: x, y: y, bounds: bounds, screenWidth: screenWidth, screenHeight: screenHeight)
            : (clampCoord(x, maxVal: screenWidth - 1), clampCoord(y, maxVal: screenHeight - 1))

        let dwellMs: Int
        if longPressMs >= 200 {
            dwellMs = min(longPressMs + (humanized ? Int.random(in: -25...45) : 0), 5000)
        } else {
            dwellMs = humanized ? Int.random(in: 62...138) : 45
        }

        // 2. 非拟人模式直接快速下发
        if !humanized {
            let res: ShellResult
            if longPressMs >= 200 {
                res = await ShellRunner.run(executable: adbPath, arguments: [
                    "-s", serial, "shell", "input", "swipe",
                    "\(targetX)", "\(targetY)", "\(targetX)", "\(targetY)", "\(dwellMs)"
                ])
            } else {
                res = await ShellRunner.run(executable: adbPath, arguments: [
                    "-s", serial, "shell", "input", "tap", "\(targetX)", "\(targetY)"
                ])
            }
            return HumanizedTouchResult(
                success: res.isSuccess,
                engine: "adb_input_direct",
                actualX: targetX,
                actualY: targetY,
                detail: "direct tap (\(targetX), \(targetY))"
            )
        }

        // 3. Tier 1：内核级持久 uinput 触摸屏注入（无 INJECTED 标记、正数 deviceId）
        let physW = min(screenWidth, screenHeight)
        let physH = max(screenWidth, screenHeight)
        if let ok = await tryUInputTap(
            serial: serial,
            displayX: Double(targetX),
            displayY: Double(targetY),
            displayW: screenWidth,
            displayH: screenHeight,
            physW: physW,
            physH: physH,
            rotation: rotation,
            dwellMs: dwellMs
        ), ok {
            return HumanizedTouchResult(
                success: true,
                engine: "uinput_kernel_humanized",
                actualX: targetX,
                actualY: targetY,
                detail: "uinput tap (\(targetX),\(targetY)) dwell=\(dwellMs)ms"
            )
        }

        // 4. Tier 2：TouchBridge.dex (app_process 拟人压感与微抖)
        if await tryTouchBridgeTap(serial: serial, x: Double(targetX), y: Double(targetY), dwellMs: dwellMs) {
            return HumanizedTouchResult(
                success: true,
                engine: "touch_bridge_humanized",
                actualX: targetX,
                actualY: targetY,
                detail: "touch_bridge tap (\(targetX),\(targetY)) dwell=\(dwellMs)ms"
            )
        }

        // 5. Tier 3：兜底 adb input（长按或带微抖短划）
        let fbRes = await ShellRunner.run(executable: adbPath, arguments: [
            "-s", serial, "shell", "input", "swipe",
            "\(targetX)", "\(targetY)",
            "\(targetX + Int.random(in: -1...1))", "\(targetY + Int.random(in: -1...1))",
            "\(dwellMs)"
        ])
        return HumanizedTouchResult(
            success: fbRes.isSuccess,
            engine: "adb_input_fallback",
            actualX: targetX,
            actualY: targetY,
            detail: "fallback tap (\(targetX),\(targetY))"
        )
    }

    // MARK: - 拟人曲线滑动（三次贝塞尔 + 缓入缓出 + 压感包络）

    func performSwipe(
        serial: String,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        screenWidth: Int,
        screenHeight: Int,
        rotation: Int = 0,
        durationMs: Int = 320,
        humanized: Bool = true
    ) async -> HumanizedTouchResult {
        let dur = max(90, min(3500, durationMs + (humanized ? Int.random(in: -28...55) : 0)))
        let sx1 = clampCoord(x1 + (humanized ? gaussianRandom() * 4.0 : 0), maxVal: screenWidth - 1)
        let sy1 = clampCoord(y1 + (humanized ? gaussianRandom() * 4.0 : 0), maxVal: screenHeight - 1)
        let sx2 = clampCoord(x2 + (humanized ? gaussianRandom() * 5.0 : 0), maxVal: screenWidth - 1)
        let sy2 = clampCoord(y2 + (humanized ? gaussianRandom() * 5.0 : 0), maxVal: screenHeight - 1)

        if !humanized {
            let res = await ShellRunner.run(executable: adbPath, arguments: [
                "-s", serial, "shell", "input", "swipe",
                "\(sx1)", "\(sy1)", "\(sx2)", "\(sy2)", "\(dur)"
            ])
            return HumanizedTouchResult(
                success: res.isSuccess,
                engine: "adb_input_direct",
                actualX: sx2,
                actualY: sy2,
                detail: "direct swipe (\(sx1),\(sy1))->(\(sx2),\(sy2))"
            )
        }

        // Tier 1：内核 uinput 三次贝塞尔曲线滑动
        let physW = min(screenWidth, screenHeight)
        let physH = max(screenWidth, screenHeight)
        if let steps = await tryUInputSwipe(
            serial: serial,
            x1: Double(sx1), y1: Double(sy1),
            x2: Double(sx2), y2: Double(sy2),
            displayW: screenWidth, displayH: screenHeight,
            physW: physW, physH: physH,
            rotation: rotation,
            durationMs: dur
        ) {
            return HumanizedTouchResult(
                success: true,
                engine: "uinput_kernel_humanized",
                actualX: sx2,
                actualY: sy2,
                detail: "uinput bezier swipe (\(sx1),\(sy1))->(\(sx2),\(sy2)) \(steps)pts/\(dur)ms"
            )
        }

        // Tier 2：TouchBridge.dex 三次贝塞尔曲线滑动
        if await tryTouchBridgeSwipe(serial: serial, x1: Double(sx1), y1: Double(sy1), x2: Double(sx2), y2: Double(sy2), durationMs: dur) {
            return HumanizedTouchResult(
                success: true,
                engine: "touch_bridge_humanized",
                actualX: sx2,
                actualY: sy2,
                detail: "touch_bridge bezier swipe (\(sx1),\(sy1))->(\(sx2),\(sy2)) \(dur)ms"
            )
        }

        // Tier 3：兜底
        let fb = await ShellRunner.run(executable: adbPath, arguments: [
            "-s", serial, "shell", "input", "swipe",
            "\(sx1)", "\(sy1)", "\(sx2)", "\(sy2)", "\(dur)"
        ])
        return HumanizedTouchResult(
            success: fb.isSuccess,
            engine: "adb_input_fallback",
            actualX: sx2,
            actualY: sy2,
            detail: "fallback swipe"
        )
    }

    // MARK: - Tier 1: 持久内核 uinput 触摸屏实现

    private func getOrCreateUInputSession(serial: String, physW: Int, physH: Int) async -> UInputSession? {
        let alreadyUnsupported = sessionsLock.withLock { uinputUnsupportedSerials.contains(serial) }
        if alreadyUnsupported { return nil }

        if let existing = sessionsLock.withLock({ sessions[serial] }),
           existing.isAlive && existing.process.isRunning &&
           existing.physWidth == physW && existing.physHeight == physH {
            existing.lastUsedAt = Date()
            return existing
        }

        // 首次启动先检查设备是否支持无 Root `/system/bin/uinput`
        let check = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "shell", "[ -x /system/bin/uinput ] && [ -w /dev/uinput ] && echo OK || echo NO"]
        )
        guard check.stdout.contains("OK") else {
            sessionsLock.withLock { _ = uinputUnsupportedSerials.insert(serial) }
            return nil
        }

        // 关闭同序列号旧会话（如分辨率变化）
        let stale = sessionsLock.withLock { sessions.removeValue(forKey: serial) }
        stale?.close()

        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                guard let self else {
                    continuation.resume(returning: nil)
                    return
                }
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: self.adbPath)
                proc.arguments = ["-s", serial, "shell", "uinput", "-"]
                proc.environment = DroidBoxPaths.baseEnvironment()

                let inPipe = Pipe()
                let outPipe = Pipe()
                let errPipe = Pipe()
                proc.standardInput = inPipe
                proc.standardOutput = outPipe
                proc.standardError = errPipe

                do {
                    try proc.run()
                } catch {
                    continuation.resume(returning: nil)
                    return
                }

                let session = UInputSession(
                    serial: serial,
                    physWidth: physW,
                    physHeight: physH,
                    process: proc,
                    stdinHandle: inPipe.fileHandleForWriting,
                    stdoutHandle: outPipe.fileHandleForReading
                )

                proc.terminationHandler = { [weak self, weak session] _ in
                    session?.isAlive = false
                    if let self, let s = session {
                        self.sessionsLock.withLock {
                            if self.sessions[serial] === s {
                                self.sessions.removeValue(forKey: serial)
                            }
                        }
                    }
                }

                // 注册模拟常见真机 I2C 电容屏（Goodix），包含多指槽位、坐标、压感与接触直径
                let maxX = max(100, physW - 1)
                let maxY = max(100, physH - 1)
                let regCmd = """
                {"id":1,"type":"uinput","command":"register","name":"goodix_ts","vid":10182,"pid":282,"bus":"i2c","configuration":[{"type":100,"data":[1,3]},{"type":101,"data":[330]},{"type":103,"data":[47,53,54,57,58,48]},{"type":110,"data":[1]}],"abs_info":[{"code":47,"info":{"value":0,"minimum":0,"maximum":9,"fuzz":0,"flat":0,"resolution":0}},{"code":53,"info":{"value":0,"minimum":0,"maximum":\(maxX),"fuzz":0,"flat":0,"resolution":0}},{"code":54,"info":{"value":0,"minimum":0,"maximum":\(maxY),"fuzz":0,"flat":0,"resolution":0}},{"code":57,"info":{"value":0,"minimum":0,"maximum":65535,"fuzz":0,"flat":0,"resolution":0}},{"code":58,"info":{"value":0,"minimum":0,"maximum":255,"fuzz":0,"flat":0,"resolution":0}},{"code":48,"info":{"value":0,"minimum":0,"maximum":255,"fuzz":0,"flat":0,"resolution":0}}]}
                {"id":1,"command":"delay","duration":260}
                {"id":1,"command":"sync","syncToken":"reg_ok"}
                """

                let ok = self.writeBatchAndWaitSync(session: session, lines: regCmd, expectedToken: "reg_ok", timeoutSec: 2.5)
                if ok && proc.isRunning {
                    self.sessionsLock.withLock { self.sessions[serial] = session }
                    continuation.resume(returning: session)
                } else {
                    session.close()
                    self.sessionsLock.withLock { _ = self.uinputUnsupportedSerials.insert(serial) }
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private func tryUInputTap(
        serial: String,
        displayX: Double,
        displayY: Double,
        displayW: Int,
        displayH: Int,
        physW: Int,
        physH: Int,
        rotation: Int,
        dwellMs: Int
    ) async -> Bool? {
        guard let session = await getOrCreateUInputSession(serial: serial, physW: physW, physH: physH) else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            session.queue.async {
                guard session.isAlive && session.process.isRunning else {
                    continuation.resume(returning: false)
                    return
                }

                let trackId = session.nextTrackingId()
                let token = session.nextSyncToken()
                let (px0, py0) = self.mapDisplayToPhysical(
                    x: displayX, y: displayY,
                    displayW: displayW, displayH: displayH,
                    physW: physW, physH: physH,
                    rotation: rotation
                )

                var commands: [String] = []
                let initPress = Int.random(in: 42...66)
                let initMajor = Int.random(in: 9...15)
                // ACTION_DOWN
                commands.append("{\"id\":1,\"command\":\"inject\",\"events\":[3,47,0,3,57,\(trackId),3,53,\(px0),3,54,\(py0),3,58,\(initPress),3,48,\(initMajor),1,330,1,0,0,0]}")

                // 接触驻留期 1~3 次微抖与压感起伏
                let microSteps = dwellMs >= 250 ? min(10, max(3, dwellMs / 75)) : Int.random(in: 1...3)
                var curX = displayX
                var curY = displayY
                var remaining = dwellMs
                for i in 1...microSteps {
                    let stepDur = max(12, remaining / (microSteps - i + 2))
                    remaining -= stepDur
                    commands.append("{\"id\":1,\"command\":\"delay\",\"duration\":\(stepDur)}")

                    curX += self.gaussianRandom() * 0.65
                    curY += self.gaussianRandom() * 0.65
                    let (mpx, mpy) = self.mapDisplayToPhysical(
                        x: curX, y: curY,
                        displayW: displayW, displayH: displayH,
                        physW: physW, physH: physH,
                        rotation: rotation
                    )
                    let progress = Double(i) / Double(microSteps + 1)
                    let midPress = Int(72.0 + sin(progress * .pi) * 44.0) + Int.random(in: -6...8)
                    let midMajor = initMajor + Int(sin(progress * .pi) * 4.5)
                    commands.append("{\"id\":1,\"command\":\"inject\",\"events\":[3,53,\(mpx),3,54,\(mpy),3,58,\(midPress),3,48,\(midMajor),0,0,0]}")
                }
                if remaining > 5 {
                    commands.append("{\"id\":1,\"command\":\"delay\",\"duration\":\(remaining)}")
                }

                // ACTION_UP
                commands.append("{\"id\":1,\"command\":\"inject\",\"events\":[3,47,0,3,57,-1,1,330,0,0,0,0]}")
                commands.append("{\"id\":1,\"command\":\"sync\",\"syncToken\":\"\(token)\"}")

                let payload = commands.joined(separator: "\n")
                let timeout = Double(dwellMs) / 1000.0 + 2.5
                let ok = self.writeBatchAndWaitSync(session: session, lines: payload, expectedToken: token, timeoutSec: timeout)
                session.lastUsedAt = Date()
                if !ok {
                    session.close()
                }
                continuation.resume(returning: ok)
            }
        }
    }

    private func tryUInputSwipe(
        serial: String,
        x1: Double,
        y1: Double,
        x2: Double,
        y2: Double,
        displayW: Int,
        displayH: Int,
        physW: Int,
        physH: Int,
        rotation: Int,
        durationMs: Int
    ) async -> Int? {
        guard let session = await getOrCreateUInputSession(serial: serial, physW: physW, physH: physH) else {
            return nil
        }

        return await withCheckedContinuation { continuation in
            session.queue.async {
                guard session.isAlive && session.process.isRunning else {
                    continuation.resume(returning: nil)
                    return
                }

                let dx = x2 - x1
                let dy = y2 - y1
                let dist = hypot(dx, dy)
                guard dist >= 1 else {
                    continuation.resume(returning: nil)
                    return
                }

                let nx = -dy / dist
                let ny = dx / dist
                let arcSign: Double = Bool.random() ? 1.0 : -1.0
                let arcAmp = min(54.0, max(10.0, dist * Double.random(in: 0.05...0.14))) * arcSign

                let t1 = Double.random(in: 0.24...0.38)
                let t2 = Double.random(in: 0.64...0.80)
                let cx1 = x1 + dx * t1 + nx * arcAmp * Double.random(in: 0.75...1.15)
                let cy1 = y1 + dy * t1 + ny * arcAmp * Double.random(in: 0.75...1.15)
                let cx2 = x1 + dx * t2 + nx * arcAmp * Double.random(in: 0.55...0.95)
                let cy2 = y1 + dy * t2 + ny * arcAmp * Double.random(in: 0.55...0.95)

                let steps = max(12, min(55, Int((Double(durationMs) / Double.random(in: 12.5...15.5)).rounded())))
                let trackId = session.nextTrackingId()
                let token = session.nextSyncToken()
                let baseMajor = Int.random(in: 11...17)

                let (pxStart, pyStart) = self.mapDisplayToPhysical(
                    x: x1, y: y1,
                    displayW: displayW, displayH: displayH,
                    physW: physW, physH: physH,
                    rotation: rotation
                )

                var commands: [String] = []
                commands.append("{\"id\":1,\"command\":\"inject\",\"events\":[3,47,0,3,57,\(trackId),3,53,\(pxStart),3,54,\(pyStart),3,58,\(Int.random(in: 48...70)),3,48,\(baseMajor),1,330,1,0,0,0]}")

                var prevTimeMs = 0
                for i in 1...steps {
                    let u = Double(i) / Double(steps)
                    let eased = 0.5 - 0.5 * cos(.pi * pow(u, 0.92))
                    let omt = 1.0 - eased
                    let bx = omt * omt * omt * x1
                        + 3.0 * omt * omt * eased * cx1
                        + 3.0 * omt * eased * eased * cx2
                        + eased * eased * eased * x2
                    let by = omt * omt * omt * y1
                        + 3.0 * omt * omt * eased * cy1
                        + 3.0 * omt * eased * eased * cy2
                        + eased * eased * eased * y2

                    let env = sin(u * .pi)
                    let curX = bx + self.gaussianRandom() * 1.15 * env
                    let curY = by + self.gaussianRandom() * 1.15 * env
                    let (mpx, mpy) = self.mapDisplayToPhysical(
                        x: curX, y: curY,
                        displayW: displayW, displayH: displayH,
                        physW: physW, physH: physH,
                        rotation: rotation
                    )

                    let targetTimeMs = Int((Double(durationMs) * u).rounded())
                    let dt = max(6, targetTimeMs - prevTimeMs)
                    prevTimeMs = targetTimeMs

                    let press = Int(64.0 + 48.0 * env) + Int.random(in: -5...7)
                    let major = baseMajor + Int((3.5 * env).rounded())
                    commands.append("{\"id\":1,\"command\":\"delay\",\"duration\":\(dt)}")
                    commands.append("{\"id\":1,\"command\":\"inject\",\"events\":[3,53,\(mpx),3,54,\(mpy),3,58,\(press),3,48,\(major),0,0,0]}")
                }

                // 末尾自然收手微停顿
                commands.append("{\"id\":1,\"command\":\"delay\",\"duration\":\(Int.random(in: 10...22))}")
                commands.append("{\"id\":1,\"command\":\"inject\",\"events\":[3,47,0,3,57,-1,1,330,0,0,0,0]}")
                commands.append("{\"id\":1,\"command\":\"sync\",\"syncToken\":\"\(token)\"}")

                let payload = commands.joined(separator: "\n")
                let timeout = Double(durationMs) / 1000.0 + 3.0
                let ok = self.writeBatchAndWaitSync(session: session, lines: payload, expectedToken: token, timeoutSec: timeout)
                session.lastUsedAt = Date()
                if !ok {
                    session.close()
                }
                continuation.resume(returning: ok ? steps : nil)
            }
        }
    }

    /// 写入 uinput JSON 批次并通过 `poll()` 非阻塞等待对应 `syncToken` 回执（绝不死等）
    private func writeBatchAndWaitSync(
        session: UInputSession,
        lines: String,
        expectedToken: String,
        timeoutSec: Double
    ) -> Bool {
        guard let data = (lines + "\n").data(using: .utf8) else { return false }
        do {
            try session.stdinHandle.write(contentsOf: data)
        } catch {
            return false
        }

        let fd = session.stdoutHandle.fileDescriptor
        let deadline = Date().addingTimeInterval(timeoutSec)
        var acc = ""
        var buf = [UInt8](repeating: 0, count: 1024)

        while Date() < deadline {
            let remainingMs = Int32(max(10, min(250, deadline.timeIntervalSinceNow * 1000)))
            var pfd = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
            let ret = poll(&pfd, 1, remainingMs)
            if ret > 0 {
                if (pfd.revents & Int16(POLLIN)) != 0 {
                    let n = Darwin.read(fd, &buf, buf.count)
                    if n <= 0 { return false }
                    if let chunk = String(bytes: buf[0..<n], encoding: .utf8) {
                        acc += chunk
                        if acc.contains(expectedToken) {
                            return true
                        }
                    }
                } else if (pfd.revents & Int16(POLLHUP | POLLERR | POLLNVAL)) != 0 {
                    return false
                }
            } else if ret < 0 && errno != EINTR {
                return false
            }
        }
        return false
    }

    // MARK: - Tier 2: TouchBridge.dex (app_process 拟人降级方案)

    private func ensureTouchBridgePushed(serial: String) async -> Bool {
        guard let dexURL = locateTouchBridgeDex() else { return false }
        let remoteDex = "/data/local/tmp/touch_bridge.dex"
        let check = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "[ -f \(remoteDex) ] && echo YES || echo NO"])
        if !check.stdout.contains("YES") {
            let push = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "push", dexURL.path, remoteDex])
            return push.isSuccess
        }
        return true
    }

    private func tryTouchBridgeTap(serial: String, x: Double, y: Double, dwellMs: Int) async -> Bool {
        guard await ensureTouchBridgePushed(serial: serial) else { return false }
        let res = await ShellRunner.run(
            executable: adbPath,
            arguments: [
                "-s", serial, "shell",
                String(format: "CLASSPATH=/data/local/tmp/touch_bridge.dex app_process / com.droidbox.home.TouchBridge tap %.1f %.1f %d", x, y, dwellMs)
            ]
        )
        return res.isSuccess && res.stdout.contains("TOUCH_OK")
    }

    private func tryTouchBridgeSwipe(serial: String, x1: Double, y1: Double, x2: Double, y2: Double, durationMs: Int) async -> Bool {
        guard await ensureTouchBridgePushed(serial: serial) else { return false }
        let res = await ShellRunner.run(
            executable: adbPath,
            arguments: [
                "-s", serial, "shell",
                String(format: "CLASSPATH=/data/local/tmp/touch_bridge.dex app_process / com.droidbox.home.TouchBridge swipe %.1f %.1f %.1f %.1f %d", x1, y1, x2, y2, durationMs)
            ]
        )
        return res.isSuccess && res.stdout.contains("TOUCH_OK")
    }

    private func locateTouchBridgeDex() -> URL? {
        if let bundled = Bundle.main.url(forResource: "touch_bridge", withExtension: "dex") {
            return bundled
        }
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/touch_bridge.dex")
        return FileManager.default.fileExists(atPath: cwdURL.path) ? cwdURL : nil
    }

    // MARK: - 坐标旋转与拟人高斯落点模型

    private func computeHumanLandingPoint(x: Double, y: Double, bounds: [Int]?, screenWidth: Int, screenHeight: Int) -> (Int, Int) {
        if let b = bounds, b.count == 4, b[2] > b[0], b[3] > b[1] {
            let w = Double(b[2] - b[0])
            let h = Double(b[3] - b[1])
            let cx = Double(b[0] + b[2]) * 0.5
            let cy = Double(b[1] + b[3]) * 0.5
            // 在按钮内侧 60% 安全区域按高斯分布采样，避开边缘误触又绝不重复点正中心
            let rx = max(2.0, min(w * 0.24, 28.0))
            let ry = max(2.0, min(h * 0.24, 22.0))
            let jx = max(-rx, min(rx, gaussianRandom() * (rx * 0.55)))
            let jy = max(-ry, min(ry, gaussianRandom() * (ry * 0.55)))
            return (
                clampCoord(cx + jx, maxVal: screenWidth - 1),
                clampCoord(cy + jy, maxVal: screenHeight - 1)
            )
        }
        // 无 bounds 时在目标点周围 ±5px 高斯微抖
        let jx = max(-6.0, min(6.0, gaussianRandom() * 2.6))
        let jy = max(-6.0, min(6.0, gaussianRandom() * 2.6))
        return (
            clampCoord(x + jx, maxVal: screenWidth - 1),
            clampCoord(y + jy, maxVal: screenHeight - 1)
        )
    }

    private func mapDisplayToPhysical(
        x: Double,
        y: Double,
        displayW: Int,
        displayH: Int,
        physW: Int,
        physH: Int,
        rotation: Int
    ) -> (Int, Int) {
        let nx = min(max(x / max(1.0, Double(displayW)), 0.0), 1.0)
        let ny = min(max(y / max(1.0, Double(displayH)), 0.0), 1.0)
        let pnx: Double
        let pny: Double
        switch rotation {
        case 1: // 左横 90°
            pnx = 1.0 - ny
            pny = nx
        case 2: // 倒置 180°
            pnx = 1.0 - nx
            pny = 1.0 - ny
        case 3: // 右横 270°
            pnx = ny
            pny = 1.0 - nx
        default: // 竖屏 0°
            pnx = nx
            pny = ny
        }
        return (
            clampCoord(pnx * Double(physW - 1), maxVal: physW - 1),
            clampCoord(pny * Double(physH - 1), maxVal: physH - 1)
        )
    }

    private func clampCoord(_ value: Double, maxVal: Int) -> Int {
        max(0, min(max(0, maxVal), Int(value.rounded())))
    }

    /// Box-Muller 标准正态分布采样
    private func gaussianRandom() -> Double {
        let u1 = max(1e-7, Double.random(in: 0.0...1.0))
        let u2 = Double.random(in: 0.0...1.0)
        return sqrt(-2.0 * log(u1)) * cos(2.0 * .pi * u2)
    }
}
