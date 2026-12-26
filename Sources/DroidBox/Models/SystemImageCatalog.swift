import Foundation

/// ARM64 Android 系统镜像目录（面向 Apple Silicon 原生零转译，已对齐官方最新稳定版 Android 17）
struct AndroidSystemImageItem: Identifiable, Codable, Equatable {
    let id: String
    let apiLabel: String
    let androidVersion: String
    let variant: String            // "default", "google_apis", "google_apis_playstore"
    let variantTitle: String
    let sdkPackage: String
    let description: String
    let supportsRoot: Bool
    let isPrivacyFocused: Bool
    let isRecommended: Bool

    var shortLabel: String {
        "Android \(androidVersion) (\(variantTitle))"
    }

    static let catalog: [AndroidSystemImageItem] = [
        AndroidSystemImageItem(
            id: "api37-2-aosp-default",
            apiLabel: "API 37.2",
            androidVersion: "17",
            variant: "default",
            variantTitle: "最新纯净无谷歌 · 可 Root",
            sdkPackage: "system-images;android-37.2;default;arm64-v8a",
            description: "国内首选最新系统：Android 17 纯净开源 AOSP，无谷歌全家桶、不连 Google、内存省、可 Root，配合国内一键优化即开即用。",
            supportsRoot: true,
            isPrivacyFocused: true,
            isRecommended: true
        ),
        AndroidSystemImageItem(
            id: "api37-2-google-apis",
            apiLabel: "API 37.2",
            androidVersion: "17",
            variant: "google_apis",
            variantTitle: "最新可 Root + GMS",
            sdkPackage: "system-images;android-37.2;google_apis;arm64-v8a",
            description: "Android 17 稳定版 + Google 基础服务，支持 adb root，兼顾国内外软件与最新系统特性。",
            supportsRoot: true,
            isPrivacyFocused: false,
            isRecommended: false
        ),
        AndroidSystemImageItem(
            id: "api36-aosp-default",
            apiLabel: "API 36",
            androidVersion: "16",
            variant: "default",
            variantTitle: "纯净无谷歌 · 可 Root",
            sdkPackage: "system-images;android-36;default;arm64-v8a",
            description: "Android 16 稳定纯净版，无谷歌服务、极佳国内 App 与手游兼容表现，适合隐私隔离和主力多开。",
            supportsRoot: true,
            isPrivacyFocused: true,
            isRecommended: false
        ),
        AndroidSystemImageItem(
            id: "api35-aosp-default",
            apiLabel: "API 35",
            androidVersion: "15",
            variant: "default",
            variantTitle: "稳定高兼容 · 无谷歌",
            sdkPackage: "system-images;android-35;default;arm64-v8a",
            description: "Android 15 成熟稳定纯净版，若个别国内手游/老应用尚未适配 Android 17，推荐选此版本。",
            supportsRoot: true,
            isPrivacyFocused: true,
            isRecommended: false
        ),
        AndroidSystemImageItem(
            id: "api34-google-apis",
            apiLabel: "API 34",
            androidVersion: "14",
            variant: "google_apis",
            variantTitle: "经典高兼容 · 可 Root",
            sdkPackage: "system-images;android-34;google_apis;arm64-v8a",
            description: "广泛验证的 Android 14 经典版本，老旧软件与大型手游兼容性极高，支持完整 Root 与 Vulkan。",
            supportsRoot: true,
            isPrivacyFocused: false,
            isRecommended: false
        ),
        AndroidSystemImageItem(
            id: "api37-2-playstore",
            apiLabel: "API 37.2",
            androidVersion: "17",
            variant: "google_apis_playstore",
            variantTitle: "官方 Play 商店",
            sdkPackage: "system-images;android-37.2;google_apis_playstore;arm64-v8a",
            description: "Android 17 + 完整 Google Play 商店，适合直接下载海外正版手游与应用（官方策略限制不可 adb root）。",
            supportsRoot: false,
            isPrivacyFocused: false,
            isRecommended: false
        )
    ]
}
