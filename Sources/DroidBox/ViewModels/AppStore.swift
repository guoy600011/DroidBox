import Foundation
import SwiftUI
import AppKit
import Combine

/// 导航模块页签
enum SidebarTab: String, CaseIterable, Identifiable {
    case instances = "虚拟机实例"
    case appStore = "搜索安装 App"
    case traffic = "流量诊断与抓包"
    case agentAPI = "AI 操控接口"
    case images = "系统镜像中心"
    case keymaps = "手游键鼠映射"
    case logs = "运行日志"

    var id: String { rawValue }
    var icon: String {
        switch self {
        case .instances: return "iphone.gen3"
        case .appStore: return "magnifyingglass.circle.fill"
        case .traffic: return "waveform.path.ecg.rectangle"
        case .agentAPI: return "cpu"
        case .images: return "arrow.down.circle"
        case .keymaps: return "gamecontroller"
        case .logs: return "terminal"
        }
    }
}

/// 全局应用状态管理器（单向数据流，运行在主线程）
@MainActor
final class AppStore: ObservableObject {
    @Published var selectedTab: SidebarTab = .instances
    @Published var toolchainStatus = ToolchainStatus()
    @Published var instances: [VMInstanceConfig] = []
    @Published var selectedInstanceId: String?
    @Published var physicalDevices: [ConnectedAndroidDevice] = []
    @Published var selectedPhysicalSerial: String?
    @Published var runtimeStates: [String: VMRuntimeState] = [:]
    @Published var snapshotsByInstance: [String: [VMSnapshotInfo]] = [:]
    @Published var installedAppsByInstance: [String: [ADBService.InstalledAppInfo]] = [:]
    @Published var installedAppsBySerial: [String: [ADBService.InstalledAppInfo]] = [:]
    @Published var resourceUsageByInstance: [String: EmulatorWindowTracker.VMResourceUsage] = [:]
    @Published var recordingInstances: Set<String> = []
    @Published var recordingSerials: Set<String> = []
    @Published var syncKeymapToAllRunning: Bool = false

    // 安装/下载任务进度与国内免梯直连通道
    @Published var downloadMirrorMode: DownloadMirrorMode = .chinaDirect
    @Published var isInstallingToolchain = false
    @Published var installProgress: Double = 0
    @Published var installStageText: String = ""
    @Published var downloadingImagePackages: Set<String> = []
    @Published var installingAppPackages: Set<String> = []
    @Published var appInstallStatusText: [String: String] = [:]
    @Published var appDownloadProgress: [String: Double] = [:]
    @Published var isBusyOperation = false

    // 持久化「搜索安装 App」状态（切换侧栏页签不丢失搜索结果、版本比对与下载进度）
    @Published var appSearchQuery: String = ""
    @Published var appSearchSource: AppSearchSource = .chinaMainstream
    @Published var appSearchResults: [AppSearchResult] = []
    @Published var appLatestVersionByPackage: [String: String] = [:]
    @Published var appSearchErrorMessage: String?
    @Published var isSearchingApps: Bool = false
    @Published var appSearchTargetSerial: String = ""
    @Published var toastMessage: String?
    @Published var showFeedbackSheet = false
    @Published var isInstallingScrcpy = false
    @Published var isInstallingMagisk = false
    @Published var magiskInstallStageText = ""

    // 键鼠映射方案与状态
    @Published var keymapProfiles: [KeymapProfile] = []
    @Published var selectedKeymapProfileId: String = "preset_moba"
    @Published var keymapTargetInstanceId: String?
    @Published var showOverlayHUD: Bool = true

    // 实时日志缓冲
    @Published var logs: [String] = []

    let toolchainManager = ToolchainManager()
    let emulatorManager = EmulatorManager()
    let adbService = ADBService()
    let appStoreService = AppStoreService()
    let trafficInspector = TrafficInspectorService()
    let windowTracker = EmulatorWindowTracker()
    let keymapEngine = KeymapEngine()
    let overlayController = KeymapOverlayWindowController()
    let updateService = UpdateService()
    let agentAPIServer = AgentAPIServer()

    private var statusPollTimer: Timer?
    private var pollTickCount = 0
    private var updateCancellable: AnyCancellable?
    private var agentCancellable: AnyCancellable?
    private var appDownloadTasks: [String: Task<Void, Never>] = [:]

    init() {
        try? DroidBoxPaths.ensureDirectoriesExist()
        agentAPIServer.bindStore(self)
        updateCancellable = updateService.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        agentCancellable = agentAPIServer.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
        }
        refreshToolchainStatus()
        reloadInstances()
        loadKeymapProfiles()
        setupKeymapOverlayBinding()
        startPolling()
        // 若用户显式勾选了「随 DroidBox 启动自动开启」，则自动恢复 AI 操控接口（新安装默认关闭）
        if agentAPIServer.autoStartOnLaunch {
            agentAPIServer.start { line in
                Task { @MainActor in self.appendLog(line) }
            }
        }
        updateService.checkForUpdatesInBackground { line in
            Task { @MainActor in self.appendLog(line) }
        }
    }

    var selectedInstance: VMInstanceConfig? {
        guard let id = selectedInstanceId else { return instances.first }
        return instances.first(where: { $0.id == id }) ?? instances.first
    }

    var selectedPhysicalDevice: ConnectedAndroidDevice? {
        guard let serial = selectedPhysicalSerial else { return nil }
        return physicalDevices.first(where: { $0.serial == serial })
    }

    var selectedKeymapProfile: KeymapProfile {
        keymapProfiles.first(where: { $0.id == selectedKeymapProfileId }) ?? KeymapProfile.builtInPresets[0]
    }

    // MARK: - 日志与提示

    func appendLog(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        let line = "[\(formatter.string(from: Date()))] \(message)"
        logs.append(line)
        if logs.count > 600 {
            logs.removeFirst(logs.count - 600)
        }
    }

    func showToast(_ msg: String) {
        toastMessage = msg
        Task {
            try? await Task.sleep(nanoseconds: 3_500_000_000)
            if self.toastMessage == msg {
                self.toastMessage = nil
            }
        }
    }

    // MARK: - 工具链与镜像管理

    func refreshToolchainStatus() {
        toolchainStatus = toolchainManager.inspectStatus()
    }

    /// 一键完整初始化：安装便携 JDK 21 + 命令行工具 + ARM64 虚拟化引擎 + 最新 Android 17 纯净中文镜像（并自动创建首台真机实例）
    func runOneClickSetup(includeDefaultAndroid17: Bool = true) {
        guard !isInstallingToolchain else { return }
        isInstallingToolchain = true
        installProgress = 0.02
        installStageText = "准备初始化环境..."
        appendLog("====== 开始一键部署 DroidBox 原生 ARM64 虚拟机环境 ======")

        Task {
            do {
                try await toolchainManager.installCoreToolchain(
                    mirrorMode: downloadMirrorMode,
                    onProgress: { progress, text in
                        Task { @MainActor in
                            self.installProgress = includeDefaultAndroid17 ? progress * 0.55 : progress
                            self.installStageText = text
                        }
                    },
                    onLog: { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                )
                refreshToolchainStatus()

                if includeDefaultAndroid17 {
                    let defaultImg = AndroidSystemImageItem.catalog[0]
                    if !toolchainStatus.installedImages.contains(defaultImg.sdkPackage) {
                        installProgress = 0.60
                        installStageText = "正在通过\(downloadMirrorMode == .chinaDirect ? "腾讯云国内直连" : "官方源")下载最新 \(defaultImg.shortLabel) (约 1.1GB)..."
                        try await toolchainManager.installSystemImage(
                            sdkPackage: defaultImg.sdkPackage,
                            mirrorMode: downloadMirrorMode
                        ) { line in
                            Task { @MainActor in self.appendLog(line) }
                        }
                        refreshToolchainStatus()
                    }
                    if instances.isEmpty {
                        installProgress = 0.92
                        installStageText = "正在自动创建首台 Android 17 真机手机实例..."
                        let config = VMInstanceConfig.makeDefault(
                            displayName: "主力真机 (Android 17 纯净版)",
                            image: defaultImg,
                            preset: .flagshipPhone
                        )
                        try await emulatorManager.createInstance(config) { line in
                            Task { @MainActor in self.appendLog(line) }
                        }
                        reloadInstances()
                        selectedInstanceId = config.id
                    }
                }

                installProgress = 1.0
                installStageText = "全部就绪！现在即可点击启动虚拟机"
                showToast("✅ 环境部署完成，已准备好最新 Android 17 纯净真机！")
            } catch {
                appendLog("❌ 初始化失败：\(error.localizedDescription)")
                installStageText = "初始化失败：\(error.localizedDescription)"
                showToast("初始化失败，请查看运行日志")
            }
            isInstallingToolchain = false
            refreshToolchainStatus()
        }
    }

    func downloadSystemImage(_ image: AndroidSystemImageItem) {
        guard toolchainStatus.isCoreReady else {
            showToast("请先完成核心引擎一键安装")
            return
        }
        guard !downloadingImagePackages.contains(image.sdkPackage) else { return }
        downloadingImagePackages.insert(image.sdkPackage)
        Task {
            do {
                try await toolchainManager.installSystemImage(
                    sdkPackage: image.sdkPackage,
                    mirrorMode: downloadMirrorMode
                ) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                showToast("✅ 已下载：\(image.shortLabel)")
            } catch {
                appendLog("❌ 镜像下载失败：\(error.localizedDescription)")
                showToast("镜像下载失败，请查看日志")
            }
            downloadingImagePackages.remove(image.sdkPackage)
            refreshToolchainStatus()
        }
    }

    func removeSystemImage(_ image: AndroidSystemImageItem) {
        Task {
            do {
                try await toolchainManager.uninstallSystemImage(sdkPackage: image.sdkPackage) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                showToast("已卸载镜像：\(image.shortLabel)")
            } catch {
                appendLog("❌ 卸载失败：\(error.localizedDescription)")
            }
            refreshToolchainStatus()
        }
    }

    // MARK: - 软件自动更新 & 可选增强扩展（scrcpy / Magisk）

    func checkForUpdates(userInitiated: Bool) {
        Task {
            await updateService.checkForUpdates(userInitiated: userInitiated) { line in
                Task { @MainActor in self.appendLog(line) }
            }
        }
    }

    /// 供自动更新重启前调用：自动还原代理、执行 sync 落盘、并强制关闭全部运行中虚拟机与服务
    func shutdownAllForSelfUpdate() async {
        agentAPIServer.stop()
        trafficInspector.terminateProxySynchronously()
        stopKeymap()

        let runningSerials = Array(Set(
            runtimeStates.values.compactMap { $0.serial } +
            (trafficInspector.activeSerial.map { [$0] } ?? [])
        ))
        let adb = DroidBoxPaths.adbPath.path
        if FileManager.default.isExecutableFile(atPath: adb) {
            for serial in runningSerials {
                _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "settings put global http_proxy :0; settings delete global http_proxy"])
                _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "reverse", "--remove-all"])
                _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "sync; sync"])
                _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "emu", "kill"])
            }
        }
        if !runningSerials.isEmpty {
            try? await Task.sleep(nanoseconds: 900_000_000)
        }
        emulatorManager.stopAllInstances()
        for id in Array(runtimeStates.keys) {
            runtimeStates[id] = .stopped
        }
    }

    func installScrcpy() {
        guard !isInstallingScrcpy else { return }
        isInstallingScrcpy = true
        Task {
            defer { self.isInstallingScrcpy = false }
            do {
                try await toolchainManager.installCleanDisplayEngine { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                refreshToolchainStatus()
                showToast("✅ scrcpy 纯净无侧栏引擎已安装（下次启动虚拟机生效）")
            } catch {
                appendLog("❌ 安装 scrcpy 失败：\(error.localizedDescription)")
                showToast("安装 scrcpy 失败，请查看运行日志")
            }
        }
    }

    func uninstallScrcpy() {
        do {
            try toolchainManager.uninstallCleanDisplayEngine { line in
                Task { @MainActor in self.appendLog(line) }
            }
            refreshToolchainStatus()
            showToast("已移除 scrcpy，将使用原生模拟器窗口")
        } catch {
            appendLog("❌ 卸载 scrcpy 失败：\(error.localizedDescription)")
        }
    }

    /// 按需下载官方 Magisk 并为指定运行中实例自动修补对应系统镜像的 ramdisk
    func installAndPatchMagisk(for config: VMInstanceConfig? = nil) {
        guard !isInstallingMagisk else { return }
        isInstallingMagisk = true
        magiskInstallStageText = "准备拉取官方 Magisk..."

        // 优先使用传入的实例，否则自动寻找第一台正在运行的非 PlayStore 实例
        let candidate: (VMInstanceConfig, String)? = {
            if let cfg = config, let serial = runtimeStates[cfg.id]?.serial, !cfg.systemImagePackage.contains("playstore") {
                return (cfg, serial)
            }
            for inst in instances where !inst.systemImagePackage.contains("playstore") {
                if let serial = runtimeStates[inst.id]?.serial {
                    return (inst, serial)
                }
            }
            return nil
        }()

        Task {
            defer {
                self.isInstallingMagisk = false
                self.magiskInstallStageText = ""
                self.refreshToolchainStatus()
            }
            do {
                if let (targetConfig, serial) = candidate {
                    magiskInstallStageText = "正在下载官方 Magisk 并修补 \(targetConfig.displayName) 内核..."
                    _ = try await toolchainManager.patchRamdiskWithMagisk(for: targetConfig, runningSerial: serial) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    var updated = targetConfig
                    updated.enableMagiskRoot = true
                    updateInstanceConfig(updated)
                    showToast("✅ Magisk 内核修补完成并已为「\(targetConfig.displayName)」开启，请重启虚拟机生效！")
                } else {
                    magiskInstallStageText = "正在从 GitHub 下载官方 Magisk.apk..."
                    let tag = try await toolchainManager.downloadOfficialMagisk { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    showToast("✅ 已下载官方 Magisk \(tag)！请先启动一台非 PlayStore 虚拟机后再点一次自动修补内核")
                }
            } catch {
                appendLog("❌ Magisk 安装/修补失败：\(error.localizedDescription)")
                showToast(error.localizedDescription)
            }
        }
    }

    // MARK: - 虚拟机实例管理

    func reloadInstances() {
        instances = emulatorManager.loadAllConfigs()
        if selectedInstanceId == nil || !instances.contains(where: { $0.id == selectedInstanceId }) {
            selectedInstanceId = instances.first?.id
        }
    }

    func createInstance(_ config: VMInstanceConfig) async -> Bool {
        isBusyOperation = true
        defer { isBusyOperation = false }
        do {
            try await emulatorManager.createInstance(config) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            reloadInstances()
            selectedInstanceId = config.id
            showToast("✅ 已创建真机实例「\(config.displayName)」")
            return true
        } catch {
            appendLog("❌ 创建实例失败：\(error.localizedDescription)")
            showToast("创建失败：\(error.localizedDescription)")
            return false
        }
    }

    func updateInstanceConfig(_ config: VMInstanceConfig) {
        do {
            try emulatorManager.saveConfig(config)
            if let idx = instances.firstIndex(where: { $0.id == config.id }) {
                instances[idx] = config
            }
            showToast("配置已保存（下次启动生效）")
        } catch {
            appendLog("❌ 保存配置失败：\(error.localizedDescription)")
        }
    }

    /// 随时快速重命名虚拟机（运行中也可直接改名，立即更新侧边栏与配置，下次开窗自动使用新标题）
    func renameInstance(_ config: VMInstanceConfig, to newName: String) {
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != config.displayName else { return }
        var updated = config
        updated.displayName = trimmed
        do {
            try emulatorManager.saveConfig(updated)
            if let idx = instances.firstIndex(where: { $0.id == config.id }) {
                instances[idx] = updated
            }
            appendLog("✏️ 已重命名虚拟机：「\(config.displayName)」→「\(trimmed)」")
            showToast("✏️ 已改名为「\(trimmed)」")
        } catch {
            appendLog("❌ 重命名失败：\(error.localizedDescription)")
        }
    }

    func cloneInstance(_ source: VMInstanceConfig) {
        guard !(runtimeStates[source.id]?.isRunning ?? false) else {
            showToast("请先停止该虚拟机再进行克隆")
            return
        }
        isBusyOperation = true
        Task {
            defer { self.isBusyOperation = false }
            do {
                let cloned = try await emulatorManager.cloneInstance(
                    source: source,
                    newDisplayName: "\(source.displayName) - 分身"
                ) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                reloadInstances()
                selectedInstanceId = cloned.id
                showToast("✅ 多开克隆完成：\(cloned.displayName)")
            } catch {
                appendLog("❌ 克隆失败：\(error.localizedDescription)")
                showToast("克隆失败，请查看日志")
            }
        }
    }

    func deleteInstance(_ config: VMInstanceConfig) {
        guard !(runtimeStates[config.id]?.isRunning ?? false) else {
            showToast("请先关闭正在运行的虚拟机")
            return
        }
        do {
            try emulatorManager.deleteInstance(id: config.id) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            reloadInstances()
            showToast("已删除实例「\(config.displayName)」")
        } catch {
            appendLog("❌ 删除失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 启停与开机自动国内优化

    func startInstance(_ config: VMInstanceConfig, sandboxMode: Bool = false, coldBoot: Bool = false) {
        guard toolchainStatus.isCoreReady else {
            showToast("核心引擎尚未安装，请先点击顶部一键初始化")
            return
        }
        if runtimeStates[config.id]?.isRunning == true || runtimeStates[config.id]?.isBusy == true {
            return
        }

        runtimeStates[config.id] = .starting
        Task {
            let onlineSerials = await adbService.listOnlineEmulators()
            let usedPorts = Set(onlineSerials.compactMap { Int($0.replacingOccurrences(of: "emulator-", with: "")) })
            let port = emulatorManager.allocateFreePort(existingOnlinePorts: usedPorts)
            let serial = "emulator-\(port)"

            do {
                try emulatorManager.launchInstance(
                    config,
                    port: port,
                    sandboxMode: sandboxMode,
                    coldBoot: coldBoot,
                    onLog: { line in
                        Task { @MainActor in self.appendLog(line) }
                    },
                    onTerminate: { exitCode in
                        Task { @MainActor in
                            self.runtimeStates[config.id] = .stopped
                            self.appendLog("⏹ 实例「\(config.displayName)」已关闭 (退出码 \(exitCode))")
                            if self.keymapTargetInstanceId == config.id {
                                self.stopKeymap()
                            }
                        }
                    }
                )

                // 保持 .starting 状态直到系统真正完成开机，避免无侧栏模式下长达数十秒黑箱却提前误报「运行中」
                showToast("🚀 正在启动「\(config.displayName)」，开机完成后将自动弹出并置顶手机画面...")

                let booted = await adbService.waitForBoot(serial: serial, timeoutSeconds: 120)
                // 若等待期间进程已退出或用户取消了启动，则中止后续流程
                guard runtimeStates[config.id] == .starting else { return }

                runtimeStates[config.id] = .running(consolePort: port, serial: serial, sandboxMode: sandboxMode)
                if booted {
                    appendLog("🎉 「\(config.displayName)」系统已就绪 (\(serial))")
                } else {
                    appendLog("⚠️ 等待系统开机超时，仍尝试打开显示窗口 (\(serial))")
                }

                if DroidBoxPaths.hasCleanDisplayEngine {
                    emulatorManager.launchCleanDisplay(for: config, serial: serial) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                } else {
                    _ = emulatorManager.bringDisplayToFront(id: config.id)
                }
                showToast("📱 「\(config.displayName)」已就绪，手机窗口已置顶显示")
                if config.enableChinaLocalization {
                    _ = await adbService.applyChinaLocalization(serial: serial, carrier: config.carrierPreset) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                } else {
                    _ = await adbService.applyCarrierPreset(serial: serial, carrier: config.carrierPreset) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                }
                // 开机自动执行虚拟机环境优化（纯净无插件模式仅激活传感器微抖与电池拟真，绝不触发 adb root 断开投屏；启用 Magisk 时同步抹除属性）
                _ = await adbService.applyVMStealthHardening(
                    serial: serial,
                    instanceId: config.id,
                    manufacturer: config.deviceManufacturer,
                    model: config.deviceModel,
                    carrier: config.carrierPreset,
                    allowMagiskResetprop: config.enableMagiskRoot
                ) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                if config.isolateNetwork {
                    await adbService.setNetworkIsolated(serial: serial, isolated: true) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                }
                await refreshSnapshots(for: config)
                await refreshInstalledApps(for: config)
            } catch {
                runtimeStates[config.id] = .stopped
                appendLog("❌ 启动失败：\(error.localizedDescription)")
                showToast("启动失败：\(error.localizedDescription)")
            }
        }
    }

    func openCleanDisplay(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        if DroidBoxPaths.hasCleanDisplayEngine {
            emulatorManager.launchCleanDisplay(for: config, serial: serial) { line in
                Task { @MainActor in self.appendLog(line) }
            }
        } else {
            _ = emulatorManager.bringDisplayToFront(id: config.id)
        }
    }

    func stopInstance(_ config: VMInstanceConfig) {
        guard let state = runtimeStates[config.id], (state.isRunning || state == .starting) else { return }
        let serial = state.serial
        runtimeStates[config.id] = .stopping
        if keymapTargetInstanceId == config.id {
            stopKeymap()
        }
        Task {
            await emulatorManager.stopInstance(id: config.id, serial: serial)
            runtimeStates[config.id] = .stopped
        }
    }

    // MARK: - ADB 工具操作（Root / APK / 文件 / 沙箱 / 定位 / 手机身份校验 / 快照）

    func enableRoot(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            let ok = await adbService.enableRoot(serial: serial) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            showToast(ok ? "🔓 已获取 ADB Root 权限" : "当前镜像不支持 Root（请使用纯净 AOSP 或 Google APIs 镜像）")
        }
    }

    func applyChinaLocalizationNow(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            _ = await adbService.applyChinaLocalization(serial: serial, carrier: config.carrierPreset) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            showToast("🇨🇳 已应用简体中文、\(config.carrierPreset.operatorName)与国内网络优化")
        }
    }

    func applyPrivacyFirewallNow(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            let cnt = await adbService.applyPrivacyFirewall(serial: serial) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            showToast("🛡 隐私防火墙已生效：已对 \(cnt) 个应用禁用剪贴板读取/使用统计，并锁定定位仅前台可用")
        }
    }

    func applyVMStealthHardeningNow(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            let res = await adbService.applyVMStealthHardening(
                serial: serial,
                instanceId: config.id,
                manufacturer: config.deviceManufacturer,
                model: config.deviceModel,
                carrier: config.carrierPreset,
                allowMagiskResetprop: config.enableMagiskRoot
            ) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            if res.appliedProps {
                showToast("🛡 深度抹痕完成：已清理百余项模拟器属性并激活手持传感器微抖！")
            } else {
                showToast("🛡 已激活纯净无插件模式：手持传感器微抖 + 电池拟真已生效")
            }
        }
    }

    func switchCarrierNow(for config: VMInstanceConfig, carrier: CarrierPreset) {
        var updated = config
        updated.carrierPreset = carrier
        updateInstanceConfig(updated)
        if let serial = runtimeStates[config.id]?.serial {
            Task {
                _ = await adbService.applyCarrierPreset(serial: serial, carrier: carrier) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                showToast("📶 已写入虚拟 SIM 卡：\(carrier.operatorName) (\(carrier.numericCode))，请关闭并重启虚拟机使基带/状态栏生效")
            }
        } else {
            showToast("📶 已配置虚拟 SIM 卡：\(carrier.operatorName) (\(carrier.numericCode))，下次启动生效")
        }
    }

    func verifyPhoneIdentityNow(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            let report = await adbService.verifyPhoneIdentity(serial: serial)
            appendLog("📱 [手机身份自检 - \(config.displayName)]\n\(report)")
            showToast(report.contains("严格判定为手机") ? "✅ 自检通过：App 识别为真机手机" : "自检完成，请查看日志")
        }
    }

    func installAPKs(urls: [URL], for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else {
            showToast("请先启动该虚拟机再安装 APK")
            return
        }
        Task {
            var installedAnyAPK = false
            for url in urls {
                if url.pathExtension.lowercased() == "apk" {
                    let ok = await adbService.installAPK(serial: serial, apkURL: url) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    if ok { installedAnyAPK = true }
                    showToast(ok ? "✅ 已安装 \(url.lastPathComponent)" : "❌ 安装失败：\(url.lastPathComponent)")
                } else {
                    let ok = await adbService.pushFile(serial: serial, fileURL: url) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    showToast(ok ? "📤 已传输 \(url.lastPathComponent) 到虚拟机下载目录" : "传输失败")
                }
            }
            if installedAnyAPK {
                await refreshInstalledApps(for: config)
            }
        }
    }

    /// 在指定设备（真机或虚拟机）上直接打开已安装的应用并置顶画面
    func openInstalledApp(packageName: String, displayName: String, serial: String, targetName: String) {
        Task {
            await adbService.launchApp(serial: serial, packageName: packageName) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            if let vm = instances.first(where: { runtimeStates[$0.id]?.serial == serial }) {
                openCleanDisplay(for: vm)
            } else if let phys = physicalDevices.first(where: { $0.serial == serial }) {
                openCleanDisplayForPhysicalDevice(phys)
            }
            showToast("🚀 已在「\(targetName)」打开 \(displayName)")
        }
    }

    /// 在目标虚拟机上直接打开已安装的应用并置顶显示手机窗口
    func openInstalledApp(packageName: String, displayName: String, on config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else {
            showToast("请先启动虚拟机「\(config.displayName)」")
            return
        }
        openInstalledApp(packageName: packageName, displayName: displayName, serial: serial, targetName: config.displayName)
    }

    /// 取消正在进行的 App 下载任务并清理临时分片
    func cancelAppDownload(packageName: String) {
        if let task = appDownloadTasks.removeValue(forKey: packageName) {
            task.cancel()
        }
        installingAppPackages.remove(packageName)
        appInstallStatusText.removeValue(forKey: packageName)
        appDownloadProgress.removeValue(forKey: packageName)
        appendLog("⏹ 已取消下载：\(packageName)")
        showToast("已取消下载")
    }

    /// 从内置应用搜索中心一键 6 线程下载 64 位纯净 APK 并安装/更新到指定真机或虚拟机
    func downloadAndInstallApp(
        _ app: AppSearchResult,
        toSerial serial: String,
        targetName: String,
        isUpdate: Bool = false
    ) {
        guard !installingAppPackages.contains(app.packageName) else { return }
        installingAppPackages.insert(app.packageName)
        appDownloadProgress[app.packageName] = 0.02
        appInstallStatusText[app.packageName] = isUpdate ? "解析新版 64 位直链..." : "解析 64 位直链..."

        let pkg = app.packageName
        let task = Task { [weak self] in
            guard let self else { return }
            defer {
                self.appDownloadTasks.removeValue(forKey: pkg)
                self.installingAppPackages.remove(pkg)
                self.appInstallStatusText.removeValue(forKey: pkg)
                self.appDownloadProgress.removeValue(forKey: pkg)
            }
            do {
                let apkURL = try await self.appStoreService.downloadCleanAPK(
                    for: app,
                    onProgress: { frac, text in
                        Task { @MainActor in
                            guard self.installingAppPackages.contains(pkg) else { return }
                            self.appDownloadProgress[pkg] = frac
                            self.appInstallStatusText[pkg] = text
                        }
                    },
                    onLog: { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                )
                try Task.checkCancellation()
                self.appDownloadProgress[pkg] = 0.98
                self.appInstallStatusText[pkg] = isUpdate ? "正在覆盖更新..." : "正在安装到手机..."
                let ok = await self.adbService.installAPK(serial: serial, apkURL: apkURL) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                try? FileManager.default.removeItem(at: apkURL)
                if ok {
                    await self.refreshInstalledApps(forSerial: serial)
                }
                let verb = isUpdate ? "更新" : "安装"
                self.showToast(ok ? "✅ 已为「\(targetName)」\(verb)「\(app.name)」" : "❌ \(verb)「\(app.name)」失败，请查看日志")
            } catch is CancellationError {
                // 用户主动取消，不弹报错
            } catch {
                self.appendLog("❌ 获取「\(app.name)」失败：\(error.localizedDescription)")
                self.showToast(error.localizedDescription)
            }
        }
        appDownloadTasks[pkg] = task
    }

    func downloadAndInstallApp(_ app: AppSearchResult, to config: VMInstanceConfig, isUpdate: Bool = false) {
        guard let serial = runtimeStates[config.id]?.serial else {
            showToast("请先启动虚拟机「\(config.displayName)」")
            return
        }
        downloadAndInstallApp(app, toSerial: serial, targetName: config.displayName, isUpdate: isUpdate)
    }

    // MARK: - 物理真机辅助操作（投屏、装包、无线调试、录屏）

    func openCleanDisplayForPhysicalDevice(_ device: ConnectedAndroidDevice) {
        guard device.isReady else {
            showToast("请先在真机屏幕上点击「允许 USB 调试」")
            return
        }
        guard DroidBoxPaths.hasCleanDisplayEngine else {
            showToast("请先在「系统镜像中心」一键安装 scrcpy 显示引擎")
            return
        }
        emulatorManager.launchCleanDisplayForPhysicalDevice(serial: device.serial, displayName: device.displayName) { line in
            Task { @MainActor in self.appendLog(line) }
        }
    }

    func installFiles(urls: [URL], toSerial serial: String, targetName: String) {
        Task {
            var installedAnyAPK = false
            for url in urls {
                if url.pathExtension.lowercased() == "apk" {
                    let ok = await adbService.installAPK(serial: serial, apkURL: url) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    if ok { installedAnyAPK = true }
                    showToast(ok ? "✅ 已安装 \(url.lastPathComponent) 到「\(targetName)」" : "❌ 安装失败：\(url.lastPathComponent)")
                } else {
                    let ok = await adbService.pushFile(serial: serial, fileURL: url) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    showToast(ok ? "📤 已传送 \(url.lastPathComponent) 到「\(targetName)」下载目录" : "传输失败")
                }
            }
            if installedAnyAPK {
                await refreshInstalledApps(forSerial: serial)
            }
        }
    }

    func connectWirelessPhysicalDevice(address: String) {
        Task {
            let (ok, msg) = await adbService.connectWirelessDevice(address: address) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            if ok {
                await syncRunningEmulatorsFromADB()
                showToast("📶 无线真机已连接：\(address)")
            } else {
                showToast("❌ 无线连接失败：\(msg)")
            }
        }
    }

    func disconnectWirelessPhysicalDevice(serial: String) {
        Task {
            await adbService.disconnectWirelessDevice(address: serial) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            agentAPIServer.touchEngine.resetDevice(serial)
            if selectedPhysicalSerial == serial {
                selectedPhysicalSerial = nil
            }
            await syncRunningEmulatorsFromADB()
            showToast("🔌 已断开无线真机")
        }
    }

    func toggleScreenRecordingForSerial(serial: String, displayName: String) {
        if recordingSerials.contains(serial) {
            recordingSerials.remove(serial)
            Task {
                if let url = await adbService.stopScreenRecording(serial: serial, displayName: displayName, onLog: { l in Task { @MainActor in self.appendLog(l) } }) {
                    showToast("🎬 高清录屏已保存至桌面：\(url.lastPathComponent)")
                }
            }
        } else {
            if adbService.startScreenRecording(serial: serial, onLog: { l in Task { @MainActor in self.appendLog(l) } }) {
                recordingSerials.insert(serial)
                showToast("🔴 正在录制「\(displayName)」屏幕，再次点击即可保存至桌面")
            }
        }
    }

    func refreshConnectedDevicesNow() async {
        await syncRunningEmulatorsFromADB()
    }

    // MARK: - v1.2 商业模拟器增强：一键精装美化（iPhone无抽屉桌面+防误触）、已装App管理、录屏、多开平铺与批量启停

    /// 方案 1 一键精装美化：
    /// 1. 隐藏复古 WebView 测试壳 + 启用鼠标防误触底部三键导航 + 0.5x 高刷丝滑动画 + 深色美学主题 + 国内优化
    /// 2. 自动安装内置零广告 iPhone 风格无抽屉桌面 (DroidHome.apk) 并设为默认主屏幕
    /// 3. 自动免梯安装 Via 现代轻快浏览器
    func runOneClickBeautify(for config: VMInstanceConfig, installViaBrowser: Bool = true, darkMode: Bool = true) {
        guard let serial = runtimeStates[config.id]?.serial else {
            showToast("请先启动该虚拟机")
            return
        }
        isBusyOperation = true
        showToast("✨ 正在精装美化（安装 iPhone 无抽屉桌面 + 防误触优化）...")

        Task {
            defer { self.isBusyOperation = false }
            _ = await adbService.applyOneClickBeautify(serial: serial, darkMode: darkMode) { line in
                Task { @MainActor in self.appendLog(line) }
            }

            // 安装内置 DroidHome（纯无抽屉 iPhone 逻辑桌面）并设为默认主屏幕
            if let homeApk = locateBundledResource(named: "DroidHome", ext: "apk") {
                appendLog("🏠 正在安装零广告 iPhone 风格无抽屉桌面 (DroidHome)...")
                var ok = await adbService.installAPK(serial: serial, apkURL: homeApk) { line in
                    Task { @MainActor in self.appendLog(line) }
                }
                if !ok {
                    // 兼容签名升级：若旧版签名不一致则自动卸载旧版后干净重装
                    _ = await adbService.uninstallApp(serial: serial, packageName: "com.droidbox.home") { _ in }
                    ok = await adbService.installAPK(serial: serial, apkURL: homeApk) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                }
                if ok {
                    _ = await adbService.setDefaultHomeLauncher(serial: serial, packageName: "com.droidbox.home") { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                }
            }

            if installViaBrowser {
                let via = AppSearchResult(
                    packageName: "mark.via",
                    name: "Via浏览器",
                    summary: "极简轻量现代浏览器",
                    iconURL: "",
                    metaText: "",
                    sourceRaw: AppSearchSource.chinaMainstream.rawValue
                )
                do {
                    let apkURL = try await appStoreService.downloadCleanAPK(for: via) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    _ = await adbService.installAPK(serial: serial, apkURL: apkURL) { line in
                        Task { @MainActor in self.appendLog(line) }
                    }
                    try? FileManager.default.removeItem(at: apkURL)
                } catch {
                    appendLog("⚠️ Via 浏览器自动安装跳过（可在「搜索安装 App」手动装）：\(error.localizedDescription)")
                }
            }

            await refreshInstalledApps(for: config)
            showToast("✨ 精装完成！已切换为 iPhone 无抽屉桌面 + 鼠标防误触导航")
        }
    }

    private func locateBundledResource(named name: String, ext: String) -> URL? {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) {
            return url
        }
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/\(name).\(ext)")
        if FileManager.default.fileExists(atPath: cwdURL.path) {
            return cwdURL
        }
        return nil
    }

    func refreshInstalledApps(for config: VMInstanceConfig) async {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        let list = await adbService.listInstalledUserApps(serial: serial)
        installedAppsByInstance[config.id] = list
        installedAppsBySerial[serial] = list
    }

    func refreshInstalledApps(forSerial serial: String) async {
        let list = await adbService.listInstalledUserApps(serial: serial)
        installedAppsBySerial[serial] = list
        if let vm = instances.first(where: { runtimeStates[$0.id]?.serial == serial }) {
            installedAppsByInstance[vm.id] = list
        }
    }

    func toggleScreenRecording(for config: VMInstanceConfig) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        if recordingInstances.contains(config.id) {
            recordingInstances.remove(config.id)
            Task {
                if let url = await adbService.stopScreenRecording(serial: serial, displayName: config.displayName, onLog: { l in Task { @MainActor in self.appendLog(l) } }) {
                    showToast("🎬 高清录屏已保存至桌面：\(url.lastPathComponent)")
                }
            }
        } else {
            if adbService.startScreenRecording(serial: serial, onLog: { l in Task { @MainActor in self.appendLog(l) } }) {
                recordingInstances.insert(config.id)
                showToast("🔴 正在高清录屏，再次点击即可停止并保存到桌面")
            }
        }
    }

    /// 多开总控：一键启动所有未运行实例 / 一键关闭全部 / 窗口自动平铺排列
    func startAllInstances() {
        guard toolchainStatus.isCoreReady else { return }
        for inst in instances where !(runtimeStates[inst.id]?.isRunning ?? false) {
            startInstance(inst, sandboxMode: false, coldBoot: false)
        }
        showToast("🚀 正在批量启动全部虚拟机...")
    }

    func stopAllRunningInstances() {
        for inst in instances where runtimeStates[inst.id]?.isRunning == true {
            stopInstance(inst)
        }
        showToast("⏹ 正在关闭全部运行中的虚拟机...")
    }

    func tileAllRunningWindows() {
        guard keymapEngine.checkAccessibilityPermission(prompt: true) else {
            showToast("请在「系统设置 → 隐私与安全性 → 辅助功能」授权 DroidBox 后重试窗口排列")
            return
        }
        let count = windowTracker.tileAllEmulatorWindows()
        showToast(count > 0 ? "🪟 已将 \(count) 台运行中的手机窗口整齐平铺排列" : "未检测到正在显示的虚拟机窗口")
    }

    func refreshSnapshots(for config: VMInstanceConfig) async {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        let list = await adbService.listSnapshots(serial: serial, cleanBaselineName: config.cleanSnapshotName)
        snapshotsByInstance[config.id] = list
    }

    func saveSnapshot(for config: VMInstanceConfig, name: String) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        let cleanName = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: " ", with: "_")
        guard !cleanName.isEmpty else { return }
        Task {
            let ok = await adbService.saveSnapshot(serial: serial, name: cleanName) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            if ok {
                await refreshSnapshots(for: config)
                await refreshInstalledApps(for: config)
                showToast("💾 快照「\(cleanName)」已保存")
            }
        }
    }

    func loadSnapshot(for config: VMInstanceConfig, name: String) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            let ok = await adbService.loadSnapshot(serial: serial, name: name) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            if ok { showToast("⏪ 已恢复快照「\(name)」") }
        }
    }

    func deleteSnapshot(for config: VMInstanceConfig, name: String) {
        guard let serial = runtimeStates[config.id]?.serial else { return }
        Task {
            let ok = await adbService.deleteSnapshot(serial: serial, name: name) { line in
                Task { @MainActor in self.appendLog(line) }
            }
            if ok { await refreshSnapshots(for: config) }
        }
    }

    // MARK: - 手游键鼠映射管理与悬浮层

    private func loadKeymapProfiles() {
        var loaded: [KeymapProfile] = KeymapProfile.builtInPresets
        let fm = FileManager.default
        if let files = try? fm.contentsOfDirectory(at: DroidBoxPaths.keymapsDir, includingPropertiesForKeys: nil) {
            let decoder = JSONDecoder()
            for file in files where file.pathExtension == "json" {
                if let data = try? Data(contentsOf: file),
                   let profile = try? decoder.decode(KeymapProfile.self, from: data) {
                    if let idx = loaded.firstIndex(where: { $0.id == profile.id }) {
                        loaded[idx] = profile
                    } else {
                        loaded.append(profile)
                    }
                }
            }
        }
        keymapProfiles = loaded
    }

    func saveKeymapProfile(_ profile: KeymapProfile) {
        if let idx = keymapProfiles.firstIndex(where: { $0.id == profile.id }) {
            keymapProfiles[idx] = profile
        } else {
            keymapProfiles.append(profile)
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted]
        if let data = try? encoder.encode(profile) {
            let url = DroidBoxPaths.keymapsDir.appendingPathComponent("\(profile.id).json")
            try? data.write(to: url, options: .atomic)
        }
        if keymapEngine.isActive && keymapEngine.activeProfile.id == profile.id {
            keymapEngine.updateProfile(profile)
        }
    }

    func toggleKeymap(for config: VMInstanceConfig) {
        if keymapEngine.isActive && keymapTargetInstanceId == config.id {
            stopKeymap()
            return
        }
        guard let state = runtimeStates[config.id],
              let serial = state.serial,
              let port = state.consolePort else {
            showToast("请先启动目标虚拟机，再开启手游键鼠映射")
            return
        }

        let profileId = config.keymapProfileId ?? selectedKeymapProfileId
        let profile = keymapProfiles.first(where: { $0.id == profileId }) ?? selectedKeymapProfile
        selectedKeymapProfileId = profile.id
        keymapTargetInstanceId = config.id

        let syncPorts: [Int] = syncKeymapToAllRunning
            ? runtimeStates.values.compactMap { $0.consolePort }.filter { $0 != port }
            : []
        keymapEngine.start(serial: serial, consolePort: port, avdHint: config.id, profile: profile, syncPorts: syncPorts)
        if keymapEngine.isActive {
            appendLog("🎮 已开启低延迟手游键鼠映射：\(profile.name) -> \(config.displayName)")
            showToast("🎮 键鼠映射已开启（点击模拟器画面即可用 WASD + 技能键游玩）")
        } else {
            showToast(keymapEngine.statusMessage)
        }
    }

    func stopKeymap() {
        keymapEngine.isEditMode = false
        keymapEngine.stop()
        overlayController.hide()
        keymapTargetInstanceId = nil
    }

    func toggleKeymapEditMode() {
        guard keymapEngine.isActive else {
            showToast("请先针对运行中的虚拟机开启键鼠映射")
            return
        }
        keymapEngine.isEditMode.toggle()
        overlayController.setEditMode(keymapEngine.isEditMode)
        if keymapEngine.isEditMode {
            showToast("✏️ 进入拖拽摆键模式：直接在模拟器画面上拖动摇杆与技能圈，完成后点击保存")
        } else {
            saveKeymapProfile(keymapEngine.activeProfile)
            showToast("✅ 键位布局已保存并切回游玩模式")
        }
    }

    private func setupKeymapOverlayBinding() {
        overlayController.configure(engine: keymapEngine) { [weak self] updatedProfile in
            self?.saveKeymapProfile(updatedProfile)
        }

        keymapEngine.onWindowFrameChanged = { [weak self] tracked in
            guard let self else { return }
            if let tracked, self.keymapEngine.isActive, (self.showOverlayHUD || self.keymapEngine.isEditMode) {
                self.overlayController.updateFrame(tracked.appKitFrame, isEditMode: self.keymapEngine.isEditMode)
            } else {
                self.overlayController.hide()
            }
        }
    }

    private func startPolling() {
        Task { await syncRunningEmulatorsFromADB() }
        statusPollTimer = Timer.scheduledTimer(withTimeInterval: 3.0, repeats: true) { [weak self] _ in
            Task { @MainActor in
                self?.keymapEngine.checkAccessibilityPermission(prompt: false)
                await self?.syncRunningEmulatorsFromADB()
            }
        }
    }

    /// 自动发现并无缝接管已连接的物理真机（USB / 无线调试）与运行中的本机虚拟机
    private func syncRunningEmulatorsFromADB() async {
        guard toolchainStatus.hasPlatformTools else { return }
        let allConnected = await adbService.listConnectedDevices()

        // 1. 同步物理真机列表（USB + 无线）
        let prevPhysSerials = Set(physicalDevices.filter { $0.isReady }.map(\.serial))
        let currentPhys = allConnected.filter { $0.isPhysical }
        physicalDevices = currentPhys

        // 清理已拔出真机的选中态与 uinput 会话
        let currentPhysSet = Set(currentPhys.map(\.serial))
        if let sel = selectedPhysicalSerial, !currentPhysSet.contains(sel) {
            selectedPhysicalSerial = nil
        }
        for gone in prevPhysSerials.subtracting(currentPhysSet) {
            agentAPIServer.touchEngine.resetDevice(gone)
        }
        for dev in currentPhys where dev.isReady && !prevPhysSerials.contains(dev.serial) {
            appendLog("📱 检测到已连接物理真机：\(dev.displayName) (\(dev.serial) · \(dev.kind.label))")
            Task { await self.refreshInstalledApps(forSerial: dev.serial) }
        }

        // 2. 同步本机运行中的虚拟机
        let online = Set(allConnected.filter { !$0.isPhysical && $0.isReady }.map(\.serial))
        var onlineByAvd: [String: (Int, String)] = [:]
        for serial in online {
            if let port = Int(serial.replacingOccurrences(of: "emulator-", with: "")),
               let avdName = await adbService.getAVDName(serial: serial) {
                onlineByAvd[avdName] = (port, serial)
            }
        }
        for inst in instances {
            if let (port, serial) = onlineByAvd[inst.id] {
                if case .stopped = (runtimeStates[inst.id] ?? .stopped) {
                    runtimeStates[inst.id] = .running(consolePort: port, serial: serial, sandboxMode: false)
                    Task { await self.refreshInstalledApps(for: inst) }
                }
            } else if case .running = (runtimeStates[inst.id] ?? .stopped) {
                if let oldSerial = runtimeStates[inst.id]?.serial {
                    agentAPIServer.touchEngine.resetDevice(oldSerial)
                }
                runtimeStates[inst.id] = .stopped
            }
        }
        resourceUsageByInstance = await windowTracker.fetchResourceUsageByAVD()
        // 每 6 秒维持拟真手持传感器微抖与自然电池温度；每 15 秒维持纯硬件 GNSS 定位心跳
        pollTickCount += 1
        if pollTickCount % 2 == 0 && !online.isEmpty {
            await adbService.heartbeatHumanTelemetry(onlineEmulators: online)
        }
        if pollTickCount % 5 == 0 && !online.isEmpty {
            await adbService.heartbeatGeoLocations(onlineSerials: online)
        }
        if keymapEngine.isActive, let primaryPort = keymapTargetInstanceId.flatMap({ runtimeStates[$0]?.consolePort }) {
            let extraPorts = syncKeymapToAllRunning
                ? runtimeStates.values.compactMap { $0.consolePort }.filter { $0 != primaryPort }
                : []
            keymapEngine.updateSyncPorts(extraPorts)
        }
    }
}
