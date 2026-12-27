import Foundation

/// 虚拟机运行状态
enum VMRuntimeState: Equatable {
    case stopped
    case starting
    case running(consolePort: Int, serial: String, sandboxMode: Bool)
    case stopping

    var isRunning: Bool {
        if case .running = self { return true }
        return false
    }

    var isBusy: Bool {
        switch self {
        case .starting, .stopping: return true
        default: return false
        }
    }

    var serial: String? {
        if case .running(_, let serial, _) = self { return serial }
        return nil
    }

    var consolePort: Int? {
        if case .running(let port, _, _) = self { return port }
        return nil
    }

    var isSandboxMode: Bool {
        if case .running(_, _, let sandbox) = self { return sandbox }
        return false
    }

    var statusLabel: String {
        switch self {
        case .stopped: return "已停止"
        case .starting: return "启动中..."
        case .running(_, _, let sandbox): return sandbox ? "隐私沙箱运行中" : "运行中"
        case .stopping: return "正在关闭..."
        }
    }
}

/// 预设机型分辨率与 DPI（默认全部严格满足 Android 真机手机 sw < 430dp，防止被 App 误判为平板）
enum DeviceScreenPreset: String, Codable, CaseIterable, Identifiable {
    case flagshipPhone = "旗舰真机 (1080×2400 · 440DPI · sw393dp)"
    case smoothGamingPhone = "流畅手游手机 (720×1600 · 320DPI · sw360dp)"
    case compactPhone = "标准直屏手机 (1080×2340 · 420DPI · sw411dp)"
    case qhdPhone = "2K 旗舰手机 (1440×3120 · 560DPI · sw411dp)"

    var id: String { rawValue }

    var width: Int {
        switch self {
        case .flagshipPhone: return 1080
        case .smoothGamingPhone: return 720
        case .compactPhone: return 1080
        case .qhdPhone: return 1440
        }
    }

    var height: Int {
        switch self {
        case .flagshipPhone: return 2400
        case .smoothGamingPhone: return 1600
        case .compactPhone: return 2340
        case .qhdPhone: return 3120
        }
    }

    var dpi: Int {
        switch self {
        case .flagshipPhone: return 440
        case .smoothGamingPhone: return 320
        case .compactPhone: return 420
        case .qhdPhone: return 560
        }
    }

    /// smallestScreenWidthDp = min(width, height) / (dpi / 160)，真机手机需严格小于 600dp（通常 360~430dp）
    var smallestWidthDp: Int {
        let minPx = Double(min(width, height))
        return Int((minPx / (Double(dpi) / 160.0)).rounded())
    }
}

/// 虚拟 SIM 卡运营商预设（默认中国联通 46001，彻底告别系统默认美国 T-Mobile）
enum CarrierPreset: String, Codable, CaseIterable, Identifiable {
    case chinaUnicom = "中国联通 (46001 · 默认)"
    case chinaMobile = "中国移动 (46000)"
    case chinaTelecom = "中国电信 (46011)"
    case chinaBroadnet = "中国广电 (46015)"
    case defaultUS = "系统默认 (T-Mobile US)"

    var id: String { rawValue }

    var operatorName: String {
        switch self {
        case .chinaUnicom: return "中国联通"
        case .chinaMobile: return "中国移动"
        case .chinaTelecom: return "中国电信"
        case .chinaBroadnet: return "中国广电"
        case .defaultUS: return "T-Mobile"
        }
    }

    var numericCode: String {
        switch self {
        case .chinaUnicom: return "46001"
        case .chinaMobile: return "46000"
        case .chinaTelecom: return "46011"
        case .chinaBroadnet: return "46015"
        case .defaultUS: return "310260"
        }
    }

    var isoCountry: String {
        self == .defaultUS ? "us" : "cn"
    }
}

/// 真机机型身份预设
struct PhoneModelPreset: Identifiable, Equatable {
    let id: String
    let displayName: String
    let manufacturer: String
    let model: String

    static let all: [PhoneModelPreset] = [
        PhoneModelPreset(id: "xiaomi15", displayName: "小米 15 (Xiaomi 24129PN74C)", manufacturer: "Xiaomi", model: "24129PN74C"),
        PhoneModelPreset(id: "oneplus13", displayName: "一加 13 (PJZ110)", manufacturer: "OnePlus", model: "PJZ110"),
        PhoneModelPreset(id: "oppo_x8", displayName: "OPPO Find X8 (PKB110)", manufacturer: "OPPO", model: "PKB110"),
        PhoneModelPreset(id: "pixel9pro", displayName: "Google Pixel 9 Pro", manufacturer: "Google", model: "Pixel 9 Pro"),
        PhoneModelPreset(id: "samsung_s25", displayName: "三星 Galaxy S25 (SM-S9310)", manufacturer: "samsung", model: "SM-S9310")
    ]
}

/// 单个虚拟机实例的配置元数据（持久存储在 profiles/<id>.json）
struct VMInstanceConfig: Codable, Identifiable, Equatable {
    var id: String                  // 同时作为 AVD 名称（字母/数字/下划线）
    var displayName: String
    var systemImagePackage: String  // 如 system-images;android-37.2;default;arm64-v8a
    var androidVersionLabel: String // 如 Android 17 (纯净无谷歌)
    var cpuCores: Int               // 2 ~ 8
    var ramMB: Int                  // 2048 ~ 8192
    var diskSizeMB: Int             // 默认 12288 (12GB)
    var screenPreset: DeviceScreenPreset
    var customWidth: Int
    var customHeight: Int
    var customDPI: Int
    var enableWritableSystem: Bool  // Root 可写 /system 分区
    var enableMagiskRoot: Bool      // 单实例开关：是否挂载 Magisk Root ramdisk（关闭即为纯净无 Root 日常机）
    var enableVulkan: Bool          // 开启 Vulkan 图形加速（手游推荐）
    var enableChinaLocalization: Bool // 开机自动简体中文、北京时间、国内联网检测（消 Wi-Fi 感叹号）
    var enforcePhoneIdentity: Bool  // 真手机特征强化：强制手机 sw<430dp + GSM 基带 + 传感器防平板误判
    var httpProxy: String           // 可选独立代理，如 127.0.0.1:7890
    var isolateNetwork: Bool        // 离线纯沙箱模式（断网测试可疑 App）
    var customSystemImagePath: String // 可选：本地第三方开源 system.img / GSI 路径
    var cleanSnapshotName: String   // 用于“阅后即焚”隐私沙箱的纯净快照名
    var deviceManufacturer: String  // 自定义设备厂商标识
    var deviceModel: String         // 自定义设备型号标识
    var carrierPreset: CarrierPreset // 虚拟 SIM 卡运营商（默认中国联通）
    var keymapProfileId: String?    // 绑定的手游键鼠方案 ID
    var createdAt: Date

    enum CodingKeys: String, CodingKey {
        case id, displayName, systemImagePackage, androidVersionLabel, cpuCores, ramMB, diskSizeMB
        case screenPreset, customWidth, customHeight, customDPI, enableWritableSystem, enableMagiskRoot, enableVulkan
        case enableChinaLocalization, enforcePhoneIdentity, httpProxy, isolateNetwork, customSystemImagePath
        case cleanSnapshotName, deviceManufacturer, deviceModel, carrierPreset, keymapProfileId, createdAt
    }

    init(
        id: String,
        displayName: String,
        systemImagePackage: String,
        androidVersionLabel: String,
        cpuCores: Int,
        ramMB: Int,
        diskSizeMB: Int,
        screenPreset: DeviceScreenPreset,
        customWidth: Int,
        customHeight: Int,
        customDPI: Int,
        enableWritableSystem: Bool,
        enableMagiskRoot: Bool = false,
        enableVulkan: Bool,
        enableChinaLocalization: Bool,
        enforcePhoneIdentity: Bool,
        httpProxy: String,
        isolateNetwork: Bool,
        customSystemImagePath: String,
        cleanSnapshotName: String,
        deviceManufacturer: String,
        deviceModel: String,
        carrierPreset: CarrierPreset = .chinaUnicom,
        keymapProfileId: String?,
        createdAt: Date
    ) {
        self.id = id
        self.displayName = displayName
        self.systemImagePackage = systemImagePackage
        self.androidVersionLabel = androidVersionLabel
        self.cpuCores = cpuCores
        self.ramMB = ramMB
        self.diskSizeMB = diskSizeMB
        self.screenPreset = screenPreset
        self.customWidth = customWidth
        self.customHeight = customHeight
        self.customDPI = customDPI
        self.enableWritableSystem = enableWritableSystem
        self.enableMagiskRoot = enableMagiskRoot
        self.enableVulkan = enableVulkan
        self.enableChinaLocalization = enableChinaLocalization
        self.enforcePhoneIdentity = enforcePhoneIdentity
        self.httpProxy = httpProxy
        self.isolateNetwork = isolateNetwork
        self.customSystemImagePath = customSystemImagePath
        self.cleanSnapshotName = cleanSnapshotName
        self.deviceManufacturer = deviceManufacturer
        self.deviceModel = deviceModel
        self.carrierPreset = carrierPreset
        self.keymapProfileId = keymapProfileId
        self.createdAt = createdAt
    }

    /// 向后兼容旧版 profiles/*.json
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        displayName = try c.decode(String.self, forKey: .displayName)
        systemImagePackage = try c.decode(String.self, forKey: .systemImagePackage)
        androidVersionLabel = try c.decode(String.self, forKey: .androidVersionLabel)
        cpuCores = try c.decode(Int.self, forKey: .cpuCores)
        ramMB = try c.decode(Int.self, forKey: .ramMB)
        diskSizeMB = try c.decode(Int.self, forKey: .diskSizeMB)
        screenPreset = try c.decode(DeviceScreenPreset.self, forKey: .screenPreset)
        customWidth = try c.decode(Int.self, forKey: .customWidth)
        customHeight = try c.decode(Int.self, forKey: .customHeight)
        customDPI = try c.decode(Int.self, forKey: .customDPI)
        enableWritableSystem = try c.decode(Bool.self, forKey: .enableWritableSystem)
        enableMagiskRoot = try c.decodeIfPresent(Bool.self, forKey: .enableMagiskRoot) ?? false
        enableVulkan = try c.decode(Bool.self, forKey: .enableVulkan)
        enableChinaLocalization = try c.decode(Bool.self, forKey: .enableChinaLocalization)
        enforcePhoneIdentity = try c.decode(Bool.self, forKey: .enforcePhoneIdentity)
        httpProxy = try c.decode(String.self, forKey: .httpProxy)
        isolateNetwork = try c.decode(Bool.self, forKey: .isolateNetwork)
        customSystemImagePath = try c.decode(String.self, forKey: .customSystemImagePath)
        cleanSnapshotName = try c.decode(String.self, forKey: .cleanSnapshotName)
        deviceManufacturer = try c.decode(String.self, forKey: .deviceManufacturer)
        deviceModel = try c.decode(String.self, forKey: .deviceModel)
        carrierPreset = try c.decodeIfPresent(CarrierPreset.self, forKey: .carrierPreset) ?? .chinaUnicom
        keymapProfileId = try c.decodeIfPresent(String.self, forKey: .keymapProfileId)
        createdAt = try c.decode(Date.self, forKey: .createdAt)
    }

    /// 动态计算当前配置的 smallestWidthDp，方便 UI 实时校验是否处于真机手机区间
    var calculatedSmallestWidthDp: Int {
        let minPx = Double(min(customWidth, customHeight))
        let scale = max(1.0, Double(customDPI) / 160.0)
        return Int((minPx / scale).rounded())
    }

    var isPhoneFormFactorSafe: Bool {
        calculatedSmallestWidthDp < 540
    }

    static func makeDefault(
        displayName: String,
        image: AndroidSystemImageItem,
        preset: DeviceScreenPreset = .flagshipPhone,
        phoneModel: PhoneModelPreset = PhoneModelPreset.all[0],
        cpuCores: Int = 4,
        ramMB: Int = 4096
    ) -> VMInstanceConfig {
        let safeSuffix = UUID().uuidString.prefix(8).lowercased()
        let avdId = "droidbox_\(safeSuffix)"
        return VMInstanceConfig(
            id: avdId,
            displayName: displayName,
            systemImagePackage: image.sdkPackage,
            androidVersionLabel: image.shortLabel,
            cpuCores: cpuCores,
            ramMB: ramMB,
            diskSizeMB: 12288,
            screenPreset: preset,
            customWidth: preset.width,
            customHeight: preset.height,
            customDPI: preset.dpi,
            enableWritableSystem: image.supportsRoot,
            enableMagiskRoot: false, // 默认纯净日常无 Root 机，需要 Magisk 时可在硬件设置一键开启
            enableVulkan: true,
            enableChinaLocalization: true,
            enforcePhoneIdentity: true,
            httpProxy: "",
            isolateNetwork: false,
            customSystemImagePath: "",
            cleanSnapshotName: "clean_baseline",
            deviceManufacturer: phoneModel.manufacturer,
            deviceModel: phoneModel.model,
            carrierPreset: .chinaUnicom,
            keymapProfileId: "preset_moba",
            createdAt: Date()
        )
    }
}

/// 虚拟机快照信息
struct VMSnapshotInfo: Identifiable, Equatable {
    var id: String { name }
    var name: String
    var sizeText: String
    var dateText: String
    var isCleanBaseline: Bool
}
