import Foundation
import AppKit

/// 管理所有虚拟机实例的创建、多开端口分配、硬件调优、克隆、删除与启停
final class EmulatorManager {
    private var runningProcesses: [String: Process] = [:]
    private var displayProcesses: [String: Process] = [:]
    private var assignedPorts: [String: Int] = [:]
    private let lock = NSLock()

    // MARK: - 配置持久化

    func loadAllConfigs() -> [VMInstanceConfig] {
        try? DroidBoxPaths.ensureDirectoriesExist()
        let fm = FileManager.default
        guard let files = try? fm.contentsOfDirectory(
            at: DroidBoxPaths.profilesDir,
            includingPropertiesForKeys: nil
        ) else { return [] }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        var configs: [VMInstanceConfig] = []
        for file in files where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file),
               let config = try? decoder.decode(VMInstanceConfig.self, from: data) {
                // 仅保留对应 AVD 目录仍存在的实例
                let avdFolder = DroidBoxPaths.avdDir.appendingPathComponent("\(config.id).avd")
                if fm.fileExists(atPath: avdFolder.path) {
                    configs.append(config)
                }
            }
        }
        return configs.sorted { $0.createdAt > $1.createdAt }
    }

    func saveConfig(_ config: VMInstanceConfig) throws {
        try DroidBoxPaths.ensureDirectoriesExist()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        let data = try encoder.encode(config)
        let url = DroidBoxPaths.profilesDir.appendingPathComponent("\(config.id).json")
        try data.write(to: url, options: .atomic)
        // 同步回写 AVD config.ini
        try? applyHardwareTuningToAVD(config)
    }

    // MARK: - 创建、克隆与删除

    func createInstance(
        _ config: VMInstanceConfig,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        try DroidBoxPaths.ensureDirectoriesExist()
        onLog("▶ 正在创建虚拟机实例：\(config.displayName) (\(config.id))...")

        let avdPath = DroidBoxPaths.avdDir.appendingPathComponent("\(config.id).avd")
        let res = await ShellRunner.run(
            executable: DroidBoxPaths.avdManagerPath.path,
            arguments: [
                "create", "avd",
                "--force",
                "--name", config.id,
                "--package", config.systemImagePackage,
                "--abi", "arm64-v8a",
                "--path", avdPath.path
            ],
            stdinInput: "no\n",
            onOutput: onLog
        )

        guard res.isSuccess else {
            throw NSError(
                domain: "DroidBox",
                code: 201,
                userInfo: [NSLocalizedDescriptionKey: "创建 AVD 失败：\(res.combinedOutput)"]
            )
        }

        try applyHardwareTuningToAVD(config)
        try saveConfig(config)
        onLog("✅ 实例「\(config.displayName)」创建成功并已应用 Apple Silicon 高性能调优")
    }

    /// 深度写入 AVD config.ini（原生硬件加速、高分辨率、独立设备属性、多点触控与键盘支持）
    func applyHardwareTuningToAVD(_ config: VMInstanceConfig) throws {
        let configIniURL = DroidBoxPaths.avdDir
            .appendingPathComponent("\(config.id).avd")
            .appendingPathComponent("config.ini")
        guard FileManager.default.fileExists(atPath: configIniURL.path) else { return }

        var content = (try? String(contentsOf: configIniURL, encoding: .utf8)) ?? ""
        var lines = content.components(separatedBy: .newlines)
        var kv: [String: String] = [:]
        var keyOrder: [String] = []

        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty || trimmed.hasPrefix("#") { continue }
            if let eqIdx = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eqIdx]).trimmingCharacters(in: .whitespaces)
                let v = String(trimmed[trimmed.index(after: eqIdx)...]).trimmingCharacters(in: .whitespaces)
                if kv[k] == nil { keyOrder.append(k) }
                kv[k] = v
            }
        }

        let isPlayStore = config.systemImagePackage.contains("playstore")
        // 真机手机形态防平板识别强化：确保竖屏手机物理规格 + 蜂窝基带 + 全套手机传感器
        let finalWidth = config.enforcePhoneIdentity ? min(config.customWidth, config.customHeight) : config.customWidth
        let finalHeight = config.enforcePhoneIdentity ? max(config.customWidth, config.customHeight) : config.customHeight
        let minDpCheck = Double(finalWidth) / max(1.0, Double(config.customDPI) / 160.0)
        // 若用户自定义 DPI 导致 sw >= 540dp，自动校正 DPI 确保被系统与所有 App 严格识别为手机而非平板
        let finalDPI = (config.enforcePhoneIdentity && minDpCheck >= 540.0)
            ? max(config.customDPI, Int((Double(finalWidth) / 393.0 * 160.0).rounded()))
            : config.customDPI

        let overrides: [(String, String)] = [
            ("AvdId", config.id),
            ("avd.ini.displayname", config.displayName),
            ("hw.cpu.ncore", "\(config.cpuCores)"),
            ("hw.ramSize", "\(config.ramMB)"),
            ("vm.heapSize", "512"),
            ("disk.dataPartition.size", "\(config.diskSizeMB)M"),
            ("hw.lcd.width", "\(finalWidth)"),
            ("hw.lcd.height", "\(finalHeight)"),
            ("hw.lcd.density", "\(finalDPI)"),
            ("hw.gpu.enabled", "yes"),
            ("hw.gpu.mode", "host"),
            ("hw.keyboard", "yes"),
            ("hw.mainKeys", "no"),
            ("hw.dPad", "no"),
            ("hw.trackBall", "no"),
            ("hw.gsmModem", "yes"),
            ("hw.gps", "yes"),
            ("hw.accelerometer", "yes"),
            ("hw.sensors.gyroscope", "yes"),
            ("hw.sensors.magnetic_field", "yes"),
            ("hw.sensors.light", "yes"),
            ("hw.sensors.orientation", "yes"),
            ("hw.sensors.proximity", "yes"),
            ("hw.audioInput", "yes"),
            ("hw.audioOutput", "yes"),
            ("hw.camera.back", "emulated"),
            ("hw.camera.front", "emulated"),
            ("hw.initialOrientation", "portrait"),
            ("PlayStore.enabled", isPlayStore ? "yes" : "no"),
            ("hw.device.manufacturer", config.deviceManufacturer),
            ("hw.device.name", config.deviceModel),
            ("showDeviceFrame", "no"),
            ("skin.dynamic", "yes"),
            ("fastboot.chosenSnapshotFile", ""),
            ("fastboot.forceChosenSnapshotBoot", "no"),
            ("fastboot.forceColdBoot", "no"),
            ("fastboot.forceFastBoot", "yes")
        ]

        for (k, v) in overrides {
            if kv[k] == nil { keyOrder.append(k) }
            kv[k] = v
        }

        lines = keyOrder.compactMap { key in
            guard let val = kv[key] else { return nil }
            return "\(key)=\(val)"
        }
        content = lines.joined(separator: "\n") + "\n"
        try content.write(to: configIniURL, atomically: true, encoding: .utf8)
        // 同步改写 AVD 底层 modem_simulator 虚拟 SIM 卡配置（真正改变系统控制中心与 RIL 报出的运营商！）
        applyCarrierToModemSimulator(config)
    }

    /// 修改 AVD/modem_simulator 底层虚拟 SIM 卡（numeric_operator.xml 与 iccprofile_for_sim0.xml），
    /// 彻底替换模拟器出厂写死的美国 T-Mobile (310260)，让 Android RIL 基带与控制中心原生显示所选国内运营商
    func applyCarrierToModemSimulator(_ config: VMInstanceConfig) {
        let avdDir = DroidBoxPaths.avdDir.appendingPathComponent("\(config.id).avd")
        let modemDir = avdDir.appendingPathComponent("modem_simulator")
        let fm = FileManager.default

        // 新建 AVD 首次开机前尚未生成 modem_simulator 目录，主动从系统镜像模板预置过来，确保首次开机即显示国内运营商而非 T-Mobile
        if !fm.fileExists(atPath: modemDir.path) {
            let relImgPath = config.systemImagePackage.replacingOccurrences(of: ";", with: "/")
            let templateModemDir = DroidBoxPaths.sdkDir
                .appendingPathComponent(relImgPath)
                .appendingPathComponent("data/misc/modem_simulator")
            if fm.fileExists(atPath: templateModemDir.path) {
                try? fm.copyItem(at: templateModemDir, to: modemDir)
            }
        }

        let numericXML = modemDir.appendingPathComponent("etc/modem_simulator/files/numeric_operator.xml")
        let sim0XML = modemDir.appendingPathComponent("iccprofile_for_sim0.xml")

        let num = config.carrierPreset.numericCode // 如 46001
        let longName = config.carrierPreset.operatorName // 如 中国联通
        let shortName = config.carrierPreset.operatorName
        let mncLenHex = (num.count >= 6) ? "03" : "02" // 中国 5 位 PLMN (460+01) 对应 MNC 长度 02，美国 6 位 (310+260) 对应 03
        let imsi = num + String(repeating: "0", count: max(0, 15 - num.count))

        if fm.fileExists(atPath: numericXML.path) {
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: numericXML.path)
            let xmlContent = """
            <?xml version="1.0" encoding="utf-8"?>
            <resources xmlns:xliff="urn:oasis:names:tc:xliff:document:1.2">
                <add-resource name="numeric_to_operator" type="array"/>
                <string-array name="numeric_to_operator">
                    <item numeric="\(num)">\(longName)=\(shortName)</item>
                </string-array>
            </resources>
            """
            try? xmlContent.write(to: numericXML, atomically: true, encoding: .utf8)
        }

        if fm.fileExists(atPath: sim0XML.path),
           var simText = try? String(contentsOf: sim0XML, encoding: .utf8) {
            try? fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: sim0XML.path)
            // 替换 <CIMI>...</CIMI> 为对应运营商 IMSI
            if let cimiRange = simText.range(of: #"<CIMI>[0-9]+</CIMI>"#, options: .regularExpression) {
                simText.replaceSubrange(cimiRange, with: "<CIMI>\(imsi)</CIMI>")
            }
            // 替换 EF_AD 的 MNC 长度字节（144,0,00000003 -> 144,0,00000002）
            if let adRange = simText.range(of: #"(<EF name="EF_AD"[\s\S]*?144,0,000000)(02|03)"#, options: .regularExpression) {
                let matched = String(simText[adRange])
                let fixed = String(matched.dropLast(2)) + mncLenHex
                simText.replaceSubrange(adRange, with: fixed)
            }
            try? simText.write(to: sim0XML, atomically: true, encoding: .utf8)
        }
    }

    /// 秒级克隆多开实例（完整复制磁盘镜像与数据，自动重写 AVD 指针）
    func cloneInstance(
        source: VMInstanceConfig,
        newDisplayName: String,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> VMInstanceConfig {
        let fm = FileManager.default
        let newId = "droidbox_\(UUID().uuidString.prefix(8).lowercased())"
        let srcAvdDir = DroidBoxPaths.avdDir.appendingPathComponent("\(source.id).avd")
        let dstAvdDir = DroidBoxPaths.avdDir.appendingPathComponent("\(newId).avd")
        let srcIni = DroidBoxPaths.avdDir.appendingPathComponent("\(source.id).ini")
        let dstIni = DroidBoxPaths.avdDir.appendingPathComponent("\(newId).ini")

        onLog("▶ 正在克隆实例「\(source.displayName)」->「\(newDisplayName)」...")
        try await Task.detached(priority: .userInitiated) {
            try fm.copyItem(at: srcAvdDir, to: dstAvdDir)
            // 清理可能遗留的锁文件
            for lockName in ["hardware-qemu.ini.lock", "multiinstance.lock", "read-snapshot.txt"] {
                try? fm.removeItem(at: dstAvdDir.appendingPathComponent(lockName))
            }
            // 生成新的 .ini 指针文件
            var iniContent = (try? String(contentsOf: srcIni, encoding: .utf8)) ?? "avd.ini.encoding=UTF-8\ntarget=android-34\n"
            iniContent = iniContent
                .replacingOccurrences(of: "\(source.id).avd", with: "\(newId).avd")
            if !iniContent.contains("path=") {
                iniContent += "\npath=\(dstAvdDir.path)\npath.rel=avd/\(newId).avd\n"
            }
            try iniContent.write(to: dstIni, atomically: true, encoding: .utf8)
        }.value

        var cloned = source
        cloned.id = newId
        cloned.displayName = newDisplayName
        cloned.createdAt = Date()
        try saveConfig(cloned)
        onLog("✅ 多开克隆完成：\(newDisplayName) (\(newId))")
        return cloned
    }

    func deleteInstance(id: String, onLog: @escaping @Sendable (String) -> Void) throws {
        let fm = FileManager.default
        let avdDir = DroidBoxPaths.avdDir.appendingPathComponent("\(id).avd")
        let iniFile = DroidBoxPaths.avdDir.appendingPathComponent("\(id).ini")
        let profileFile = DroidBoxPaths.profilesDir.appendingPathComponent("\(id).json")

        for url in [avdDir, iniFile, profileFile] {
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
        }
        onLog("🗑 已删除虚拟机实例：\(id)")
    }

    // MARK: - 启停与多开端口管理

    func allocateFreePort(existingOnlinePorts: Set<Int>) -> Int {
        lock.lock()
        defer { lock.unlock() }
        let used = existingOnlinePorts.union(Set(assignedPorts.values))
        var candidate = 5554
        while candidate <= 5620 {
            if !used.contains(candidate) {
                return candidate
            }
            candidate += 2
        }
        return 5554
    }

    func hasSavedSnapshot(instanceId: String, snapshotName: String) -> Bool {
        let snapDir = DroidBoxPaths.avdDir
            .appendingPathComponent("\(instanceId).avd")
            .appendingPathComponent("snapshots")
            .appendingPathComponent(snapshotName)
        return FileManager.default.fileExists(atPath: snapDir.path)
    }

    /// 启动虚拟机实例（支持正常模式 & 阅后即焚隐私沙箱模式 & 自定义第三方 system.img）
    func launchInstance(
        _ config: VMInstanceConfig,
        port: Int,
        sandboxMode: Bool,
        coldBoot: Bool,
        onLog: @escaping @Sendable (String) -> Void,
        onTerminate: @escaping @Sendable (Int32) -> Void
    ) throws {
        try applyHardwareTuningToAVD(config)

        let useCleanDisplay = DroidBoxPaths.hasCleanDisplayEngine
        var args: [String] = [
            "-avd", config.id,
            "-port", "\(port)",
            "-gpu", "host",
            "-cores", "\(config.cpuCores)",
            "-memory", "\(config.ramMB)",
            "-no-boot-anim",
            "-netdelay", "none",
            "-netspeed", "full",
            "-feature", "-GnssGrpcV1"
        ]
        // 当内置 scrcpy 纯净显示引擎就绪时，彻底隐藏原生 Qt 窗口与冗杂侧边工具栏，仅由纯净无侧栏窗口呈现手机屏幕
        if useCleanDisplay {
            args.append("-qt-hide-window")
        }

        if config.enableVulkan {
            args += ["-feature", "Vulkan"]
        }

        let isPlayStore = config.systemImagePackage.contains("playstore")
        if config.enableWritableSystem && !isPlayStore {
            args.append("-writable-system")
        }
        if config.enableMagiskRoot && !isPlayStore {
            // 单实例独立控制是否挂载 Magisk Root 内核镜像（关闭即为纯净无 Root 日常实例）
            let parts = config.systemImagePackage.split(separator: ";").map(String.init)
            if parts.count >= 2 {
                let apiVer = parts[1].replacingOccurrences(of: "android-", with: "")
                let magiskRamdisk = DroidBoxPaths.appSupportRoot
                    .appendingPathComponent("root_kits")
                    .appendingPathComponent("ramdisk_magisk_\(apiVer).img")
                if FileManager.default.fileExists(atPath: magiskRamdisk.path) {
                    args += ["-ramdisk", magiskRamdisk.path]
                    onLog("🔓 已挂载 Magisk Root 内核镜像：\(magiskRamdisk.lastPathComponent)")
                }
            }
        }

        if !config.httpProxy.trimmingCharacters(in: .whitespaces).isEmpty {
            args += ["-http-proxy", config.httpProxy.trimmingCharacters(in: .whitespaces)]
        }

        if config.isolateNetwork {
            args += ["-dns-server", "127.0.0.1"]
        }

        // 支持加载自定义第三方开源系统镜像（如 LineageOS / GSI system.img）
        if !config.customSystemImagePath.trimmingCharacters(in: .whitespaces).isEmpty {
            let customPath = config.customSystemImagePath.trimmingCharacters(in: .whitespaces)
            if FileManager.default.fileExists(atPath: customPath) {
                args += ["-system", customPath]
                onLog("🧩 已挂载自定义系统镜像：\(customPath)")
            }
        }

        if sandboxMode {
            // 隐私阅后即焚沙箱模式：从纯净基线快照启动（若有），且退出时绝不保存任何写入
            if hasSavedSnapshot(instanceId: config.id, snapshotName: config.cleanSnapshotName) {
                args += ["-snapshot", config.cleanSnapshotName, "-no-snapshot-save"]
                onLog("🛡 隐私沙箱启动：加载纯净基线快照「\(config.cleanSnapshotName)」，关闭后自动销毁所有痕迹")
            } else {
                args += ["-no-snapshot-save", "-read-only"]
                onLog("🛡 隐私沙箱启动：只读阅后即焚模式（建议首次初始化后保存「\(config.cleanSnapshotName)」快照以实现秒开）")
            }
        } else if coldBoot {
            args.append("-no-snapshot-load")
        }

        let process = Process()
        process.executableURL = DroidBoxPaths.emulatorBinaryPath
        process.arguments = args
        process.environment = DroidBoxPaths.baseEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        process.standardOutput = outPipe
        process.standardError = errPipe

        outPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty, let str = String(data: data, encoding: .utf8) {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { onLog("[\(config.displayName)] \(trimmed)") }
            }
        }
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty, let str = String(data: data, encoding: .utf8) {
                let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { onLog("[\(config.displayName)] \(trimmed)") }
            }
        }

        process.terminationHandler = { [weak self] proc in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            self?.lock.lock()
            self?.runningProcesses.removeValue(forKey: config.id)
            self?.assignedPorts.removeValue(forKey: config.id)
            self?.lock.unlock()
            onTerminate(proc.terminationStatus)
        }

        try process.run()
        lock.lock()
        runningProcesses[config.id] = process
        assignedPorts[config.id] = port
        lock.unlock()

        onLog("🚀 启动「\(config.displayName)」(端口 emulator-\(port), \(config.cpuCores)核/\(config.ramMB)MB, \(config.customWidth)x\(config.customHeight))")
    }

    /// 打开纯净无侧边工具栏的手机显示窗口（基于内置 scrcpy + SDL3 硬件解码，支持虚拟机与直连真机，自动复用重启前已存在的窗口不重复弹窗）
    func launchCleanDisplay(
        for config: VMInstanceConfig,
        serial: String,
        onLog: @escaping @Sendable (String) -> Void,
        onClose: (@Sendable () -> Void)? = nil
    ) {
        launchCleanDisplayInternal(
            key: config.id,
            serial: serial,
            windowTitle: "\(config.displayName) - DroidBox",
            displayName: config.displayName,
            onLog: onLog,
            onClose: onClose
        )
    }

    /// 打开物理真机的纯净投屏窗口（同样封装在签名 DroidBoxDisplay.app 内）
    func launchCleanDisplayForPhysicalDevice(
        serial: String,
        displayName: String,
        onLog: @escaping @Sendable (String) -> Void
    ) {
        launchCleanDisplayInternal(
            key: "phys_\(serial)",
            serial: serial,
            windowTitle: "\(displayName) (真机) - DroidBox",
            displayName: displayName,
            onLog: onLog,
            onClose: nil
        )
    }

    private func launchCleanDisplayInternal(
        key: String,
        serial: String,
        windowTitle: String,
        displayName: String,
        onLog: @escaping @Sendable (String) -> Void,
        onClose: (@Sendable () -> Void)?
    ) {
        guard DroidBoxPaths.hasCleanDisplayEngine else { return }

        // 1. 先检查当前进程表记录
        let existingPID: pid_t? = lock.withLock {
            if let existing = displayProcesses[key], existing.isRunning {
                return existing.processIdentifier
            }
            return nil
        }
        if let pid = existingPID {
            activateProcessWindow(pid: pid)
            onLog("🪟 已将手机窗口置顶显示：\(displayName)")
            return
        }

        // 2. 重启 DroidBox 重新接管正在运行的虚拟机后，内存表为空：扫描屏幕/窗口列表复用已打开的投屏窗，避免弹第二个重复窗口！
        if let adoptedPID = findExistingDisplayWindowPID(matchingTitle: windowTitle) {
            activateProcessWindow(pid: adoptedPID)
            onLog("🪟 已复用并置顶已打开的手机窗口：\(displayName)")
            return
        }

        // 优先使用正规签名的 DroidBoxDisplay.app 封装体启动（带 CFBundleIdentifier=com.droidbox.display），
        // 避免裸命令行 scrcpy 窗口在 macOS 上被录屏/自动化工具拦截
        let displayExecURL = DroidBoxPaths.ensureScrcpyDisplayAppBundle() ?? DroidBoxPaths.scrcpyBinaryPath
        let displayServerPath = FileManager.default.fileExists(atPath: DroidBoxPaths.scrcpyDisplayAppServerURL.path)
            ? DroidBoxPaths.scrcpyDisplayAppServerURL.path
            : DroidBoxPaths.scrcpyServerPath.path

        let proc = Process()
        proc.executableURL = displayExecURL
        proc.arguments = [
            "-s", serial,
            "--window-title", windowTitle,
            "--window-height", "1640",
            "--max-fps", "60",
            "--stay-awake",
            "--disable-screensaver",
            "--no-audio"
        ]
        var env = DroidBoxPaths.baseEnvironment()
        env["ADB"] = DroidBoxPaths.adbPath.path
        env["SCRCPY_SERVER_PATH"] = displayServerPath
        // 允许点击未聚焦的手机窗口第一下直接穿透触发触摸，兼容用户切换窗口与外部自动化工具
        env["SDL_MOUSE_FOCUS_CLICKTHROUGH"] = "1"
        env["SDL_MAC_MOUSE_FOCUS_CLICKTHROUGH"] = "1"
        proc.environment = env

        let errPipe = Pipe()
        proc.standardError = errPipe
        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty, let s = String(data: data, encoding: .utf8) {
                let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty && t.lowercased().contains("error") {
                    onLog("[Display] \(t)")
                }
            }
        }

        proc.terminationHandler = { [weak self] _ in
            errPipe.fileHandleForReading.readabilityHandler = nil
            self?.lock.withLock {
                _ = self?.displayProcesses.removeValue(forKey: key)
            }
            onClose?()
        }

        do {
            try proc.run()
            lock.withLock { displayProcesses[key] = proc }
            let pid = proc.processIdentifier
            // SDL 窗口初始化约需 0.6~1.5s，延迟置顶两次确保手机画面一定浮现到浏览器/控制台最前方
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
                self?.activateProcessWindow(pid: pid)
            }
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                self?.activateProcessWindow(pid: pid)
            }
            onLog("🖥 已打开并置顶纯净无侧栏手机窗口：\(displayName)")
        } catch {
            onLog("⚠️ 打开纯净显示窗口失败：\(error.localizedDescription)")
        }
    }

    /// 扫描当前系统中已存在的 DroidBox Phone / scrcpy 窗口 PID（防止 DroidBox 重启接管后重复启动第二个窗口）
    private func findExistingDisplayWindowPID(matchingTitle title: String) -> pid_t? {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else {
            return nil
        }
        var fallbackPID: pid_t?
        var displayCount = 0
        for info in list {
            guard let owner = info[kCGWindowOwnerName as String] as? String,
                  let pid = info[kCGWindowOwnerPID as String] as? pid_t,
                  let layer = info[kCGWindowLayer as String] as? Int,
                  layer == 0 else { continue }
            let ownerLow = owner.lowercased()
            let isDisplayApp = ownerLow.contains("droidbox phone") || ownerLow.contains("droidboxdisplay") || ownerLow.contains("scrcpy")
            guard isDisplayApp else { continue }

            let winTitle = (info[kCGWindowName as String] as? String) ?? ""
            if winTitle == title || (!title.isEmpty && winTitle.contains(title)) {
                return pid
            }
            if let boundsDict = info[kCGWindowBounds as String] as? [String: Any],
               let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
               rect.width >= 200 && rect.height >= 200 {
                displayCount += 1
                fallbackPID = pid
            }
        }
        // 当仅存在一台投屏窗且未读到标题（部分 macOS 未授屏录权限时 kCGWindowName 为空）时直接复用
        return (displayCount == 1) ? fallbackPID : nil
    }

    /// 将正在运行的原生模拟器窗口或 scrcpy 窗口置顶显示
    func bringDisplayToFront(id: String) -> Bool {
        let pid: pid_t? = lock.withLock {
            if let disp = displayProcesses[id], disp.isRunning {
                return disp.processIdentifier
            }
            if let emu = runningProcesses[id], emu.isRunning {
                return emu.processIdentifier
            }
            return nil
        }
        if let pid {
            activateProcessWindow(pid: pid)
            return true
        }
        return false
    }

    private func activateProcessWindow(pid: pid_t) {
        DispatchQueue.main.async {
            if let app = NSRunningApplication(processIdentifier: pid) {
                NSApp.yieldActivation(to: app)
                app.activate()
            }
        }
    }

    func stopDisplay(id: String) {
        let disp = lock.withLock { displayProcesses.removeValue(forKey: id) }
        if let disp, disp.isRunning {
            disp.terminate()
        }
    }

    func stopInstance(id: String, serial: String?) async {
        stopDisplay(id: id)
        if let serial {
            _ = await ShellRunner.run(
                executable: DroidBoxPaths.adbPath.path,
                arguments: ["-s", serial, "emu", "kill"]
            )
        }
        try? await Task.sleep(nanoseconds: 1_200_000_000)

        let proc = lock.withLock { runningProcesses[id] }

        if let proc, proc.isRunning {
            proc.terminate()
        }
    }

    func stopAllInstances() {
        lock.lock()
        let procs = Array(runningProcesses.values)
        let disps = Array(displayProcesses.values)
        displayProcesses.removeAll()
        lock.unlock()
        for d in disps where d.isRunning {
            d.terminate()
        }
        for proc in procs where proc.isRunning {
            proc.terminate()
        }
    }
}
