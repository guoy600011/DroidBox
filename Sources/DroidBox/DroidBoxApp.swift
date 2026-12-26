import SwiftUI
import AppKit

/// 转发原 SwiftUI NSWindowDelegate 的全部消息，仅拦截关闭按钮（红叉 / Cmd+W）为隐藏窗口，防止后台虚拟机被意外关停
private final class WindowCloseForwardingDelegate: NSObject, NSWindowDelegate {
    weak var originalDelegate: NSWindowDelegate?
    var shouldAllowClose: () -> Bool
    var onHideWindow: (NSWindow) -> Void

    init(
        originalDelegate: NSWindowDelegate?,
        shouldAllowClose: @escaping () -> Bool,
        onHideWindow: @escaping (NSWindow) -> Void
    ) {
        self.originalDelegate = originalDelegate
        self.shouldAllowClose = shouldAllowClose
        self.onHideWindow = onHideWindow
        super.init()
    }

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        if shouldAllowClose() {
            return originalDelegate?.windowShouldClose?(sender) ?? true
        }
        onHideWindow(sender)
        return false
    }

    override func responds(to aSelector: Selector!) -> Bool {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
            return true
        }
        if super.responds(to: aSelector) {
            return true
        }
        return originalDelegate?.responds(to: aSelector) ?? false
    }

    override func forwardingTarget(for aSelector: Selector!) -> Any? {
        if aSelector == #selector(NSWindowDelegate.windowShouldClose(_:)) {
            return nil
        }
        if let orig = originalDelegate, orig.responds(to: aSelector) {
            return orig
        }
        return super.forwardingTarget(for: aSelector)
    }
}

/// 将 SwiftUI WindowGroup 底层 NSWindow 桥接给 AppDelegate，以便拦截红叉关闭与按需恢复显示
struct MainWindowAccessor: NSViewRepresentable {
    let onWindowAttached: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = WindowObserverView()
        view.onWindowAttached = onWindowAttached
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        if let window = nsView.window {
            onWindowAttached(window)
        }
    }

    private final class WindowObserverView: NSView {
        var onWindowAttached: ((NSWindow) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window {
                onWindowAttached?(window)
            }
        }
    }
}

@MainActor
final class DroidBoxAppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    weak var store: AppStore?
    private weak var mainWindow: NSWindow?
    private var windowDelegateProxy: WindowCloseForwardingDelegate?
    private var statusItem: NSStatusItem?
    private var statusMenu: NSMenu?
    private var isQuitting = false

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        setupStatusBarItem()
        NSApp.activate(ignoringOtherApps: true)
    }

    func attachMainWindow(_ window: NSWindow) {
        if mainWindow === window, windowDelegateProxy != nil {
            return
        }
        mainWindow = window
        // 避免重复嵌套代理
        if window.delegate is WindowCloseForwardingDelegate {
            return
        }
        let proxy = WindowCloseForwardingDelegate(
            originalDelegate: window.delegate,
            shouldAllowClose: { [weak self] in
                self?.isQuitting ?? true
            },
            onHideWindow: { [weak self] win in
                win.orderOut(nil)
                self?.store?.appendLog("🪟 主控制台已隐藏至后台运行（虚拟机不受影响，可点击 Dock 或顶部状态栏图标随时重新打开）")
            }
        )
        windowDelegateProxy = proxy
        window.delegate = proxy
    }

    func showMainWindow() {
        NSApp.activate(ignoringOtherApps: true)
        if let win = mainWindow {
            if win.isMiniaturized {
                win.deminiaturize(nil)
            }
            win.makeKeyAndOrderFront(nil)
            return
        }
        if let existing = NSApp.windows.first(where: { $0.canBecomeMain && !$0.title.isEmpty }) {
            mainWindow = existing
            existing.makeKeyAndOrderFront(nil)
        }
    }

    func openFeedbackFromMenu() {
        showMainWindow()
        store?.showFeedbackSheet = true
    }

    func checkForUpdatesFromMenu() {
        showMainWindow()
        store?.checkForUpdates(userInitiated: true)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !flag {
            if mainWindow != nil {
                showMainWindow()
                return false
            }
            return true
        }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        // 点击控制台红叉只隐藏窗口，不退出 App，保持虚拟机在后台持续运行
        false
    }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let store else {
            isQuitting = true
            return .terminateNow
        }
        let runningCount = store.runtimeStates.values.filter { $0.isRunning }.count
        if runningCount > 0 {
            showMainWindow()
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = "仍有 \(runningCount) 台安卓虚拟机正在运行"
            alert.informativeText = "退出 DroidBox 将同时安全关闭这些虚拟机。\n如果只想收起控制台让手机继续在后台运行，选择「仅隐藏控制台」或直接点窗口红叉即可。"
            alert.addButton(withTitle: "退出并关闭虚拟机")
            alert.addButton(withTitle: "仅隐藏控制台")
            alert.addButton(withTitle: "取消")

            let resp = alert.runModal()
            switch resp {
            case .alertFirstButtonReturn:
                isQuitting = true
                return .terminateNow
            case .alertSecondButtonReturn:
                mainWindow?.orderOut(nil)
                return .terminateCancel
            default:
                return .terminateCancel
            }
        }
        isQuitting = true
        return .terminateNow
    }

    func applicationWillTerminate(_ notification: Notification) {
        isQuitting = true
        let runningSerials: [String] = store?.runtimeStates.values.compactMap { $0.serial } ?? []
        var serialsToClean = Set(runningSerials)
        if let activeSerial = store?.trafficInspector.activeSerial {
            serialsToClean.insert(activeSerial)
        }

        // 1. 先停本地 AI 控制接口、本地抓包代理并还原手机代理设置，防止下次开机断网
        store?.agentAPIServer.stop()
        store?.trafficInspector.terminateProxySynchronously()
        for serial in serialsToClean {
            runQuickADB(arguments: ["-s", serial, "shell", "settings put global http_proxy :0; settings delete global http_proxy"])
            runQuickADB(arguments: ["-s", serial, "reverse", "--remove-all"])
            // 落盘保护，避免 ext4 延迟写入导致数据损坏
            runQuickADB(arguments: ["-s", serial, "shell", "sync; sync"])
        }

        // 2. 停止键鼠映射与全部虚拟机（含 ADB 接管态实例）
        store?.stopKeymap()
        for serial in runningSerials {
            runQuickADB(arguments: ["-s", serial, "emu", "kill"])
        }
        store?.emulatorManager.stopAllInstances()
    }

    // MARK: - 顶部菜单栏状态图标（后台驻留时随时呼出）

    private func setupStatusBarItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = item.button {
            let img = NSImage(systemSymbolName: "iphone.gen3", accessibilityDescription: "DroidBox")
            img?.isTemplate = true
            button.image = img
            button.toolTip = "DroidBox 安卓虚拟机"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
        statusMenu = menu
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let runningInstances: [VMInstanceConfig] = store?.instances.filter {
            store?.runtimeStates[$0.id]?.isRunning == true
        } ?? []

        let statusTitle: String
        if runningInstances.isEmpty {
            statusTitle = "DroidBox · 当前无运行中的手机"
        } else {
            let names = runningInstances.prefix(2).map(\.displayName).joined(separator: "、")
            let suffix = runningInstances.count > 2 ? " 等 \(runningInstances.count) 台" : ""
            statusTitle = "运行中 (\(runningInstances.count) 台)：\(names)\(suffix)"
        }
        let headerItem = NSMenuItem(title: statusTitle, action: nil, keyEquivalent: "")
        headerItem.isEnabled = false
        menu.addItem(headerItem)
        menu.addItem(NSMenuItem.separator())

        let showItem = NSMenuItem(title: "显示 DroidBox 控制台", action: #selector(handleStatusShowMain), keyEquivalent: "")
        showItem.target = self
        menu.addItem(showItem)

        let feedbackItem = NSMenuItem(title: "问题反馈与上传日志…", action: #selector(handleStatusFeedback), keyEquivalent: "")
        feedbackItem.target = self
        menu.addItem(feedbackItem)

        let updateTitle: String
        if let rel = store?.updateService.availableRelease {
            updateTitle = "发现新版本 v\(rel.version) — 查看更新…"
        } else {
            updateTitle = "检查更新…"
        }
        let updateItem = NSMenuItem(title: updateTitle, action: #selector(handleStatusCheckUpdate), keyEquivalent: "")
        updateItem.target = self
        menu.addItem(updateItem)

        menu.addItem(NSMenuItem.separator())

        let quitTitle = runningInstances.isEmpty ? "退出 DroidBox" : "退出 DroidBox（并关闭虚拟机）"
        let quitItem = NSMenuItem(title: quitTitle, action: #selector(handleStatusQuit), keyEquivalent: "q")
        quitItem.target = self
        menu.addItem(quitItem)
    }

    @objc private func handleStatusShowMain() {
        showMainWindow()
    }

    @objc private func handleStatusFeedback() {
        openFeedbackFromMenu()
    }

    @objc private func handleStatusCheckUpdate() {
        checkForUpdatesFromMenu()
    }

    @objc private func handleStatusQuit() {
        NSApp.terminate(nil)
    }

    private func runQuickADB(arguments: [String], timeoutSeconds: TimeInterval = 1.2) {
        guard FileManager.default.isExecutableFile(atPath: DroidBoxPaths.adbPath.path) else { return }
        let p = Process()
        p.executableURL = DroidBoxPaths.adbPath
        p.arguments = arguments
        p.standardOutput = Pipe()
        p.standardError = Pipe()
        do {
            try p.run()
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while p.isRunning && Date() < deadline {
                Thread.sleep(forTimeInterval: 0.05)
            }
            if p.isRunning {
                p.terminate()
            }
        } catch {
            // 忽略退出清理阶段的单个 ADB 超时错误
        }
    }
}

@main
struct DroidBoxApp: App {
    @NSApplicationDelegateAdaptor(DroidBoxAppDelegate.self) var appDelegate
    @StateObject private var store = AppStore()

    var body: some Scene {
        WindowGroup("DroidBox - 免费原生 ARM64 安卓虚拟机") {
            MainView()
                .environmentObject(store)
                .background(
                    MainWindowAccessor { window in
                        appDelegate.attachMainWindow(window)
                    }
                )
                .onAppear {
                    appDelegate.store = store
                }
        }
        .windowStyle(.automatic)
        .defaultSize(width: 1120, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("检查更新…") {
                    appDelegate.checkForUpdatesFromMenu()
                }
            }
            CommandGroup(replacing: .help) {
                Button("检查更新…") {
                    appDelegate.checkForUpdatesFromMenu()
                }
                Button("问题反馈与上传日志…") {
                    appDelegate.openFeedbackFromMenu()
                }
                Button("打开 DroidBox 控制台") {
                    appDelegate.showMainWindow()
                }
            }
        }
    }
}
