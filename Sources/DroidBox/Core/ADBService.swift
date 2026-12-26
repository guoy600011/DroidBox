import Foundation
import CoreLocation

/// 设备接入类型（真机 USB / 真机无线调试 / 本机 ARM64 虚拟机）
enum AndroidDeviceKind: String, Codable, Sendable {
    case physicalUSB = "physical_usb"
    case physicalWiFi = "physical_wifi"
    case emulator = "emulator"

    var label: String {
        switch self {
        case .physicalUSB: return "USB 物理真机"
        case .physicalWiFi: return "无线调试真机"
        case .emulator: return "本机 ARM64 虚拟机"
        }
    }
}

/// 统一设备模型（涵盖已插线的真实安卓手机、无线调试真机与本机虚拟机）
struct ConnectedAndroidDevice: Identifiable, Equatable, Sendable {
    var id: String { serial }
    let serial: String
    let kind: AndroidDeviceKind
    let state: String               // "device" | "unauthorized" | "offline"
    let manufacturer: String
    let model: String
    let androidVersion: String
    let batteryLevel: Int?
    let screenSize: String

    var isPhysical: Bool { kind != .emulator }
    var isReady: Bool { state == "device" }

    var displayName: String {
        if !manufacturer.isEmpty && !model.isEmpty {
            return model.lowercased().hasPrefix(manufacturer.lowercased()) ? model : "\(manufacturer) \(model)"
        }
        if !model.isEmpty { return model }
        return serial
    }
}

/// 防风控环境体检单项结果
struct RiskAuditItem: Identifiable, Codable, Equatable, Sendable {
    var id: String { key }
    let key: String
    let title: String
    let status: String          // "pass" | "warn" | "fail"
    let value: String
    let advice: String
}

/// 防风控环境体检完整报告
struct DeviceRiskAuditReport: Codable, Equatable, Sendable {
    let serial: String
    let isPhysical: Bool
    let score: Int              // 0..100
    let grade: String           // "A · 真机低风险" | "B · 中等风险" | "D · 模拟器高危"
    let summary: String
    let touchEngineTier: String
    let items: [RiskAuditItem]
}

/// 负责与运行中的安卓虚拟机及直连物理真机通过 ADB 交互：国内本地化优化、一键 Root、APK 安装、文件互通、快照、定位与防风控体检
final class ADBService {
    private var adb: String { DroidBoxPaths.adbPath.path }
    private var deviceMetaCache: [String: (manufacturer: String, model: String, androidVersion: String, screenSize: String, battery: Int?, updatedAt: Date)] = [:]
    private let metaCacheLock = NSLock()

    /// 列出所有已连接的安卓设备（同时发现 USB 物理真机、无线调试真机与本机虚拟机；含未授权状态提示）
    func listConnectedDevices() async -> [ConnectedAndroidDevice] {
        guard FileManager.default.isExecutableFile(atPath: adb) else { return [] }
        let res = await ShellRunner.run(executable: adb, arguments: ["devices", "-l"])
        var devices: [ConnectedAndroidDevice] = []

        for line in res.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty || trimmed.hasPrefix("List of") || trimmed.hasPrefix("*") { continue }
            let parts = trimmed.split(whereSeparator: { $0 == "\t" || $0 == " " }).map(String.init)
            guard parts.count >= 2 else { continue }

            let serial = parts[0]
            let state = parts[1]
            guard ["device", "unauthorized", "offline"].contains(state) else { continue }

            let kind: AndroidDeviceKind
            if serial.hasPrefix("emulator-") {
                kind = .emulator
            } else if serial.contains(":") || serial.contains("_adb-tls-connect") {
                kind = .physicalWiFi
            } else {
                kind = .physicalUSB
            }

            var rawModel = ""
            for token in parts.dropFirst(2) {
                if token.hasPrefix("model:") {
                    rawModel = String(token.dropFirst(6)).replacingOccurrences(of: "_", with: " ")
                }
            }

            var manufacturer = ""
            var model = rawModel
            var androidVersion = ""
            var screenSize = ""
            var battery: Int? = nil

            if state == "device" && kind != .emulator {
                let cached = metaCacheLock.withLock { deviceMetaCache[serial] }
                if let cached, Date().timeIntervalSince(cached.updatedAt) < 20 {
                    manufacturer = cached.manufacturer
                    model = cached.model
                    androidVersion = cached.androidVersion
                    screenSize = cached.screenSize
                    battery = cached.battery
                } else {
                    let probe = await ShellRunner.run(
                        executable: adb,
                        arguments: [
                            "-s", serial, "shell",
                            "printf '%s|%s|%s|%s|%s\\n' \"$(getprop ro.product.manufacturer)\" \"$(getprop ro.product.model)\" \"$(getprop ro.build.version.release)\" \"$(wm size 2>/dev/null | grep -oE '[0-9]+x[0-9]+' | tail -n 1)\" \"$(dumpsys battery 2>/dev/null | awk '/level:/{print $2; exit}')\""
                        ]
                    )
                    let cols = probe.stdout.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
                    if cols.count >= 3 {
                        manufacturer = cols[0].trimmingCharacters(in: .whitespacesAndNewlines)
                        let probedModel = cols[1].trimmingCharacters(in: .whitespacesAndNewlines)
                        if !probedModel.isEmpty { model = probedModel }
                        androidVersion = cols[2].trimmingCharacters(in: .whitespacesAndNewlines)
                        if cols.count >= 4 { screenSize = cols[3].trimmingCharacters(in: .whitespacesAndNewlines) }
                        if cols.count >= 5 { battery = Int(cols[4].trimmingCharacters(in: .whitespacesAndNewlines)) }
                        metaCacheLock.withLock {
                            deviceMetaCache[serial] = (manufacturer, model, androidVersion, screenSize, battery, Date())
                        }
                    }
                }
            }

            devices.append(ConnectedAndroidDevice(
                serial: serial,
                kind: kind,
                state: state,
                manufacturer: manufacturer,
                model: model,
                androidVersion: androidVersion,
                batteryLevel: battery,
                screenSize: screenSize
            ))
        }

        // 优先排 USB 真机 -> 无线真机 -> 虚拟机
        return devices.sorted { lhs, rhs in
            let rank: (AndroidDeviceKind) -> Int = {
                switch $0 {
                case .physicalUSB: return 0
                case .physicalWiFi: return 1
                case .emulator: return 2
                }
            }
            if rank(lhs.kind) != rank(rhs.kind) { return rank(lhs.kind) < rank(rhs.kind) }
            return lhs.serial < rhs.serial
        }
    }

    /// 连接无线调试真机（如 192.168.1.50:5555 或无线调试端口）
    func connectWirelessDevice(address: String, onLog: @escaping @Sendable (String) -> Void) async -> (Bool, String) {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return (false, "请输入真机 IP:端口") }
        let res = await ShellRunner.run(executable: adb, arguments: ["connect", trimmed])
        let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        let ok = res.isSuccess && (out.lowercased().contains("connected to") || out.lowercased().contains("already connected"))
        onLog(ok ? "📶 无线真机已连接：\(out)" : "❌ 无线连接失败：\(out)")
        return (ok, out)
    }

    func disconnectWirelessDevice(address: String, onLog: @escaping @Sendable (String) -> Void) async {
        let res = await ShellRunner.run(executable: adb, arguments: ["disconnect", address])
        onLog("🔌 已断开无线真机：\(res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines))")
    }

    /// 一键防风控环境深度体检（实测硬件载体、系统签名、GPU 渲染器、传感器、Root 痕迹与内核级 uinput 触控通道）
    func auditDeviceAntiBotHealth(serial: String, isPhysical: Bool, touchEngine: HumanizedTouchEngine) async -> DeviceRiskAuditReport {
        let probeScript = """
        echo "QEMU=$(getprop ro.kernel.qemu)"
        echo "HW=$(getprop ro.hardware)"
        echo "BOARD=$(getprop ro.product.board)"
        echo "TAGS=$(getprop ro.build.tags)"
        echo "DEBUG=$(getprop ro.debuggable)"
        echo "VERIFIED=$(getprop ro.boot.verifiedbootstate)"
        echo "MODEL=$(getprop ro.product.manufacturer) $(getprop ro.product.model)"
        echo "GLES=$(dumpsys SurfaceFlinger 2>/dev/null | grep -m1 'GLES:' | tr -d '\\r')"
        echo "GOLDFISH_SENSOR=$(dumpsys sensorservice 2>/dev/null | grep -ic 'goldfish' || true)"
        echo "ROOT_TRACE=$( (pgrep -f 'magiskd|ksud' >/dev/null 2>&1 || [ -e /sbin/su ] || [ -e /system/bin/su ] || [ -d /debug_ramdisk ]) && echo YES || echo NO )"
        echo "ADB_ENABLED=$(settings get global adb_enabled 2>/dev/null)"
        echo "ACCESSIBILITY=$(settings get secure enabled_accessibility_services 2>/dev/null)"
        """
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", probeScript])
        var kv: [String: String] = [:]
        for line in res.stdout.components(separatedBy: .newlines) {
            if let eq = line.firstIndex(of: "=") {
                let k = String(line[..<eq]).trimmingCharacters(in: .whitespaces)
                let v = String(line[line.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                kv[k] = v
            }
        }

        let touchProbe = await touchEngine.probeTouchChannel(serial: serial)
        var score = 100
        var items: [RiskAuditItem] = []

        // 1. 硬件载体（真机 vs QEMU 模拟器）
        let isQemu = (kv["QEMU"] == "1") || (kv["HW"]?.lowercased().contains("ranchu") == true) || (kv["HW"]?.lowercased().contains("goldfish") == true) || !isPhysical
        if !isQemu {
            items.append(RiskAuditItem(
                key: "hardware",
                title: "设备载体与芯片",
                status: "pass",
                value: "\(kv["MODEL"] ?? serial) (hardware=\(kv["HW"] ?? "real"))",
                advice: "物理真机，具备真实 SoC 与硬件 TEE 证明链"
            ))
        } else {
            score -= 45
            items.append(RiskAuditItem(
                key: "hardware",
                title: "设备载体与芯片",
                status: "fail",
                value: "模拟器 (qemu=\(kv["QEMU"] ?? "1"), hw=\(kv["HW"] ?? "ranchu"))",
                advice: "出行/电商/社交等强风控 App 极易识别模拟器，建议插一台二手物理真机"
            ))
        }

        // 2. GPU 渲染器
        let gles = kv["GLES"] ?? ""
        let isEmuGPU = gles.lowercased().contains("emulator") || gles.lowercased().contains("angle") || gles.lowercased().contains("goldfish") || gles.lowercased().contains("swiftshader")
        if !gles.isEmpty && !isEmuGPU {
            items.append(RiskAuditItem(
                key: "gpu",
                title: "GPU 图形渲染器",
                status: "pass",
                value: String(gles.prefix(70)),
                advice: "真实手机移动 GPU（Adreno/Mali/Immortalis）"
            ))
        } else {
            score -= 20
            items.append(RiskAuditItem(
                key: "gpu",
                title: "GPU 图形渲染器",
                status: isEmuGPU ? "fail" : "warn",
                value: gles.isEmpty ? "未能读取" : String(gles.prefix(78)),
                advice: "OpenGL 渲染器暴露虚拟化转译层特征"
            ))
        }

        // 3. 系统签名与构建类型
        let tags = kv["TAGS"] ?? ""
        let debuggable = kv["DEBUG"] ?? ""
        if tags == "release-keys" && debuggable != "1" {
            items.append(RiskAuditItem(
                key: "build_sig",
                title: "系统签名与官方完整性",
                status: "pass",
                value: "release-keys · debuggable=0",
                advice: "官方量产正式版系统"
            ))
        } else {
            score -= 15
            items.append(RiskAuditItem(
                key: "build_sig",
                title: "系统签名与官方完整性",
                status: "fail",
                value: "tags=\(tags.isEmpty ? "unknown" : tags), debuggable=\(debuggable)",
                advice: "非量产签名（test-keys / userdebug），易被风控加权"
            ))
        }

        // 4. 传感器真实性
        let goldfishSensors = Int(kv["GOLDFISH_SENSOR"] ?? "0") ?? 0
        if goldfishSensors == 0 && !isQemu {
            items.append(RiskAuditItem(
                key: "sensors",
                title: "陀螺仪与加速度传感器",
                status: "pass",
                value: "物理厂商传感器（无 Goldfish 虚拟特征）",
                advice: "正常具备真实手持微抖与环境传感器"
            ))
        } else {
            score -= 10
            items.append(RiskAuditItem(
                key: "sensors",
                title: "陀螺仪与加速度传感器",
                status: "fail",
                value: "检测到 \(goldfishSensors) 个 Goldfish 虚拟传感器",
                advice: "虚拟传感器名字与静止数据易被设备指纹识别"
            ))
        }

        // 5. Root / Hook / 无障碍痕迹
        let hasRoot = (kv["ROOT_TRACE"] == "YES")
        let acc = kv["ACCESSIBILITY"] ?? ""
        let hasAcc = !acc.isEmpty && acc != "null"
        if !hasRoot && !hasAcc {
            items.append(RiskAuditItem(
                key: "root_acc",
                title: "Root 与无障碍服务痕迹",
                status: "pass",
                value: "无 Magisk/su 守护进程，无异常无障碍服务",
                advice: "干净环境，不触发反外挂与无障碍拦截"
            ))
        } else {
            score -= hasRoot ? 15 : 8
            items.append(RiskAuditItem(
                key: "root_acc",
                title: "Root 与无障碍服务痕迹",
                status: "warn",
                value: "\(hasRoot ? "检测到 Root/Magisk 痕迹" : "无 Root") · \(hasAcc ? "已启无障碍" : "无障碍关闭")",
                advice: "日常操作强风控 App 建议保持未 Root、关闭第三方无障碍服务"
            ))
        }

        // 6. AI 拟人触控通道
        if touchProbe.hasKernelUInput {
            items.append(RiskAuditItem(
                key: "touch_channel",
                title: "AI 拟人触控注入通道",
                status: "pass",
                value: touchProbe.label,
                advice: "已启用免 Root 内核级触控，附带随机落点、动态压感与贝塞尔曲线"
            ))
        } else {
            score -= 8
            items.append(RiskAuditItem(
                key: "touch_channel",
                title: "AI 拟人触控注入通道",
                status: "warn",
                value: touchProbe.label,
                advice: "该系统未开放 /dev/uinput，自动降级为 TouchBridge 拟人通道"
            ))
        }

        score = max(0, min(100, score))
        let grade: String
        let summary: String
        if !isQemu && score >= 80 {
            grade = "A · 物理真机低风险（推荐 AI 助手操作主流强风控 App）"
            summary = "硬件环境完全真实 + 内核级拟人触控已就绪。建议让 Muse 以视觉截图为主、少调 ui-tree、保持自然操作间隔。"
        } else if score >= 55 {
            grade = "B · 中等风险"
            summary = "部分系统属性或 Root 痕迹存在暴露风险，轻度浏览可用，高频或交易场景需注意。"
        } else {
            grade = "D · 模拟器高风险（仅建议测试/沙箱）"
            summary = "底层 QEMU/ranchu/GPU 渲染器易被大厂风控识别。强烈建议插入一台二手未 Root 安卓真机作为 Muse 专属手机。"
        }

        return DeviceRiskAuditReport(
            serial: serial,
            isPhysical: !isQemu,
            score: score,
            grade: grade,
            summary: summary,
            touchEngineTier: touchProbe.tier,
            items: items
        )
    }

    /// 列出所有当前在线的 emulator 序列号（如 emulator-5554）
    func listOnlineEmulators() async -> Set<String> {
        guard FileManager.default.isExecutableFile(atPath: adb) else { return [] }
        let res = await ShellRunner.run(executable: adb, arguments: ["devices"])
        var devices: Set<String> = []
        for line in res.stdout.components(separatedBy: .newlines) {
            let parts = line.split(whereSeparator: { $0 == "\t" || $0 == " " })
            if parts.count >= 2 && parts[0].hasPrefix("emulator-") && parts[1] == "device" {
                devices.insert(String(parts[0]))
            }
        }
        return devices
    }

    /// 查询在线 emulator 对应的 AVD 名称（用于 DroidBox 重启后无缝重新接管正在运行的虚拟机）
    func getAVDName(serial: String) async -> String? {
        guard FileManager.default.isExecutableFile(atPath: adb) else { return nil }
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "emu", "avd", "name"])
        guard res.isSuccess else { return nil }
        for line in res.stdout.components(separatedBy: .newlines) {
            let t = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !t.isEmpty && t != "OK" && !t.hasPrefix("KO:") {
                return t
            }
        }
        return nil
    }

    /// 等待虚拟机系统完全启动完成（sys.boot_completed == 1）
    func waitForBoot(serial: String, timeoutSeconds: Int = 90) async -> Bool {
        let deadline = Date().addingTimeInterval(TimeInterval(timeoutSeconds))
        while Date() < deadline {
            let res = await ShellRunner.run(
                executable: adb,
                arguments: ["-s", serial, "shell", "getprop", "sys.boot_completed"]
            )
            if res.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "1" {
                return true
            }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
        }
        return false
    }

    /// 国内本地化一键优化：
    /// 1. 替换国内联网检测地址（小米/腾讯 Captive Portal），彻底消除国内网络 Wi-Fi 感叹号
    /// 2. 替换为阿里云 NTP 时间服务器并设置 Asia/Shanghai 时区
    /// 3. 设置系统语言为简体中文（zh-CN）
    func applyChinaLocalization(
        serial: String,
        carrier: CarrierPreset = .chinaUnicom,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        onLog("🇨🇳 正在应用国内本地化优化（简体中文、北京时间、消除 Wi-Fi 感叹号）...")
        let commands: [[String]] = [
            ["shell", "settings", "put", "global", "captive_portal_mode", "1"],
            ["shell", "settings", "put", "global", "captive_portal_use_https", "1"],
            ["shell", "settings", "put", "global", "captive_portal_https_url", "https://connect.rom.miui.com/generate_204"],
            ["shell", "settings", "put", "global", "captive_portal_http_url", "http://connect.rom.miui.com/generate_204"],
            ["shell", "settings", "put", "global", "captive_portal_fallback_url", "http://connect.rom.miui.com/generate_204"],
            ["shell", "settings", "put", "global", "ntp_server", "ntp.aliyun.com"],
            ["shell", "setprop", "persist.sys.timezone", "Asia/Shanghai"],
            ["shell", "service", "call", "alarm", "3", "s16", "Asia/Shanghai"],
            ["shell", "settings", "put", "system", "system_locales", "zh-CN"],
            ["shell", "setprop", "persist.sys.locale", "zh-CN"]
        ]

        var allOk = true
        for cmd in commands {
            let r = await ShellRunner.run(executable: adb, arguments: ["-s", serial] + cmd)
            if !r.isSuccess { allOk = false }
        }
        // 同步应用虚拟 SIM 卡运营商（默认中国联通 46001）
        _ = await applyCarrierPreset(serial: serial, carrier: carrier, onLog: onLog)
        // 默认设为自然的 78% 非插电状态，告别永远 100% 满电插线特征
        await setBatterySimulation(serial: serial, level: 78, charging: false, onLog: { _ in })
        // 开机默认设置国内城市硬件 GNSS 定位（无 mock 标记）
        _ = await setGeoLocation(serial: serial, latitude: 31.2304, longitude: 121.4737, onLog: { _ in })
        onLog("✅ 国内网络、中文环境、运营商（\(carrier.operatorName)）、自然电量(78%)与纯硬件国内定位配置完成")
        return allOk
    }

    /// 设置虚拟 SIM 卡运营商（实时生效 + 写入 Magisk 模块 system.prop 重启持久化）
    func applyCarrierPreset(
        serial: String,
        carrier: CarrierPreset,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        let name = carrier.operatorName
        let num = carrier.numericCode
        let iso = carrier.isoCountry

        let script = """
        PROP_BIN="setprop"
        if [ -x /debug_ramdisk/resetprop ]; then
          PROP_BIN="/debug_ramdisk/resetprop"
        fi
        "$PROP_BIN" gsm.sim.operator.alpha "\(name)" 2>/dev/null || true
        "$PROP_BIN" gsm.operator.alpha "\(name)" 2>/dev/null || true
        "$PROP_BIN" gsm.sim.operator.numeric "\(num)" 2>/dev/null || true
        "$PROP_BIN" gsm.operator.numeric "\(num)" 2>/dev/null || true
        "$PROP_BIN" gsm.sim.operator.iso-country "\(iso)" 2>/dev/null || true
        "$PROP_BIN" gsm.operator.iso-country "\(iso)" 2>/dev/null || true

        MOD="/data/adb/modules/droidbox_phone_spoof"
        if [ -d "$MOD" ]; then
          SYS_PROP="$MOD/system.prop"
          touch "$SYS_PROP"
          grep -vE "^gsm\\.(sim\\.)?operator\\." "$SYS_PROP" > "$SYS_PROP.tmp" 2>/dev/null || true
          cat >> "$SYS_PROP.tmp" << EOF
        gsm.sim.operator.alpha=\(name)
        gsm.operator.alpha=\(name)
        gsm.sim.operator.numeric=\(num)
        gsm.operator.numeric=\(num)
        gsm.sim.operator.iso-country=\(iso)
        gsm.operator.iso-country=\(iso)
        EOF
          mv "$SYS_PROP.tmp" "$SYS_PROP"
          sync
        fi
        """
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", script])
        onLog("📶 虚拟运营商已切换为：\(name) (\(num) / \(iso.uppercased()))")
        return res.isSuccess
    }

    /// 软重启 SystemUI / 刷新语言（需要 root 或正常重启）
    func rebootDevice(serial: String) async {
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "reboot"])
    }

    /// 一键开启 ADB Root 权限
    func enableRoot(serial: String, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        onLog("🔓 正在请求 ADB Root 权限...")
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "root"])
        let out = res.combinedOutput.trimmingCharacters(in: .whitespacesAndNewlines)
        onLog(out.isEmpty ? "ADB root 已执行" : out)
        return res.isSuccess && !out.lowercased().contains("cannot run as root in production")
    }

    /// 拖拽 / 选择安装 APK（支持覆盖安装与自动授予运行时权限）
    func installAPK(serial: String, apkURL: URL, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        onLog("📦 正在安装 APK：\(apkURL.lastPathComponent)...")
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "install", "-r", "-g", apkURL.path],
            onOutput: onLog
        )
        if res.isSuccess && res.combinedOutput.contains("Success") {
            onLog("✅ 安装成功：\(apkURL.lastPathComponent)")
            // 若设备已激活 DroidBounce (LSPosed iOS 全局回弹)，自动将全部第三方 App 同步纳入作用域
            _ = await ShellRunner.run(
                executable: adb,
                arguments: ["-s", serial, "shell", "if [ -x /data/adb/lspd/cli ]; then PKGS='com.android.settings/0 com.droidbox.home/0'; for p in $(pm list packages -3 | sed 's/^package://'); do [ \"$p\" != 'com.droidbox.bounce' ] && [ \"$p\" != 'com.topjohnwu.magisk' ] && PKGS=\"$PKGS $p/0\"; done; /data/adb/lspd/cli scope set com.droidbox.bounce $PKGS >/dev/null 2>&1 || true; fi"]
            )
            return true
        } else {
            onLog("❌ 安装失败：\(res.combinedOutput)")
            return false
        }
    }

    /// 推送文件到虚拟机 /sdcard/Download/
    func pushFile(serial: String, fileURL: URL, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        let remotePath = "/sdcard/Download/\(fileURL.lastPathComponent)"
        onLog("📤 推送文件到虚拟机：\(remotePath)...")
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "push", fileURL.path, remotePath],
            onOutput: onLog
        )
        if res.isSuccess {
            onLog("✅ 文件已传送到虚拟机「下载 (Download)」目录")
        }
        return res.isSuccess
    }

    /// 截屏并保存到 Mac 桌面
    func captureScreenshot(serial: String, displayName: String, onLog: @escaping @Sendable (String) -> Void) async -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = "DroidBox_\(displayName)_\(formatter.string(from: Date())).png"
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
        let localURL = desktop.appendingPathComponent(fileName)
        let remoteTmp = "/sdcard/droidbox_tmp_screen.png"

        let cap = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "screencap", "-p", remoteTmp])
        guard cap.isSuccess else {
            onLog("❌ 截屏失败：\(cap.stderr)")
            return nil
        }
        let pull = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "pull", remoteTmp, localURL.path])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "rm", "-f", remoteTmp])
        if pull.isSuccess {
            onLog("📸 截图已保存到桌面：\(fileName)")
            return localURL
        }
        return nil
    }

    /// 虚拟定位（使用纯硬件 GNSS 通道 `emu geo fix`，并自动清理任何残留 test-provider 以彻底去除 `mock` 标记）
    private var activeGeoLocations: [String: (lat: Double, lon: Double)] = [:]
    private let geoLock = NSLock()

    func setGeoLocation(serial: String, latitude: Double, longitude: Double, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        let latStr = String(format: "%.6f", latitude)
        let lonStr = String(format: "%.6f", longitude)
        geoLock.withLock { activeGeoLocations[serial] = (latitude, longitude) }

        // 1. 清除残留 test-provider（彻底消除 mock 标记），授权并短暂唤醒 GNSS 接收器以接收硬件 NMEA 定位
        let prepCmd = """
        cmd location set-location-enabled true 2>/dev/null || true
        for p in gps network fused; do
          cmd location providers remove-test-provider "$p" 2>/dev/null || true
        done
        pm grant com.droidbox.home android.permission.ACCESS_FINE_LOCATION 2>/dev/null || true
        pm grant com.droidbox.home android.permission.ACCESS_COARSE_LOCATION 2>/dev/null || true
        appops set com.droidbox.home FINE_LOCATION allow 2>/dev/null || true
        appops set com.droidbox.home COARSE_LOCATION allow 2>/dev/null || true
        am broadcast -f 0x01000000 -n com.droidbox.home/.GnssWakeReceiver -a com.droidbox.home.WAKE_GNSS >/dev/null 2>&1 || true
        """
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", prepCmd])
        try? await Task.sleep(nanoseconds: 250_000_000)

        // 2. 在 GNSS 会话激活窗口内连续注入 4 次带微小自然波动的硬件坐标脉冲（纯硬件通道，无 mock 标记）
        var ok = false
        for i in 0..<4 {
            let jitter = Double(i) * 0.000003
            let res = await ShellRunner.run(
                executable: adb,
                arguments: ["-s", serial, "emu", "geo", "fix", String(format: "%.6f", longitude + jitter), String(format: "%.6f", latitude + jitter), "12", "8"]
            )
            if res.isSuccess { ok = true }
            if i < 3 { try? await Task.sleep(nanoseconds: 500_000_000) }
        }
        if ok {
            onLog("📍 纯硬件 GNSS 定位已注入（无 mock 标记）：纬度 \(latStr), 经度 \(lonStr)")
        }
        return ok
    }

    /// 供定时心跳调用：保持已设置的纯硬件 GNSS 定位活跃，不被系统重置回默认坐标
    func heartbeatGeoLocations(onlineSerials: Set<String>) async {
        let snapshot = geoLock.withLock { activeGeoLocations }
        for (serial, coord) in snapshot where onlineSerials.contains(serial) {
            let jitter = Double.random(in: -0.000004...0.000004)
            _ = await ShellRunner.run(
                executable: adb,
                arguments: [
                    "-s", serial, "emu", "geo", "fix",
                    String(format: "%.6f", coord.lon + jitter),
                    String(format: "%.6f", coord.lat + jitter),
                    "12", "8"
                ]
            )
        }
    }

    /// 🛡 一键隐私权限防火墙（基于 Android 17 原生 appops，真实生效且不影响 DroidBounce/LSPosed）
    /// 禁止所有第三方 App：偷读剪贴板 (READ_CLIPBOARD ignore)、读取应用使用统计 (GET_USAGE_STATS ignore)、后台静默定位 (FINE/COARSE_LOCATION foreground)
    func applyPrivacyFirewall(serial: String, onLog: @escaping @Sendable (String) -> Void) async -> Int {
        onLog("🛡 正在对所有第三方 App 施加原生 appops 隐私权限收紧...")
        let script = """
        COUNT=0
        for pkg in $(pm list packages -3 | sed 's/^package://'); do
          if [ "$pkg" = "com.droidbox.home" ] || [ "$pkg" = "com.droidbox.bounce" ] || [ "$pkg" = "com.topjohnwu.magisk" ] || [ "$pkg" = "org.lsposed.manager" ]; then
            continue
          fi
          appops set "$pkg" READ_CLIPBOARD ignore 2>/dev/null || true
          appops set "$pkg" GET_USAGE_STATS ignore 2>/dev/null || true
          appops set "$pkg" FINE_LOCATION foreground 2>/dev/null || true
          appops set "$pkg" COARSE_LOCATION foreground 2>/dev/null || true
          COUNT=$((COUNT+1))
        done
        echo "FIREWALL_COUNT=$COUNT"
        """
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", script])
        var count = 0
        if let r = res.stdout.range(of: #"FIREWALL_COUNT=([0-9]+)"#, options: .regularExpression) {
            count = Int(res.stdout[r].replacingOccurrences(of: "FIREWALL_COUNT=", with: "")) ?? 0
        }
        onLog("✅ 隐私防火墙已生效：已对 \(count) 个第三方 App 禁用剪贴板读取、禁用应用使用统计、锁定定位仅前台可用")
        return count
    }

    struct GeocodedAddressResult: Sendable {
        let latitude: Double   // 已自动纠偏为 WGS-84，供 Android GPS 精准定位
        let longitude: Double
        let formattedAddress: String
    }

    /// 使用 macOS 原生 CoreLocation 将任意中文地名/街道/地标解析为精确坐标（中国大陆自动 GCJ-02 -> WGS-84 纠偏）
    func geocodeAddress(_ address: String) async throws -> GeocodedAddressResult {
        let trimmed = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw NSError(domain: "DroidBox", code: 401, userInfo: [NSLocalizedDescriptionKey: "请输入城市、街道或地标名称"])
        }
        let geocoder = CLGeocoder()
        let placemarks = try await geocoder.geocodeAddressString(trimmed)
        guard let pm = placemarks.first, let loc = pm.location else {
            throw NSError(domain: "DroidBox", code: 402, userInfo: [NSLocalizedDescriptionKey: "未找到地址「\(trimmed)」，请尝试补充城市名（如：北京市朝阳区国贸）"])
        }

        let rawLat = loc.coordinate.latitude
        let rawLon = loc.coordinate.longitude
        let isChinaMainland = (pm.isoCountryCode == "CN")
        let (finalLat, finalLon) = isChinaMainland ? gcj02ToWgs84(lat: rawLat, lon: rawLon) : (rawLat, rawLon)

        let parts = [pm.country, pm.administrativeArea, pm.locality, pm.subLocality, pm.name]
            .compactMap { $0 }
            .reduce(into: [String]()) { acc, item in
                if !item.isEmpty && !acc.contains(item) { acc.append(item) }
            }
        let label = parts.isEmpty ? trimmed : parts.joined(separator: " ")
        return GeocodedAddressResult(latitude: finalLat, longitude: finalLon, formattedAddress: label)
    }

    /// GCJ-02（中国大陆高德/苹果坐标）转标准 GPS WGS-84 精确纠偏，防止在地图 App 中偏移 500 米
    private func gcj02ToWgs84(lat: Double, lon: Double) -> (Double, Double) {
        if lon < 72.004 || lon > 137.8347 || lat < 0.8293 || lat > 55.8271 {
            return (lat, lon)
        }
        let a = 6378245.0
        let ee = 0.00669342162296594323
        func transformLat(_ x: Double, _ y: Double) -> Double {
            var ret = -100.0 + 2.0 * x + 3.0 * y + 0.2 * y * y + 0.1 * x * y + 0.2 * sqrt(abs(x))
            ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
            ret += (20.0 * sin(y * .pi) + 40.0 * sin(y / 3.0 * .pi)) * 2.0 / 3.0
            ret += (160.0 * sin(y / 12.0 * .pi) + 320.0 * sin(y * .pi / 30.0)) * 2.0 / 3.0
            return ret
        }
        func transformLon(_ x: Double, _ y: Double) -> Double {
            var ret = 300.0 + x + 2.0 * y + 0.1 * x * x + 0.1 * x * y + 0.1 * sqrt(abs(x))
            ret += (20.0 * sin(6.0 * x * .pi) + 20.0 * sin(2.0 * x * .pi)) * 2.0 / 3.0
            ret += (20.0 * sin(x * .pi) + 40.0 * sin(x / 3.0 * .pi)) * 2.0 / 3.0
            ret += (150.0 * sin(x / 12.0 * .pi) + 300.0 * sin(x / 30.0 * .pi)) * 2.0 / 3.0
            return ret
        }
        var dLat = transformLat(lon - 105.0, lat - 35.0)
        var dLon = transformLon(lon - 105.0, lat - 35.0)
        let radLat = lat / 180.0 * .pi
        var magic = sin(radLat)
        magic = 1 - ee * magic * magic
        let sqrtMagic = sqrt(magic)
        dLat = (dLat * 180.0) / ((a * (1 - ee)) / (magic * sqrtMagic) * .pi)
        dLon = (dLon * 180.0) / (a / sqrtMagic * cos(radLat) * .pi)
        return (lat - dLat, lon - dLon)
    }

    /// 切换虚拟机断网隔离（用于隐私沙箱离线测试可疑软件）
    func setNetworkIsolated(serial: String, isolated: Bool, onLog: @escaping @Sendable (String) -> Void) async {
        let state = isolated ? "disable" : "enable"
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "svc", "wifi", state])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "svc", "data", state])
        onLog(isolated ? "🔒 已断开虚拟机 Wi-Fi 与移动数据（完全离线沙箱）" : "🌐 已恢复虚拟机网络连接")
    }

    /// 一键修改随机 Android ID（隐私反追踪）
    func randomizeAndroidID(serial: String, onLog: @escaping @Sendable (String) -> Void) async -> String? {
        let hexChars = Array("0123456789abcdef")
        let newId = String((0..<16).map { _ in hexChars.randomElement()! })
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "settings", "put", "secure", "android_id", newId]
        )
        if res.isSuccess {
            onLog("🎭 已重置虚拟机 Android ID 为：\(newId)")
            return newId
        }
        return nil
    }

    /// 获取当前真实触控轴最大值与当前屏幕旋转方向（供低延迟手游键鼠映射精准换算坐标）
    struct TouchInputGeometry: Sendable {
        let maxX: Int
        let maxY: Int
        let rotation: Int // 0=竖屏, 1=左横90°, 2=倒置180°, 3=右横270°
    }

    func fetchTouchGeometry(serial: String) async -> TouchInputGeometry {
        let evRes = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "getevent", "-lp"])
        var maxX = 32767
        var maxY = 32767

        for line in evRes.stdout.components(separatedBy: .newlines) {
            if line.contains("ABS_MT_POSITION_X"), let maxVal = extractMaxValue(from: line) {
                maxX = maxVal
            } else if line.contains("ABS_MT_POSITION_Y"), let maxVal = extractMaxValue(from: line) {
                maxY = maxVal
            }
        }

        // 兼容 Android 11~17 各种 dumpsys 屏幕旋转输出字段
        let rotRes = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "dumpsys window displays | grep -E 'mCurrentOrientation|SurfaceOrientation|rotation=' | head -n 5"]
        )
        var rotation = 0
        let patterns = [
            #"SurfaceOrientation:\s*([0-3])"#,
            #"mCurrentOrientation=([0-3])"#,
            #"rotation\s*([0-3])"#,
            #"rotation=([0-3])"#
        ]
        for pat in patterns {
            if let match = rotRes.stdout.range(of: pat, options: .regularExpression) {
                let sub = rotRes.stdout[match]
                if let digit = sub.last, let val = Int(String(digit)) {
                    rotation = val
                    break
                }
            }
        }
        return TouchInputGeometry(maxX: maxX, maxY: maxY, rotation: rotation)
    }

    private func extractMaxValue(from line: String) -> Int? {
        guard let range = line.range(of: #"max\s+([0-9]+)"#, options: .regularExpression) else { return nil }
        let token = line[range].replacingOccurrences(of: "max", with: "").trimmingCharacters(in: .whitespaces)
        return Int(token)
    }

    /// 切换手机横屏 / 竖屏（保持真机手机 sw<430dp 身份不变，仅切换旋转方向）
    func setScreenLandscape(serial: String, landscape: Bool, onLog: @escaping @Sendable (String) -> Void) async {
        // 锁定传感器自动旋转并指定方向：0=竖屏，1=横屏
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "settings", "put", "system", "accelerometer_rotation", "0"])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "settings", "put", "system", "user_rotation", landscape ? "1" : "0"])
        onLog(landscape ? "📱 已切换为手机横屏模式（仍保持真机手机 sw 身份）" : "📱 已切换为手机竖屏模式")
    }

    /// 恢复自动旋转（打开横屏手游时自动横屏，日常 App 保持竖屏）
    func enableAutoRotation(serial: String, onLog: @escaping @Sendable (String) -> Void) async {
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "settings", "put", "system", "accelerometer_rotation", "1"])
        onLog("🔄 已恢复自动屏幕旋转（打开手游自动横屏）")
    }

    /// 一键校验当前运行中的虚拟机是否被 Android 系统识别为“真机手机”而非平板
    func verifyPhoneIdentity(serial: String) async -> String {
        let sizeRes = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "wm", "size"])
        let densityRes = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "wm", "density"])
        let charRes = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "getprop", "ro.build.characteristics"])
        let modelRes = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "getprop", "ro.product.model"])

        let sizeStr = sizeRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let densityStr = densityRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let chars = charRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        let model = modelRes.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        // 解析 width/height/dpi 计算实际 smallestWidthDp
        var swInfo = ""
        if let sizeMatch = sizeStr.range(of: #"([0-9]+)x([0-9]+)"#, options: .regularExpression),
           let dpiMatch = densityStr.range(of: #"([0-9]+)"#, options: .regularExpression) {
            let wh = sizeStr[sizeMatch].split(separator: "x").compactMap { Int($0) }
            if wh.count == 2, let dpi = Int(densityStr[dpiMatch]), dpi > 0 {
                let sw = Int((Double(min(wh[0], wh[1])) / (Double(dpi) / 160.0)).rounded())
                let verdict = sw < 600 ? "✅ 严格判定为手机 (sw\(sw)dp < 600dp)" : "⚠️ 当前 sw\(sw)dp >= 600dp，可能被识别为平板"
                swInfo = "\n判定结果：\(verdict)"
            }
        }
        return "分辨率：\(sizeStr) | 密度：\(densityStr)\n机型：\(model.isEmpty ? "Phone" : model) | 特征：\(chars.isEmpty ? "default" : chars)\(swInfo)"
    }

    // MARK: - 商业模拟器级增强能力（一键精装美化、已装应用管理、录屏、按键、剪贴板、摇一摇、电量）

    /// 已安装的第三方应用信息
    struct InstalledAppInfo: Identifiable, Equatable, Sendable {
        var id: String { packageName }
        let packageName: String
        let apkPath: String
        let versionName: String
    }

    /// 方案 1 一键精装美化（彻底告别 AOSP 毛坯房 + 鼠标防误触 + iPhone 桌面习惯）
    /// 1. 隐藏/禁用复古毛坯 WebView Browser Tester (org.chromium.webview_shell)
    /// 2. 强制开启鼠标最友好、防误触的底部三键导航栏（避免上滑手势误触）
    /// 3. 开启 0.5x 高刷丝滑过渡动画 + 延长息屏至 30 分钟（挂机不黑屏）
    /// 4. 开启高质感暗黑模式（可选）+ 同步执行简体中文/北京时间/国内联网检测优化
    func applyOneClickBeautify(
        serial: String,
        darkMode: Bool = true,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        onLog("✨ 开始执行「一键精装美化（防误触鼠标友好 + 去毛坯房）」...")
        let steps: [(String, [String])] = [
            ("隐藏复古 WebView 测试壳", ["shell", "pm", "disable-user", "--user", "0", "org.chromium.webview_shell"]),
            ("启用鼠标防误触三键导航栏", ["shell", "cmd", "overlay", "enable-exclusive", "com.android.internal.systemui.navbar.threebutton"]),
            ("设置 0.5x 极速窗口动画", ["shell", "settings", "put", "global", "window_animation_scale", "0.5"]),
            ("设置 0.5x 极速过渡动画", ["shell", "settings", "put", "global", "transition_animation_scale", "0.5"]),
            ("设置 0.5x 极速动效时长", ["shell", "settings", "put", "global", "animator_duration_scale", "0.5"]),
            ("延长自动息屏至 30 分钟", ["shell", "settings", "put", "system", "screen_off_timeout", "1800000"]),
            (darkMode ? "切换高质感深色主题" : "切换清爽浅色主题", ["shell", "cmd", "uimode", "night", darkMode ? "yes" : "no"])
        ]

        for (label, cmd) in steps {
            let r = await ShellRunner.run(executable: adb, arguments: ["-s", serial] + cmd)
            if r.isSuccess {
                onLog("  ✓ \(label)")
            } else {
                onLog("  ⚠️ \(label) 跳过：\(r.stderr.trimmingCharacters(in: .whitespacesAndNewlines))")
            }
        }

        _ = await applyChinaLocalization(serial: serial, onLog: onLog)
        onLog("✨ 精装系统基础优化完成！")
        return true
    }

    /// 将指定包名的桌面设为默认主屏幕（Home Launcher），并自动拉起到桌面
    func setDefaultHomeLauncher(serial: String, packageName: String, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        let query = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "cmd package resolve-activity --brief -a android.intent.action.MAIN -c android.intent.category.HOME \(packageName)"]
        )
        let lines = query.stdout.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { $0.contains("/") }
        guard let component = lines.last else {
            onLog("⚠️ 未找到 \(packageName) 的主屏入口")
            return false
        }
        let setRes = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "cmd", "package", "set-home-activity", component]
        )
        // 自动授予亮度写入与硬件 GNSS 唤醒权限（零弹窗）
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "appops", "set", packageName, "WRITE_SETTINGS", "allow"])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "pm", "grant", packageName, "android.permission.ACCESS_FINE_LOCATION"])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "pm", "grant", packageName, "android.permission.ACCESS_COARSE_LOCATION"])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input", "keyevent", "3"])
        if setRes.isSuccess {
            onLog("🏠 已自动设为默认主屏幕（无抽屉平铺桌面）：\(component)")
            return true
        }
        return false
    }

    /// 列出已安装的所有第三方用户 App（含 apkPath 与 versionName，单次 shell 高速获取）
    func listInstalledUserApps(serial: String) async -> [InstalledAppInfo] {
        let script = """
        for line in $(pm list packages -3 -f 2>/dev/null); do
          body="${line#package:}"
          pkg="${body##*=}"
          path="${body%=*}"
          [ -z "$pkg" ] && continue
          ver=$(dumpsys package "$pkg" 2>/dev/null | grep -m1 "versionName=" | sed 's/.*versionName=//' | tr -d '\\r')
          printf '%s|%s|%s\\n' "$pkg" "$path" "$ver"
        done
        """
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", script])
        var apps: [InstalledAppInfo] = []
        for line in res.stdout.components(separatedBy: .newlines) {
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty else { continue }
            let parts = trimmed.components(separatedBy: "|")
            if parts.count >= 2 {
                let pkg = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
                let path = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
                let ver = parts.count >= 3 ? parts[2].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                if !pkg.isEmpty && !pkg.contains(" ") {
                    apps.append(InstalledAppInfo(packageName: pkg, apkPath: path, versionName: ver))
                }
            }
        }
        return apps.sorted { $0.packageName < $1.packageName }
    }

    func launchApp(serial: String, packageName: String, onLog: @escaping @Sendable (String) -> Void) async {
        _ = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "monkey", "-p", packageName, "-c", "android.intent.category.LAUNCHER", "1"]
        )
        onLog("🚀 已启动应用：\(packageName)")
    }

    func forceStopApp(serial: String, packageName: String, onLog: @escaping @Sendable (String) -> Void) async {
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "am", "force-stop", packageName])
        onLog("⏹ 已强行停止：\(packageName)")
    }

    func clearAppData(serial: String, packageName: String, onLog: @escaping @Sendable (String) -> Void) async {
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "pm", "clear", packageName])
        onLog("🧹 已清除应用数据与缓存：\(packageName)")
    }

    func uninstallApp(serial: String, packageName: String, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        let r = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "uninstall", packageName])
        if r.isSuccess {
            onLog("🗑 已卸载应用：\(packageName)")
        } else {
            onLog("❌ 卸载失败：\(r.combinedOutput)")
        }
        return r.isSuccess
    }

    /// 发送手机实体按键事件（返回=4, 主页=3, 多任务=187, 音量+=24, 音量-=25, 静音=164, 电源=26）
    func sendKeyEvent(serial: String, keyCode: Int) async {
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input", "keyevent", "\(keyCode)"])
    }

    /// 将 Mac 端文本智能输入到手机（纯 ASCII 在拟人模式下按真人打字节律分段键入；中文/Emoji 通过内置 clip_bridge.dex 写入剪贴板并粘贴）
    @discardableResult
    func inputTextSmart(
        serial: String,
        text: String,
        autoPasteUnicode: Bool = true,
        humanizedTyping: Bool = false,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> String {
        let trimmed = text.trimmingCharacters(in: .newlines)
        guard !trimmed.isEmpty else { return "empty" }

        // 1. 仅在含非 ASCII 或需要同步剪贴板时写入剪贴板（拟人 ASCII 逐字打字不污染剪贴板）
        let isPureASCII = trimmed.allSatisfy({ $0.isASCII && !$0.isNewline })
        if isPureASCII {
            if humanizedTyping && trimmed.count <= 48 {
                // 拟人化分块/逐字键入，带 45~115ms 随机打字节奏
                var idx = trimmed.startIndex
                while idx < trimmed.endIndex {
                    let step = Int.random(in: 1...2)
                    let end = trimmed.index(idx, offsetBy: step, limitedBy: trimmed.endIndex) ?? trimmed.endIndex
                    let piece = escapeForADBInputText(String(trimmed[idx..<end]))
                    _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input", "text", piece])
                    idx = end
                    if idx < trimmed.endIndex {
                        try? await Task.sleep(nanoseconds: UInt64.random(in: 45_000_000...115_000_000))
                    }
                }
                onLog("⌨️ 已按拟人打字节律输入 ASCII 文本 (\(trimmed.count) 字符)")
                return "ascii_humanized"
            } else {
                let inputSafe = escapeForADBInputText(trimmed)
                _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input", "text", inputSafe])
                onLog("⌨️ 已将文本输入到手机焦点输入框")
                return "ascii_direct"
            }
        }

        // 2. 非 ASCII（中文/Emoji）：通过内置 3.2KB clip_bridge.dex 写入 Android 10~17 系统剪贴板并粘贴
        let clipOk = await writeClipboardViaBridge(serial: serial, text: trimmed)
        if clipOk {
            if autoPasteUnicode {
                try? await Task.sleep(nanoseconds: UInt64.random(in: 90_000_000...180_000_000))
                _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input", "keyevent", "279"])
                onLog("⌨️ 已通过系统剪贴板将中文/Unicode 文本粘贴到焦点输入框")
                return "clipboard_paste"
            } else {
                onLog("📋 已将中文文本写入手机系统剪贴板")
                return "clipboard_only"
            }
        } else {
            onLog("⚠️ 剪贴板桥未就绪，未能写入非 ASCII 文本")
            return "failed"
        }
    }

    private func escapeForADBInputText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: " ", with: "%s")
            .replacingOccurrences(of: "&", with: "\\&")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: "(", with: "\\(")
            .replacingOccurrences(of: ")", with: "\\)")
            .replacingOccurrences(of: "\"", with: "\\\"")
            .replacingOccurrences(of: "'", with: "\\'")
    }

    /// 供控制台快捷发送文本使用
    func sendTextToDevice(serial: String, text: String, onLog: @escaping @Sendable (String) -> Void) async {
        _ = await inputTextSmart(serial: serial, text: text, autoPasteUnicode: true, onLog: onLog)
    }

    /// 推送内置 3.2KB clip_bridge.dex 并通过 app_process 调用 Android IClipboard 写入任意 UTF-8 文本
    private func writeClipboardViaBridge(serial: String, text: String) async -> Bool {
        guard let dexURL = locateClipBridgeDex() else { return false }
        let remoteDex = "/data/local/tmp/clip_bridge.dex"
        let check = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "[ -f \(remoteDex) ] && echo YES || echo NO"])
        if !check.stdout.contains("YES") {
            let push = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "push", dexURL.path, remoteDex])
            if !push.isSuccess { return false }
        }
        let b64 = Data(text.utf8).base64EncodedString()
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "CLASSPATH=\(remoteDex) app_process / com.droidbox.home.ClipBridge '\(b64)'"]
        )
        return res.isSuccess && res.stdout.contains("CLIP_OK")
    }

    private func locateClipBridgeDex() -> URL? {
        if let bundled = Bundle.main.url(forResource: "clip_bridge", withExtension: "dex") {
            return bundled
        }
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/clip_bridge.dex")
        return FileManager.default.fileExists(atPath: cwdURL.path) ? cwdURL : nil
    }

    /// 模拟真实手机“摇一摇”（发送三轴加速度脉冲）
    func simulateShake(serial: String, onLog: @escaping @Sendable (String) -> Void) async {
        onLog("📳 正在模拟手机摇一摇...")
        let sequence = ["22:18:15", "-20:-15:8", "24:-16:12", "-18:20:6", "0:9.81:0"]
        for vec in sequence {
            _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "emu", "sensor", "set", "acceleration", vec])
            try? await Task.sleep(nanoseconds: 90_000_000)
        }
        onLog("✅ 摇一摇模拟完成")
    }

    /// 模拟电池电量与充电状态
    func setBatterySimulation(serial: String, level: Int, charging: Bool, onLog: @escaping @Sendable (String) -> Void) async {
        let clamped = max(1, min(100, level))
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "emu", "power", "capacity", "\(clamped)"])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "emu", "power", "ac", charging ? "on" : "off"])
        onLog("🔋 已模拟电量 \(clamped)% (\(charging ? "充电中" : "电池供电"))")
    }

    /// 高清录屏管理（支持开始/停止并自动拉取 MP4 到 Mac 桌面）
    private var recordingProcesses: [String: Process] = [:]
    private let recordLock = NSLock()

    func startScreenRecording(serial: String, onLog: @escaping @Sendable (String) -> Void) -> Bool {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: adb)
        proc.arguments = ["-s", serial, "shell", "screenrecord", "--time-limit", "180", "/sdcard/droidbox_rec.mp4"]
        proc.environment = DroidBoxPaths.baseEnvironment()
        do {
            try proc.run()
            recordLock.withLock { recordingProcesses[serial] = proc }
            onLog("🔴 开始高清录屏（最长 3 分钟，点击「停止录屏」自动存至桌面）...")
            return true
        } catch {
            onLog("❌ 启动录屏失败：\(error.localizedDescription)")
            return false
        }
    }

    func stopScreenRecording(serial: String, displayName: String, onLog: @escaping @Sendable (String) -> Void) async -> URL? {
        let proc = recordLock.withLock { recordingProcesses.removeValue(forKey: serial) }
        // 优雅发 SIGINT 给设备端 screenrecord，确保 MP4 尾部索引完整写入不损坏
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "pkill", "-2", "screenrecord"])
        try? await Task.sleep(nanoseconds: 1_200_000_000)
        if let proc, proc.isRunning {
            proc.terminate()
        }

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let fileName = "DroidBox_\(displayName)_\(formatter.string(from: Date())).mp4"
        let desktop = FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first!
        let localURL = desktop.appendingPathComponent(fileName)

        let pull = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "pull", "/sdcard/droidbox_rec.mp4", localURL.path])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "rm", "-f", "/sdcard/droidbox_rec.mp4"])
        if pull.isSuccess {
            onLog("🎬 录屏已保存到桌面：\(fileName)")
            return localURL
        }
        onLog("❌ 拉取录屏失败：\(pull.stderr)")
        return nil
    }

    // MARK: - 快照管理

    func listSnapshots(serial: String, cleanBaselineName: String) async -> [VMSnapshotInfo] {
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "emu", "avd", "snapshot", "list"]
        )
        var snapshots: [VMSnapshotInfo] = []
        let lines = res.stdout.components(separatedBy: .newlines)
        var inTable = false
        for line in lines {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("ID") && trimmed.contains("TAG") {
                inTable = true
                continue
            }
            if !inTable || trimmed.isEmpty || trimmed == "OK" || trimmed.hasPrefix("List of") {
                continue
            }
            let cols = trimmed.split(whereSeparator: { $0.isWhitespace }).map(String.init)
            if cols.count >= 5 {
                let tag = cols[1]
                let size = cols[2]
                let date = "\(cols[3]) \(cols[4])"
                snapshots.append(VMSnapshotInfo(
                    name: tag,
                    sizeText: size,
                    dateText: date,
                    isCleanBaseline: tag == cleanBaselineName
                ))
            }
        }
        return snapshots
    }

    func saveSnapshot(serial: String, name: String, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        onLog("💾 正在保存快照「\(name)」...")
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "emu", "avd", "snapshot", "save", name]
        )
        if res.isSuccess && !res.combinedOutput.contains("KO:") {
            onLog("✅ 快照「\(name)」保存成功")
            return true
        }
        onLog("❌ 保存快照失败：\(res.combinedOutput)")
        return false
    }

    func loadSnapshot(serial: String, name: String, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        onLog("⏪ 正在恢复快照「\(name)」...")
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "emu", "avd", "snapshot", "load", name]
        )
        if res.isSuccess && !res.combinedOutput.contains("KO:") {
            onLog("✅ 已回滚到快照「\(name)」")
            return true
        }
        onLog("❌ 恢复快照失败：\(res.combinedOutput)")
        return false
    }

    func deleteSnapshot(serial: String, name: String, onLog: @escaping @Sendable (String) -> Void) async -> Bool {
        let res = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "emu", "avd", "snapshot", "delete", name]
        )
        if res.isSuccess {
            onLog("🗑 已删除快照「\(name)」")
            return true
        }
        return false
    }
}
