import Foundation

/// 下载镜像源模式
enum DownloadMirrorMode: String, CaseIterable, Identifiable {
    case chinaDirect = "国内免梯直连（清华源 + 腾讯云 CDN）"
    case officialDirect = "官方源（Adoptium + Google）"

    var id: String { rawValue }
}

/// 工具链健康状态
struct ToolchainStatus: Equatable {
    var hasJDK: Bool = false
    var hasCmdlineTools: Bool = false
    var hasPlatformTools: Bool = false
    var hasEmulator: Bool = false
    var installedImages: Set<String> = []
    var hasScrcpy: Bool = false
    var hasMagiskApk: Bool = false
    var patchedMagiskAPIs: Set<String> = []

    var isCoreReady: Bool {
        hasJDK && hasCmdlineTools && hasPlatformTools && hasEmulator
    }

    var missingSummary: String {
        var missing: [String] = []
        if !hasJDK { missing.append("便携版 JDK 21") }
        if !hasCmdlineTools { missing.append("Android 命令行工具") }
        if !hasPlatformTools { missing.append("ADB 工具") }
        if !hasEmulator { missing.append("ARM64 虚拟化引擎") }
        return missing.isEmpty ? "核心引擎已就绪" : "待安装：" + missing.joined(separator: "、")
    }
}

/// 负责免配置自动下载便携版 JDK 21、Android cmdline-tools、Emulator、ADB 与 ARM64 系统镜像
/// 默认使用国内免梯满速直连（清华 TUNA 镜像站 + 腾讯云 Android SDK 镜像站），无需代理或梯子
final class ToolchainManager {
    private let tunaJDKIndexURL = "https://mirrors.tuna.tsinghua.edu.cn/Adoptium/21/jdk/aarch64/mac/"
    private let adoptiumJDKURL = "https://api.adoptium.net/v3/binary/latest/21/ga/mac/aarch64/jdk/hotspot/normal/eclipse"

    private let tencentSDKBase = "https://mirrors.cloud.tencent.com/AndroidSDK/"
    private let googleSDKBase = "https://dl.google.com/android/repository/"

    func inspectStatus() -> ToolchainStatus {
        repairCorruptedPackageXMLsIfNeeded()
        let fm = FileManager.default
        let hasJDK = DroidBoxPaths.resolveJavaHome() != nil
        let hasCmd = fm.isExecutableFile(atPath: DroidBoxPaths.sdkManagerPath.path)
        let hasAdb = fm.isExecutableFile(atPath: DroidBoxPaths.adbPath.path)
        let hasEmu = fm.isExecutableFile(atPath: DroidBoxPaths.emulatorBinaryPath.path)
        let images = scanInstalledSystemImages()
        let hasScrcpy = DroidBoxPaths.hasCleanDisplayEngine
        let hasMagiskApk = fm.fileExists(atPath: DroidBoxPaths.magiskApkPath.path)
        let patchedAPIs = scanPatchedMagiskAPIs()
        return ToolchainStatus(
            hasJDK: hasJDK,
            hasCmdlineTools: hasCmd,
            hasPlatformTools: hasAdb,
            hasEmulator: hasEmu,
            installedImages: images,
            hasScrcpy: hasScrcpy,
            hasMagiskApk: hasMagiskApk,
            patchedMagiskAPIs: patchedAPIs
        )
    }

    /// 扫描已修补就绪的 Magisk ramdisk API 版本（如 "37.2", "36"）
    func scanPatchedMagiskAPIs() -> Set<String> {
        var apis: Set<String> = []
        guard let items = try? FileManager.default.contentsOfDirectory(atPath: DroidBoxPaths.rootKitsDir.path) else {
            return apis
        }
        for name in items where name.hasPrefix("ramdisk_magisk_") && name.hasSuffix(".img") {
            let trimmed = name
                .replacingOccurrences(of: "ramdisk_magisk_", with: "")
                .replacingOccurrences(of: ".img", with: "")
            if !trimmed.isEmpty {
                apis.insert(trimmed)
            }
        }
        return apis
    }

    /// 自动自愈历史缺少命名空间的 package.xml，无需重新下载任何镜像或工具
    func repairCorruptedPackageXMLsIfNeeded() {
        let fm = FileManager.default
        guard let enumerator = fm.enumerator(at: DroidBoxPaths.sdkDir, includingPropertiesForKeys: nil) else { return }
        let repoOpen = #"<sdk:sdk-repository xmlns:sdk="http://schemas.android.com/sdk/android/repo/repository2/03" xmlns:common="http://schemas.android.com/repository/android/common/02" xmlns:sdk-common="http://schemas.android.com/sdk/android/repo/common/03" xmlns:generic="http://schemas.android.com/repository/android/generic/02" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">"#
        let sysImgOpen = #"<sys-img:sdk-sys-img xmlns:sys-img="http://schemas.android.com/sdk/android/repo/sys-img2/03" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">"#

        while let fileURL = enumerator.nextObject() as? URL {
            guard fileURL.lastPathComponent == "package.xml" else { continue }
            guard var content = try? String(contentsOf: fileURL, encoding: .utf8) else { continue }
            var changed = false
            if content.contains("<sdk-repository >") {
                content = content
                    .replacingOccurrences(of: "<sdk-repository >", with: repoOpen)
                    .replacingOccurrences(of: "</sdk-repository>", with: "</sdk:sdk-repository>")
                changed = true
            } else if content.contains("<sdk-sys-img >") {
                content = content
                    .replacingOccurrences(of: "<sdk-sys-img >", with: sysImgOpen)
                    .replacingOccurrences(of: "</sdk-sys-img>", with: "</sys-img:sdk-sys-img>")
                changed = true
            }
            if changed {
                try? content.write(to: fileURL, atomically: true, encoding: .utf8)
            }
        }
    }

    /// 通过目录结构秒级扫描已下载的 system-images
    func scanInstalledSystemImages() -> Set<String> {
        var result: Set<String> = []
        let fm = FileManager.default
        let sysImgRoot = DroidBoxPaths.sdkDir.appendingPathComponent("system-images")
        guard let apiDirs = try? fm.contentsOfDirectory(atPath: sysImgRoot.path) else {
            return result
        }
        for api in apiDirs where api.hasPrefix("android-") {
            let apiPath = sysImgRoot.appendingPathComponent(api)
            guard let variantDirs = try? fm.contentsOfDirectory(atPath: apiPath.path) else { continue }
            for variant in variantDirs {
                let variantPath = apiPath.appendingPathComponent(variant)
                guard let abiDirs = try? fm.contentsOfDirectory(atPath: variantPath.path) else { continue }
                for abi in abiDirs where abi == "arm64-v8a" {
                    let pkgDir = variantPath.appendingPathComponent(abi)
                    let hasSystemImg = fm.fileExists(atPath: pkgDir.appendingPathComponent("system.img").path)
                    if hasSystemImg {
                        result.insert("system-images;\(api);\(variant);\(abi)")
                    }
                }
            }
        }
        return result
    }

    /// 一键安装全部核心引擎组件（默认全程走国内免梯直连 CDN，无需梯子/Homebrew/Android Studio/sudo）
    func installCoreToolchain(
        mirrorMode: DownloadMirrorMode = .chinaDirect,
        onProgress: @escaping @Sendable (Double, String) -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        try DroidBoxPaths.ensureDirectoriesExist()
        let status = inspectStatus()
        let isChina = (mirrorMode == .chinaDirect)
        onLog("🌐 当前下载通道：\(mirrorMode.rawValue)")

        // 1. 便携版 Temurin JDK 21 (Apple Silicon ARM64)
        if !status.hasJDK {
            onProgress(0.08, isChina ? "正在通过清华源免梯直连下载便携版 JDK 21..." : "正在下载便携版 JDK 21 (ARM64)...")
            let jdkURL = await resolveJDKDownloadURL(chinaDirect: isChina, onLog: onLog)
            onLog("▶ 下载便携版 JDK 21：\(jdkURL)")
            let tarPath = DroidBoxPaths.tempDir.appendingPathComponent("temurin-jdk21.tar.gz")
            try? FileManager.default.removeItem(at: tarPath)

            let dl = await downloadFile(url: jdkURL, destination: tarPath, bypassProxy: isChina, onLog: onLog)
            guard dl.isSuccess else {
                throw NSError(domain: "DroidBox", code: 101, userInfo: [NSLocalizedDescriptionKey: "下载便携版 JDK 21 失败：\(dl.stderr)"])
            }

            onProgress(0.24, "正在解压便携版 JDK 21...")
            let untar = await ShellRunner.run(
                executable: "/usr/bin/tar",
                arguments: ["-xzf", tarPath.path, "-C", DroidBoxPaths.jdkDir.path],
                onOutput: onLog
            )
            try? FileManager.default.removeItem(at: tarPath)
            guard untar.isSuccess, DroidBoxPaths.resolveJavaHome() != nil else {
                throw NSError(domain: "DroidBox", code: 102, userInfo: [NSLocalizedDescriptionKey: "解压 JDK 21 失败：\(untar.stderr)"])
            }
            onLog("✅ 便携版 JDK 21 安装完成")
        } else {
            onLog("✅ 便携版 JDK 21 已就绪")
        }

        // 2. Android Command-Line Tools（avdmanager / sdkmanager）
        if !status.hasCmdlineTools {
            onProgress(0.32, isChina ? "正在通过腾讯云直连下载 Android 命令行工具..." : "正在下载 Android 命令行工具...")
            try await installSDKPackageDirect(
                sdkPackage: "cmdline-tools;latest",
                targetDir: DroidBoxPaths.sdkDir.appendingPathComponent("cmdline-tools/latest", isDirectory: true),
                requireMacHost: true,
                mirrorMode: mirrorMode,
                onLog: onLog
            )
            onLog("✅ Android 命令行工具安装完成")
        } else {
            onLog("✅ Android 命令行工具已就绪")
        }

        // 3. platform-tools (ADB)
        if !status.hasPlatformTools {
            onProgress(0.50, isChina ? "正在通过腾讯云直连下载 ADB 工具..." : "正在下载 ADB 工具...")
            try await installSDKPackageDirect(
                sdkPackage: "platform-tools",
                targetDir: DroidBoxPaths.platformToolsDir,
                requireMacHost: true,
                mirrorMode: mirrorMode,
                onLog: onLog
            )
            onLog("✅ ADB (platform-tools) 安装完成")
        } else {
            onLog("✅ ADB 工具已就绪")
        }

        // 4. emulator (Apple Silicon 原生 ARM64 + HVF + Metal 硬件加速虚拟化引擎)
        if !status.hasEmulator {
            onProgress(0.66, isChina ? "正在通过腾讯云直连下载 ARM64 虚拟化引擎 (约 400MB)..." : "正在下载 ARM64 虚拟化引擎...")
            try await installSDKPackageDirect(
                sdkPackage: "emulator",
                targetDir: DroidBoxPaths.emulatorDir,
                requireMacHost: true,
                mirrorMode: mirrorMode,
                onLog: onLog
            )
            onLog("✅ ARM64 虚拟化引擎 (emulator) 安装完成")
        } else {
            onLog("✅ ARM64 虚拟化引擎已就绪")
        }

        onProgress(1.0, "核心引擎全部就绪！")
    }

    /// 下载并安装指定 ARM64 Android 系统镜像（默认直接从腾讯云国内 CDN 满速直连拉取，无需梯子！）
    func installSystemImage(
        sdkPackage: String,
        mirrorMode: DownloadMirrorMode = .chinaDirect,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        try DroidBoxPaths.ensureDirectoriesExist()
        let parts = sdkPackage.split(separator: ";").map(String.init)
        guard parts.count == 4 else {
            throw NSError(domain: "DroidBox", code: 109, userInfo: [NSLocalizedDescriptionKey: "无效的镜像包名：\(sdkPackage)"])
        }

        let targetDir = DroidBoxPaths.sdkDir
            .appendingPathComponent(parts[0], isDirectory: true)
            .appendingPathComponent(parts[1], isDirectory: true)
            .appendingPathComponent(parts[2], isDirectory: true)
            .appendingPathComponent(parts[3], isDirectory: true)

        onLog("▶ 准备通过「\(mirrorMode.rawValue)」拉取系统镜像：\(sdkPackage)...")
        try await installSDKPackageDirect(
            sdkPackage: sdkPackage,
            targetDir: targetDir,
            requireMacHost: false,
            mirrorMode: mirrorMode,
            onLog: onLog
        )
        onLog("✅ 系统镜像安装完成：\(sdkPackage)")
    }

    /// 卸载已下载的系统镜像以释放磁盘空间
    func uninstallSystemImage(
        sdkPackage: String,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        onLog("▶ 正在移除镜像：\(sdkPackage)...")
        let parts = sdkPackage.split(separator: ";").map(String.init)
        if parts.count == 4 {
            let dir = DroidBoxPaths.sdkDir
                .appendingPathComponent(parts[0])
                .appendingPathComponent(parts[1])
                .appendingPathComponent(parts[2])
                .appendingPathComponent(parts[3])
            if FileManager.default.fileExists(atPath: dir.path) {
                try FileManager.default.removeItem(at: dir)
            }
        }
        onLog("✅ 镜像已卸载：\(sdkPackage)")
    }

    // MARK: - 腾讯云 / 官方直连 XML 解析 + 满速下载 + 标准 package.xml 生成

    private func installSDKPackageDirect(
        sdkPackage: String,
        targetDir: URL,
        requireMacHost: Bool,
        mirrorMode: DownloadMirrorMode,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws {
        let isChina = (mirrorMode == .chinaDirect)
        let repoBase = isChina ? tencentSDKBase : googleSDKBase
        let (xmlURL, zipPrefix) = resolveRepoXMLAndPrefix(sdkPackage: sdkPackage, baseURL: repoBase)

        let pkgXMLDest = DroidBoxPaths.tempDir.appendingPathComponent("pkg_\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: pkgXMLDest) }

        // 1. 解析官方/腾讯云标准 repository XML，提取精准 macOS arm64 / 系统镜像 zip 链接并生成标准 localPackage package.xml
        guard let zipURL = await resolvePackageArchiveAndGenerateLocalXML(
            xmlURL: xmlURL,
            zipPrefix: zipPrefix,
            sdkPackage: sdkPackage,
            requireMacHost: requireMacHost,
            outputPackageXML: pkgXMLDest,
            bypassProxy: isChina,
            onLog: onLog
        ) else {
            // 如果国内直连未命中，尝试回退官方 sdkmanager
            onLog("⚠️ 镜像源未匹配到 \(sdkPackage)，尝试使用 sdkmanager 自动回退安装...")
            let fallback = await ShellRunner.run(
                executable: DroidBoxPaths.sdkManagerPath.path,
                arguments: ["--sdk_root=\(DroidBoxPaths.sdkDir.path)", sdkPackage],
                stdinInput: String(repeating: "y\n", count: 30),
                onOutput: onLog
            )
            guard fallback.isSuccess else {
                throw NSError(domain: "DroidBox", code: 110, userInfo: [NSLocalizedDescriptionKey: "安装 \(sdkPackage) 失败：\(fallback.combinedOutput)"])
            }
            return
        }

        onLog("▶ 直连下载地址：\(zipURL)")
        let zipFile = DroidBoxPaths.tempDir.appendingPathComponent("dl_\(UUID().uuidString).zip")
        let extractDir = DroidBoxPaths.tempDir.appendingPathComponent("ext_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: zipFile)
            try? FileManager.default.removeItem(at: extractDir)
        }

        // 2. 满速直连下载 zip（国内直连模式下自动跳过系统代理 --noproxy '*'，确保真正不走梯子）
        let dl = await downloadFile(url: zipURL, destination: zipFile, bypassProxy: isChina, onLog: onLog)
        guard dl.isSuccess else {
            throw NSError(domain: "DroidBox", code: 111, userInfo: [NSLocalizedDescriptionKey: "下载 \(sdkPackage) 失败：\(dl.stderr)"])
        }

        // 3. 原生 ditto 解压（完整保留符号链接与可执行权限）
        onLog("📦 正在解压 \(sdkPackage)...")
        try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let unzip = await ShellRunner.run(
            executable: "/usr/bin/ditto",
            arguments: ["-xk", zipFile.path, extractDir.path],
            onOutput: onLog
        )
        guard unzip.isSuccess else {
            throw NSError(domain: "DroidBox", code: 112, userInfo: [NSLocalizedDescriptionKey: "解压 \(sdkPackage) 失败：\(unzip.stderr)"])
        }

        // 4. 规范化目录层级（处理 zip 内带单层顶目录如 cmdline-tools/、emulator/、platform-tools/、arm64-v8a/ 的情况）
        let fm = FileManager.default
        let contentItems = (try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter { $0.lastPathComponent != "__MACOSX" && !$0.lastPathComponent.hasPrefix(".") } ?? []

        let sourceContentDir: URL
        if contentItems.count == 1,
           (try? contentItems[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            sourceContentDir = contentItems[0]
        } else {
            sourceContentDir = extractDir
        }

        try fm.createDirectory(at: targetDir.deletingLastPathComponent(), withIntermediateDirectories: true)
        if fm.fileExists(atPath: targetDir.path) {
            try fm.removeItem(at: targetDir)
        }
        try fm.moveItem(at: sourceContentDir, to: targetDir)

        // 5. 写入标准 package.xml，确保 avdmanager / emulator 100% 原生识别
        let finalPkgXML = targetDir.appendingPathComponent("package.xml")
        if fm.fileExists(atPath: pkgXMLDest.path) && !fm.fileExists(atPath: finalPkgXML.path) {
            try fm.copyItem(at: pkgXMLDest, to: finalPkgXML)
        }
    }

    private func resolveRepoXMLAndPrefix(sdkPackage: String, baseURL: String) -> (String, String) {
        if sdkPackage.hasPrefix("system-images;") {
            let parts = sdkPackage.split(separator: ";").map(String.init)
            let variant = parts.count >= 3 ? parts[2] : "default"
            switch variant {
            case "google_apis":
                let prefix = baseURL + "sys-img/google_apis/"
                return (prefix + "sys-img2-3.xml", prefix)
            case "google_apis_playstore":
                let prefix = baseURL + "sys-img/google_apis_playstore/"
                return (prefix + "sys-img2-3.xml", prefix)
            default:
                let prefix = baseURL + "sys-img/android/"
                return (prefix + "sys-img2-3.xml", prefix)
            }
        }
        return (baseURL + "repository2-3.xml", baseURL)
    }

    /// 使用 macOS 自带 python3 解析 Android SDK XML，精准提取 zip URL 并生成完全符合规范的 localPackage package.xml
    private func resolvePackageArchiveAndGenerateLocalXML(
        xmlURL: String,
        zipPrefix: String,
        sdkPackage: String,
        requireMacHost: Bool,
        outputPackageXML: URL,
        bypassProxy: Bool,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> String? {
        let xmlTemp = DroidBoxPaths.tempDir.appendingPathComponent("repo_\(UUID().uuidString).xml")
        defer { try? FileManager.default.removeItem(at: xmlTemp) }

        let fetch = await downloadFile(url: xmlURL, destination: xmlTemp, bypassProxy: bypassProxy, onLog: nil)
        guard fetch.isSuccess else {
            onLog("⚠️ 获取镜像索引失败：\(xmlURL)")
            return nil
        }

        let pyScript = """
        import sys, re, xml.etree.ElementTree as ET

        xml_file, pkg_path, require_mac, zip_prefix, out_pkg_xml = sys.argv[1:6]
        require_mac = (require_mac == '1')
        raw = open(xml_file, 'rb').read()
        root = ET.fromstring(raw)

        # 1. 优先筛选稳定版 channel-0（避免误下 canary），同条件下优先 macOS arm64
        matched_pkg = None
        best_url = None
        best_score = -1

        for pkg in root.iter():
            if not pkg.tag.endswith('remotePackage'):
                continue
            if pkg.attrib.get('path') != pkg_path:
                continue
            channel_ref = ''
            for ch in pkg:
                if ch.tag.endswith('channelRef'):
                    channel_ref = ch.attrib.get('ref', '')
            channel_bonus = 100 if channel_ref == 'channel-0' else (50 if channel_ref == 'channel-1' else 0)
            for arc in pkg.iter():
                if not arc.tag.endswith('archive'):
                    continue
                os_el = [c.text for c in arc if c.tag.endswith('host-os')]
                arch_el = [c.text for c in arc if c.tag.endswith('host-arch')]
                url_el = [c.text for c in arc.iter() if c.tag.endswith('url')]
                if not url_el:
                    continue
                u = url_el[0].strip()
                if require_mac:
                    if 'macosx' not in os_el:
                        continue
                    score = channel_bonus + (30 if ('aarch64' in arch_el or 'arm64' in u or 'aarch64' in u) else 10)
                else:
                    score = channel_bonus + 20
                if score > best_score:
                    best_score = score
                    best_url = u
                    matched_pkg = pkg

        if not best_url or matched_pkg is None:
            sys.exit(2)

        full_url = best_url if best_url.startswith('http') else (zip_prefix + best_url)

        # 先剔除 XML 声明与顶部 Copyright 注释，再精确提取带前缀的根标签与全部 xmlns 命名空间
        raw_text = raw.decode('utf-8', 'ignore')
        cleaned_head = re.sub(r'<!--.*?-->', '', raw_text, flags=re.S)
        cleaned_head = re.sub(r'<\\?.*?\\?>', '', cleaned_head, flags=re.S).lstrip()
        root_open_match = re.match(r'<([a-zA-Z0-9_:-]+)([^>]*)>', cleaned_head, flags=re.S)
        if root_open_match:
            full_root_tag = root_open_match.group(1)
            root_attrs = ' '.join(root_open_match.group(2).split())
        else:
            full_root_tag = 'sys-img:sdk-sys-img' if pkg_path.startswith('system-images;') else 'sdk:sdk-repository'
            root_attrs = (
                'xmlns:sys-img="http://schemas.android.com/sdk/android/repo/sys-img2/03" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
                if pkg_path.startswith('system-images;')
                else 'xmlns:sdk="http://schemas.android.com/sdk/android/repo/repository2/03" xmlns:common="http://schemas.android.com/repository/android/common/02" xmlns:sdk-common="http://schemas.android.com/sdk/android/repo/common/03" xmlns:generic="http://schemas.android.com/repository/android/generic/02" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance"'
            )

        # 提取匹配包名的原始 remotePackage 内容（优先保留含 channel-0 的块）
        escaped_path = re.escape(pkg_path)
        blocks = re.findall(rf'<remotePackage[^>]*path="{escaped_path}"[^>]*>(.*?)</remotePackage>', raw_text, re.S)
        selected_inner = None
        for b in blocks:
            if 'channel-0' in b:
                selected_inner = b
                break
        if selected_inner is None and blocks:
            selected_inner = blocks[0]

        if selected_inner is not None:
            inner = re.sub(r'<archives>.*?</archives>', '', selected_inner, flags=re.S)
            inner = re.sub(r'<channelRef[^>]*/>', '', inner, flags=re.S)
            inner = re.sub(r'<uses-license[^>]*/>', '', inner, flags=re.S)
            pkg_xml = f'<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\\n<{full_root_tag} {root_attrs}>\\n<localPackage path="{pkg_path}" obsolete="false">{inner}</localPackage>\\n</{full_root_tag}>\\n'
            open(out_pkg_xml, 'w', encoding='utf-8').write(pkg_xml)

        print(full_url)
        """

        let res = await ShellRunner.run(
            executable: "/usr/bin/python3",
            arguments: [
                "-c", pyScript,
                xmlTemp.path,
                sdkPackage,
                requireMacHost ? "1" : "0",
                zipPrefix,
                outputPackageXML.path
            ]
        )
        guard res.isSuccess else { return nil }
        let url = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    private func resolveJDKDownloadURL(
        chinaDirect: Bool,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> String {
        guard chinaDirect else { return adoptiumJDKURL }
        let htmlRes = await ShellRunner.run(
            executable: "/usr/bin/curl",
            arguments: ["-fsSL", "--noproxy", "*", "--connect-timeout", "8", tunaJDKIndexURL]
        )
        if htmlRes.isSuccess {
            let pattern = #"OpenJDK21U-jdk_aarch64_mac_hotspot_[^"]+\.tar\.gz"#
            let ns = htmlRes.stdout as NSString
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let matches = regex.matches(in: htmlRes.stdout, range: NSRange(location: 0, length: ns.length))
                let names = Set(matches.map { ns.substring(with: $0.range) }).sorted()
                if let latest = names.last {
                    return tunaJDKIndexURL + latest
                }
            }
        }
        onLog("⚠️ 清华源索引获取失败，自动回退至 Adoptium 官方地址")
        return adoptiumJDKURL
    }

    private func downloadFile(
        url: String,
        destination: URL,
        bypassProxy: Bool,
        onLog: (@Sendable (String) -> Void)?
    ) async -> ShellResult {
        var args = ["-fL", "--retry", "3", "--connect-timeout", "15"]
        if bypassProxy {
            // 强制不走梯子/系统代理，真正直连国内 CDN
            args += ["--noproxy", "*"]
        }
        if onLog == nil {
            args.append("-sS")
        } else {
            args.append("--no-progress-meter")
        }
        args += ["-o", destination.path, url]
        return await ShellRunner.run(executable: "/usr/bin/curl", arguments: args, onOutput: onLog)
    }

    // MARK: - 可选增强扩展一键安装（scrcpy 无侧栏引擎 / Magisk 官方 Root 按需拉取与修补）

    /// 从 Genymobile/scrcpy 官方 GitHub Releases 下载并安装 Apple Silicon 原生无侧栏显示引擎
    func installCleanDisplayEngine(onLog: @escaping @Sendable (String) -> Void) async throws {
        try DroidBoxPaths.ensureDirectoriesExist()
        onLog("🖥 正在查询 Genymobile/scrcpy 最新 Apple Silicon Release...")

        let (tag, assetURL) = try await fetchLatestGitHubAsset(
            repo: "Genymobile/scrcpy",
            matching: { name in
                let lower = name.lowercased()
                return lower.contains("macos") && (lower.contains("aarch64") || lower.contains("arm64")) && lower.hasSuffix(".tar.gz")
            }
        )
        onLog("⬇️ 正在下载官方 scrcpy \(tag)：\(assetURL)")

        let tarPath = DroidBoxPaths.tempDir.appendingPathComponent("scrcpy_\(UUID().uuidString).tar.gz")
        let extractDir = DroidBoxPaths.tempDir.appendingPathComponent("scrcpy_ext_\(UUID().uuidString)", isDirectory: true)
        defer {
            try? FileManager.default.removeItem(at: tarPath)
            try? FileManager.default.removeItem(at: extractDir)
        }

        // GitHub 下载遵循系统网络与代理配置，不传 --noproxy '*'
        let dl = await downloadFile(url: assetURL, destination: tarPath, bypassProxy: false, onLog: onLog)
        guard dl.isSuccess else {
            throw NSError(domain: "DroidBox", code: 120, userInfo: [NSLocalizedDescriptionKey: "下载 scrcpy 失败（请检查网络能否访问 GitHub）：\(dl.stderr)"])
        }

        let fm = FileManager.default
        try fm.createDirectory(at: extractDir, withIntermediateDirectories: true)
        let untar = await ShellRunner.run(
            executable: "/usr/bin/tar",
            arguments: ["-xzf", tarPath.path, "-C", extractDir.path],
            onOutput: onLog
        )
        guard untar.isSuccess else {
            throw NSError(domain: "DroidBox", code: 121, userInfo: [NSLocalizedDescriptionKey: "解压 scrcpy 失败：\(untar.stderr)"])
        }

        let items = (try? fm.contentsOfDirectory(at: extractDir, includingPropertiesForKeys: [.isDirectoryKey]))?
            .filter { !$0.lastPathComponent.hasPrefix(".") } ?? []
        let srcDir: URL
        if items.count == 1, (try? items[0].resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
            srcDir = items[0]
        } else {
            srcDir = extractDir
        }

        if fm.fileExists(atPath: DroidBoxPaths.scrcpyDir.path) {
            try fm.removeItem(at: DroidBoxPaths.scrcpyDir)
        }
        try fm.moveItem(at: srcDir, to: DroidBoxPaths.scrcpyDir)
        _ = await ShellRunner.run(executable: "/bin/chmod", arguments: ["+x", DroidBoxPaths.scrcpyBinaryPath.path])
        _ = await ShellRunner.run(executable: "/usr/bin/xattr", arguments: ["-dr", "com.apple.quarantine", DroidBoxPaths.scrcpyDir.path])
        _ = DroidBoxPaths.ensureScrcpyDisplayAppBundle()

        guard DroidBoxPaths.hasCleanDisplayEngine else {
            throw NSError(domain: "DroidBox", code: 122, userInfo: [NSLocalizedDescriptionKey: "安装校验失败：未在解压目录找到 scrcpy 或 scrcpy-server"])
        }
        onLog("✅ 纯净无侧栏显示引擎 scrcpy \(tag) 安装完成！下次启动虚拟机将自动启用无侧栏窗口")
    }

    func uninstallCleanDisplayEngine(onLog: @escaping @Sendable (String) -> Void) throws {
        if FileManager.default.fileExists(atPath: DroidBoxPaths.scrcpyDir.path) {
            try FileManager.default.removeItem(at: DroidBoxPaths.scrcpyDir)
        }
        onLog("🗑 已卸载 scrcpy 纯净显示引擎，将恢复使用原生模拟器窗口")
    }

    /// 按需从 topjohnwu/Magisk 官方 GitHub Releases 下载最新稳定版 Magisk.apk（GPLv3 按需拉取，不预捆绑进仓库）
    func downloadOfficialMagisk(onLog: @escaping @Sendable (String) -> Void) async throws -> String {
        try DroidBoxPaths.ensureDirectoriesExist()
        onLog("🔓 正在查询 topjohnwu/Magisk 最新官方 Release...")

        let (tag, assetURL) = try await fetchLatestGitHubAsset(
            repo: "topjohnwu/Magisk",
            matching: { name in
                name.hasPrefix("Magisk-") && name.hasSuffix(".apk")
            }
        )
        onLog("⬇️ 正在下载官方 Magisk \(tag)：\(assetURL)")

        let tmpApk = DroidBoxPaths.tempDir.appendingPathComponent("Magisk_\(UUID().uuidString).apk")
        defer { try? FileManager.default.removeItem(at: tmpApk) }

        let dl = await downloadFile(url: assetURL, destination: tmpApk, bypassProxy: false, onLog: onLog)
        guard dl.isSuccess else {
            throw NSError(domain: "DroidBox", code: 130, userInfo: [NSLocalizedDescriptionKey: "下载官方 Magisk 失败（请检查网络能否访问 GitHub）：\(dl.stderr)"])
        }

        let fm = FileManager.default
        if fm.fileExists(atPath: DroidBoxPaths.magiskApkPath.path) {
            try fm.removeItem(at: DroidBoxPaths.magiskApkPath)
        }
        try fm.moveItem(at: tmpApk, to: DroidBoxPaths.magiskApkPath)
        onLog("✅ 官方 Magisk \(tag) 已下载至 root_kits/Magisk.apk")
        return tag
    }

    /// 借助运行中的目标虚拟机原生 Android arm64 环境，使用官方 magiskboot 自动修补对应系统镜像的 ramdisk.img
    func patchRamdiskWithMagisk(
        for config: VMInstanceConfig,
        runningSerial: String,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        guard !config.systemImagePackage.contains("playstore") else {
            throw NSError(domain: "DroidBox", code: 131, userInfo: [NSLocalizedDescriptionKey: "Google Play 商店镜像不支持 Root，请使用纯净 AOSP 或 Google APIs 镜像"])
        }

        try DroidBoxPaths.ensureDirectoriesExist()
        let fm = FileManager.default

        if !fm.fileExists(atPath: DroidBoxPaths.magiskApkPath.path) {
            _ = try await downloadOfficialMagisk(onLog: onLog)
        }

        let parts = config.systemImagePackage.split(separator: ";").map(String.init)
        guard parts.count >= 4 else {
            throw NSError(domain: "DroidBox", code: 132, userInfo: [NSLocalizedDescriptionKey: "无法解析系统镜像路径：\(config.systemImagePackage)"])
        }
        let apiVer = parts[1].replacingOccurrences(of: "android-", with: "")
        let imgDir = DroidBoxPaths.sdkDir
            .appendingPathComponent(parts[0])
            .appendingPathComponent(parts[1])
            .appendingPathComponent(parts[2])
            .appendingPathComponent(parts[3])
        let origRamdisk = imgDir.appendingPathComponent("ramdisk.img")
        let backupRamdisk = imgDir.appendingPathComponent("ramdisk.img.droidbox_orig")

        if !fm.fileExists(atPath: backupRamdisk.path) {
            guard fm.fileExists(atPath: origRamdisk.path) else {
                throw NSError(domain: "DroidBox", code: 133, userInfo: [NSLocalizedDescriptionKey: "未找到系统镜像 ramdisk.img：\(origRamdisk.path)"])
            }
            try fm.copyItem(at: origRamdisk, to: backupRamdisk)
            onLog("💾 已安全备份原始内核镜像：ramdisk.img.droidbox_orig")
        }

        let workDir = DroidBoxPaths.tempDir.appendingPathComponent("magisk_extract_\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: workDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workDir) }

        onLog("📦 正在从官方 Magisk.apk 提取 ARM64 修补工具...")
        // 兼容提取必需组件及新版可选 libinit-ld.so
        let unzipCore = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: [
                "-q", "-o", "-j", DroidBoxPaths.magiskApkPath.path,
                "lib/arm64-v8a/libmagiskboot.so",
                "lib/arm64-v8a/libmagiskinit.so",
                "lib/arm64-v8a/libmagisk.so",
                "-d", workDir.path
            ]
        )
        guard unzipCore.isSuccess else {
            throw NSError(domain: "DroidBox", code: 134, userInfo: [NSLocalizedDescriptionKey: "提取 Magisk arm64 二进制失败：\(unzipCore.combinedOutput)"])
        }
        _ = await ShellRunner.run(
            executable: "/usr/bin/unzip",
            arguments: ["-q", "-o", "-j", DroidBoxPaths.magiskApkPath.path, "lib/arm64-v8a/libinit-ld.so", "-d", workDir.path]
        )
        let hasInitLd = fm.fileExists(atPath: workDir.appendingPathComponent("libinit-ld.so").path)

        let adb = DroidBoxPaths.adbPath.path
        onLog("🔧 正在虚拟机 \(runningSerial) 内执行官方 magiskboot 修补 Android API \(apiVer) ramdisk...")
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "root"])
        try? await Task.sleep(nanoseconds: 800_000_000)

        _ = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "shell", "rm -rf /data/local/tmp/mpatch && mkdir -p /data/local/tmp/mpatch"])
        let pushPairs: [(String, String)] = [
            (workDir.appendingPathComponent("libmagiskboot.so").path, "/data/local/tmp/mpatch/magiskboot"),
            (workDir.appendingPathComponent("libmagiskinit.so").path, "/data/local/tmp/mpatch/magiskinit"),
            (workDir.appendingPathComponent("libmagisk.so").path, "/data/local/tmp/mpatch/magisk"),
            (backupRamdisk.path, "/data/local/tmp/mpatch/ramdisk.img")
        ] + (hasInitLd ? [(workDir.appendingPathComponent("libinit-ld.so").path, "/data/local/tmp/mpatch/init-ld")] : [])

        for (localPath, remotePath) in pushPairs {
            let pRes = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "push", localPath, remotePath])
            guard pRes.isSuccess else {
                throw NSError(domain: "DroidBox", code: 135, userInfo: [NSLocalizedDescriptionKey: "推送修补文件失败：\(pRes.combinedOutput)"])
            }
        }

        let initLdCompressLine = hasInitLd ? "./magiskboot compress=xz init-ld init-ld.xz" : ":"
        var cpioCommands: [String] = [
            #""add 0750 init magiskinit""#,
            #""mkdir 0750 overlay.d""#,
            #""mkdir 0750 overlay.d/sbin""#,
            #""add 0644 overlay.d/sbin/magisk.xz magisk.xz""#
        ]
        if hasInitLd {
            cpioCommands.append(#""add 0644 overlay.d/sbin/init-ld.xz init-ld.xz""#)
        }
        cpioCommands += [
            #""patch""#,
            #""backup ramdisk.cpio.orig""#,
            #""mkdir 000 .backup""#,
            #""add 000 .backup/.magisk config""#
        ]
        let cpioCmdLine = "./magiskboot cpio ramdisk.cpio " + cpioCommands.joined(separator: " ")

        let patchScript = """
        set -e
        cd /data/local/tmp/mpatch
        chmod 755 magiskboot magiskinit magisk
        [ -f init-ld ] && chmod 755 init-ld

        PREINITDEVICE=$(./magisk --preinit-device 2>/dev/null || true)
        ./magiskboot decompress ramdisk.img ramdisk.cpio
        cp ramdisk.cpio ramdisk.cpio.orig
        ./magiskboot compress=xz magisk magisk.xz
        \(initLdCompressLine)

        cat > config << EOF
        KEEPVERITY=true
        KEEPFORCEENCRYPT=true
        RECOVERYMODE=false
        VENDORBOOT=false
        EOF
        if [ -n "$PREINITDEVICE" ]; then
          echo "PREINITDEVICE=$PREINITDEVICE" >> config
        fi

        \(cpioCmdLine)

        ./magiskboot compress=lz4_legacy ramdisk.cpio ramdisk_patched.img
        """

        let patchRes = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "shell", patchScript], onOutput: onLog)
        guard patchRes.isSuccess else {
            _ = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "shell", "rm -rf /data/local/tmp/mpatch"])
            throw NSError(domain: "DroidBox", code: 136, userInfo: [NSLocalizedDescriptionKey: "magiskboot 修补 ramdisk 失败：\(patchRes.combinedOutput)"])
        }

        let targetRamdisk = DroidBoxPaths.magiskRamdiskPath(apiVersion: apiVer)
        let pullRes = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "pull", "/data/local/tmp/mpatch/ramdisk_patched.img", targetRamdisk.path])
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "shell", "rm -rf /data/local/tmp/mpatch"])
        guard pullRes.isSuccess, fm.fileExists(atPath: targetRamdisk.path) else {
            throw NSError(domain: "DroidBox", code: 137, userInfo: [NSLocalizedDescriptionKey: "拉回修补后的 ramdisk 失败：\(pullRes.combinedOutput)"])
        }

        // 同步安装 Magisk Manager App 到该手机
        onLog("📲 正在安装 Magisk Manager App 到手机...")
        _ = await ShellRunner.run(executable: adb, arguments: ["-s", runningSerial, "install", "-r", "-g", DroidBoxPaths.magiskApkPath.path])
        onLog("✅ Magisk 内核修补完成：\(targetRamdisk.lastPathComponent)！请在硬件设置勾选「启用 Magisk Root」并重启虚拟机生效")
        return targetRamdisk
    }

    private func fetchLatestGitHubAsset(
        repo: String,
        matching predicate: (String) -> Bool
    ) async throws -> (tag: String, url: String) {
        guard let apiURL = URL(string: "https://api.github.com/repos/\(repo)/releases/latest") else {
            throw NSError(domain: "DroidBox", code: 140, userInfo: [NSLocalizedDescriptionKey: "无效仓库名：\(repo)"])
        }
        var req = URLRequest(url: apiURL)
        req.timeoutInterval = 15
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("DroidBox/1.3", forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (resp as? HTTPURLResponse)?.statusCode ?? -1
            throw NSError(domain: "DroidBox", code: 141, userInfo: [NSLocalizedDescriptionKey: "请求 GitHub API (\(repo)) 失败：HTTP \(code)"])
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = json["tag_name"] as? String,
              let assets = json["assets"] as? [[String: Any]] else {
            throw NSError(domain: "DroidBox", code: 142, userInfo: [NSLocalizedDescriptionKey: "解析 \(repo) Release 列表失败"])
        }
        for item in assets {
            if let name = item["name"] as? String,
               let url = item["browser_download_url"] as? String,
               predicate(name) {
                return (tag, url)
            }
        }
        throw NSError(domain: "DroidBox", code: 143, userInfo: [NSLocalizedDescriptionKey: "在 \(repo) \(tag) 中未找到匹配的 ARM64 发布包"])
    }
}
