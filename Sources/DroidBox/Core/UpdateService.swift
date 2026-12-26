import Foundation
import AppKit
import CryptoKit

/// GitHub Release 资产信息
struct ReleaseAssetInfo: Equatable, Sendable {
    let name: String
    let downloadURL: URL
    let sizeBytes: Int64
}

/// 解析后的最新 Release 版本信息
struct AppReleaseInfo: Equatable, Sendable {
    let tagName: String
    let version: String
    let title: String
    let releaseNotes: String
    let htmlURL: URL
    let publishedAt: String
    let zipAsset: ReleaseAssetInfo?
    let sha256Asset: ReleaseAssetInfo?
    let inlineSHA256: String?
}

/// 自动检查更新与一键升级状态
enum UpdateCheckState: Equatable {
    case idle
    case checking
    case upToDate(currentVersion: String)
    case updateAvailable(AppReleaseInfo)
    case downloading(progress: Double, stage: String)
    case failed(String)
}

/// 基于 GitHub Releases 的零服务器自动检查更新与一键升级服务（含 SHA256 校验与原子替换回滚）
@MainActor
final class UpdateService: ObservableObject {
    @Published var state: UpdateCheckState = .idle
    @Published var availableRelease: AppReleaseInfo?
    @Published var showUpdateSheet: Bool = false
    @Published var bannerDismissed: Bool = false

    private let skippedVersionKey = "droidbox.updater.skippedVersion"

    var currentVersion: String {
        (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.3.0"
    }

    var shouldShowBanner: Bool {
        guard let rel = availableRelease, !bannerDismissed else { return false }
        let skipped = UserDefaults.standard.string(forKey: skippedVersionKey)
        return skipped != rel.version
    }

    /// 启动时静默检查（失败或无网络时不打扰用户）
    func checkForUpdatesInBackground(onLog: @escaping @Sendable (String) -> Void) {
        Task {
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await checkForUpdates(userInitiated: false, onLog: onLog)
        }
    }

    /// 检查 GitHub Releases 最新版本
    func checkForUpdates(userInitiated: Bool, onLog: @escaping @Sendable (String) -> Void) async {
        guard let apiURL = buildLatestReleaseAPIURL() else {
            if userInitiated {
                state = .failed("未配置有效的 GitHub 仓库地址")
                showUpdateSheet = true
            }
            return
        }

        if userInitiated {
            state = .checking
            showUpdateSheet = true
        }

        do {
            var req = URLRequest(url: apiURL)
            req.timeoutInterval = 12
            req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
            req.setValue("DroidBox/\(currentVersion)", forHTTPHeaderField: "User-Agent")

            let (data, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else {
                throw NSError(domain: "DroidBoxUpdater", code: 601, userInfo: [NSLocalizedDescriptionKey: "无法解析服务器响应"])
            }
            if http.statusCode == 404 {
                if userInitiated {
                    state = .upToDate(currentVersion: currentVersion)
                }
                return
            }
            guard (200...299).contains(http.statusCode) else {
                throw NSError(domain: "DroidBoxUpdater", code: http.statusCode, userInfo: [
                    NSLocalizedDescriptionKey: "GitHub API 返回 HTTP \(http.statusCode)（可稍后再试或直接访问 Releases 页面）"
                ])
            }

            let release = try Self.parseReleaseJSON(data)
            if Self.compareSemanticVersions(release.version, currentVersion) > 0 {
                availableRelease = release
                bannerDismissed = false
                state = .updateAvailable(release)
                onLog("🆕 检测到 DroidBox 新版本：v\(release.version)（当前 v\(currentVersion)）")
            } else {
                availableRelease = nil
                state = .upToDate(currentVersion: currentVersion)
                if userInitiated {
                    onLog("✅ 当前已是最新版本：v\(currentVersion)")
                }
            }
        } catch {
            if userInitiated {
                state = .failed("检查更新失败：\(error.localizedDescription)")
                onLog("⚠️ 检查更新失败：\(error.localizedDescription)")
            }
        }
    }

    func skipVersion(_ version: String) {
        UserDefaults.standard.set(version, forKey: skippedVersionKey)
        bannerDismissed = true
        showUpdateSheet = false
    }

    /// 一键下载最新 Release .zip → 校验 SHA256 → 解压 → 原子替换 .app 并自动重启
    func downloadAndInstallUpdate(
        _ release: AppReleaseInfo,
        runningVMCount: Int,
        onLog: @escaping @Sendable (String) -> Void
    ) async {
        if runningVMCount > 0 {
            state = .failed("当前仍有 \(runningVMCount) 台虚拟机正在运行，请先关闭虚拟机后再执行一键更新，避免数据丢失。")
            return
        }

        guard let zipAsset = release.zipAsset else {
            NSWorkspace.shared.open(release.htmlURL)
            return
        }

        guard let targetAppURL = resolveInstallableAppBundleURL() else {
            state = .failed("当前 DroidBox 不在可写的应用目录（例如仍在只读镜像卷中运行），请先将其拖入「应用程序」目录后再试，或前往 GitHub 手动下载。")
            return
        }

        do {
            try DroidBoxPaths.ensureDirectoriesExist()
            let updateRoot = DroidBoxPaths.tempDir.appendingPathComponent("self_update_\(UUID().uuidString)", isDirectory: true)
            try FileManager.default.createDirectory(at: updateRoot, withIntermediateDirectories: true)

            let zipFile = updateRoot.appendingPathComponent(zipAsset.name)
            state = .downloading(progress: 0.08, stage: "正在下载 \(zipAsset.name)...")
            onLog("⬇️ 开始下载 DroidBox v\(release.version)：\(zipAsset.downloadURL.absoluteString)")

            try await downloadFileWithProgress(from: zipAsset.downloadURL, to: zipFile, expectedBytes: zipAsset.sizeBytes)

            // 1. SHA256 完整性校验（若 Release 提供 .sha256 文件或正文内含对应 SHA256）
            state = .downloading(progress: 0.82, stage: "正在校验安装包完整性 (SHA256)...")
            var expectedSHA = release.inlineSHA256
            if expectedSHA == nil, let shaAsset = release.sha256Asset {
                if let (shaData, _) = try? await URLSession.shared.data(from: shaAsset.downloadURL),
                   let shaText = String(data: shaData, encoding: .utf8) {
                    expectedSHA = Self.extractSHA256Hex(from: shaText)
                }
            }
            if let expectedSHA, !expectedSHA.isEmpty {
                let actualSHA = try Self.computeFileSHA256(url: zipFile)
                guard actualSHA.lowercased() == expectedSHA.lowercased() else {
                    try? FileManager.default.removeItem(at: updateRoot)
                    throw NSError(domain: "DroidBoxUpdater", code: 602, userInfo: [
                        NSLocalizedDescriptionKey: "安装包 SHA256 校验不一致，已中止更新以确保安全。"
                    ])
                }
                onLog("🔐 安装包 SHA256 校验通过：\(actualSHA.prefix(16))...")
            }

            // 2. 使用 macOS 原生 ditto 解压并定位 .app
            state = .downloading(progress: 0.90, stage: "正在解压新版本应用包...")
            let extractDir = updateRoot.appendingPathComponent("extracted", isDirectory: true)
            try FileManager.default.createDirectory(at: extractDir, withIntermediateDirectories: true)
            let unzipRes = await ShellRunner.run(
                executable: "/usr/bin/ditto",
                arguments: ["-xk", zipFile.path, extractDir.path]
            )
            guard unzipRes.isSuccess else {
                throw NSError(domain: "DroidBoxUpdater", code: 603, userInfo: [
                    NSLocalizedDescriptionKey: "解压更新包失败：\(unzipRes.stderr)"
                ])
            }

            guard let newAppURL = findAppBundle(in: extractDir) else {
                throw NSError(domain: "DroidBoxUpdater", code: 604, userInfo: [
                    NSLocalizedDescriptionKey: "更新包内未找到有效的 DroidBox.app"
                ])
            }

            // 3. 启动独立脱离式原子替换脚本，并强制退出当前进程以完成重启升级
            // 注意：macOS 上窗口挂着 SwiftUI 模态 .sheet 时调用 NSApp.terminate(nil) 会被 AppKit 静默拦截，
            // 前面已校验 runningVMCount == 0，直接关闭 sheet 后 exit(0) 可确保立即让出进程完成热替换重启
            state = .downloading(progress: 0.98, stage: "正在替换并重启到 v\(release.version)...")
            onLog("🚀 准备原子替换 \(targetAppURL.path) 并重启到 v\(release.version)...")
            try launchDetachedReplaceAndRestartScript(
                oldPID: ProcessInfo.processInfo.processIdentifier,
                newAppURL: newAppURL,
                targetAppURL: targetAppURL,
                cleanupRoot: updateRoot
            )

            showUpdateSheet = false
            try? await Task.sleep(nanoseconds: 200_000_000)
            Foundation.exit(0)
        } catch {
            state = .failed("自动更新失败：\(error.localizedDescription)")
            onLog("❌ 自动更新失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 内部工具方法（供测试与内部复用）

    func buildLatestReleaseAPIURL() -> URL? {
        guard let slug = Self.extractRepoSlug(from: FeedbackService.configuredGitHubRepoURL) else {
            return nil
        }
        return URL(string: "https://api.github.com/repos/\(slug)/releases/latest")
    }

    static func extractRepoSlug(from repoURL: String) -> String? {
        let normalized = FeedbackService.normalizeRepoURL(repoURL)
        guard let url = URL(string: normalized),
              let host = url.host?.lowercased(),
              host == "github.com" else {
            return nil
        }
        let comps = url.pathComponents.filter { $0 != "/" && !$0.isEmpty }
        guard comps.count >= 2 else { return nil }
        return "\(comps[0])/\(comps[1])"
    }

    static func parseReleaseJSON(_ data: Data) throws -> AppReleaseInfo {
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw NSError(domain: "DroidBoxUpdater", code: 610, userInfo: [NSLocalizedDescriptionKey: "Release JSON 格式无效"])
        }
        let tagName = (json["tag_name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let version = normalizeVersion(tagName)
        guard !version.isEmpty else {
            throw NSError(domain: "DroidBoxUpdater", code: 611, userInfo: [NSLocalizedDescriptionKey: "未找到 Release 版本号"])
        }

        let title = (json["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let notes = (json["body"] as? String) ?? ""
        let htmlStr = (json["html_url"] as? String) ?? "\(FeedbackService.configuredGitHubRepoURL)/releases"
        let htmlURL = URL(string: htmlStr) ?? URL(string: "https://github.com")!
        let publishedAt = (json["published_at"] as? String) ?? ""

        var assets: [ReleaseAssetInfo] = []
        if let rawAssets = json["assets"] as? [[String: Any]] {
            for item in rawAssets {
                if let name = item["name"] as? String,
                   let dlStr = item["browser_download_url"] as? String,
                   let dlURL = URL(string: dlStr) {
                    let size = (item["size"] as? NSNumber)?.int64Value ?? 0
                    assets.append(ReleaseAssetInfo(name: name, downloadURL: dlURL, sizeBytes: size))
                }
            }
        }

        let zipAsset = assets.first(where: { $0.name.lowercased().hasSuffix(".zip") && $0.name.lowercased().contains("arm64") })
            ?? assets.first(where: { $0.name.lowercased().hasSuffix(".zip") })
        let shaAsset = assets.first(where: { $0.name.lowercased().hasSuffix(".sha256") || $0.name.lowercased().contains("sha256") })
        let inlineSHA = extractSHA256Hex(from: notes)

        return AppReleaseInfo(
            tagName: tagName,
            version: version,
            title: (title?.isEmpty == false ? title! : "DroidBox \(tagName)"),
            releaseNotes: notes.trimmingCharacters(in: .whitespacesAndNewlines),
            htmlURL: htmlURL,
            publishedAt: publishedAt,
            zipAsset: zipAsset,
            sha256Asset: shaAsset,
            inlineSHA256: inlineSHA
        )
    }

    static func normalizeVersion(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.lowercased().hasPrefix("v") {
            s.removeFirst()
        }
        // 去除预发布后缀前的主版本比较片段（保留数字与点）
        if let dash = s.firstIndex(of: "-") {
            s = String(s[..<dash])
        }
        return s
    }

    /// 语义版本比较：lhs > rhs 返回 1，相等返回 0，lhs < rhs 返回 -1
    static func compareSemanticVersions(_ lhs: String, _ rhs: String) -> Int {
        let a = normalizeVersion(lhs).split(separator: ".").map { Int($0) ?? 0 }
        let b = normalizeVersion(rhs).split(separator: ".").map { Int($0) ?? 0 }
        let maxLen = max(a.count, b.count)
        for i in 0..<maxLen {
            let va = i < a.count ? a[i] : 0
            let vb = i < b.count ? b[i] : 0
            if va != vb { return va > vb ? 1 : -1 }
        }
        return 0
    }

    static func extractSHA256Hex(from text: String) -> String? {
        let pattern = #"\b([a-fA-F0-9]{64})\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        guard let match = regex.firstMatch(in: text, range: range),
              let r = Range(match.range(at: 1), in: text) else {
            return nil
        }
        return String(text[r]).lowercased()
    }

    static func computeFileSHA256(url: URL) throws -> String {
        let data = try Data(contentsOf: url, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data)
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func resolveInstallableAppBundleURL() -> URL? {
        let fm = FileManager.default
        let currentURL = Bundle.main.bundleURL
        if currentURL.pathExtension == "app" {
            let parent = currentURL.deletingLastPathComponent()
            if fm.isWritableFile(atPath: parent.path) && !currentURL.path.hasPrefix("/Volumes/") {
                return currentURL
            }
        }
        let defaultApps = URL(fileURLWithPath: "/Applications/DroidBox.app")
        if fm.isWritableFile(atPath: "/Applications") {
            return defaultApps
        }
        return nil
    }

    private func findAppBundle(in directory: URL) -> URL? {
        let fm = FileManager.default
        let direct = directory.appendingPathComponent("DroidBox.app")
        if fm.isExecutableFile(atPath: direct.appendingPathComponent("Contents/MacOS/DroidBox").path) {
            return direct
        }
        if let enumerator = fm.enumerator(at: directory, includingPropertiesForKeys: nil) {
            while let url = enumerator.nextObject() as? URL {
                if url.pathExtension == "app",
                   fm.isExecutableFile(atPath: url.appendingPathComponent("Contents/MacOS/DroidBox").path) {
                    return url
                }
            }
        }
        return nil
    }

    private func downloadFileWithProgress(from url: URL, to destination: URL, expectedBytes: Int64) async throws {
        var req = URLRequest(url: url)
        req.timeoutInterval = 120
        req.setValue("DroidBox/\(currentVersion)", forHTTPHeaderField: "User-Agent")

        let (asyncBytes, resp) = try await URLSession.shared.bytes(for: req)
        guard let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            throw NSError(domain: "DroidBoxUpdater", code: 605, userInfo: [NSLocalizedDescriptionKey: "下载安装包返回异常状态"])
        }

        let total = expectedBytes > 0 ? expectedBytes : max(resp.expectedContentLength, 1)
        FileManager.default.createFile(atPath: destination.path, contents: nil)
        let handle = try FileHandle(forWritingTo: destination)
        defer { try? handle.close() }

        var buffer = Data()
        buffer.reserveCapacity(65536)
        var received: Int64 = 0
        var lastUIUpdate = Date()

        for try await byte in asyncBytes {
            buffer.append(byte)
            received += 1
            if buffer.count >= 65536 {
                handle.write(buffer)
                buffer.removeAll(keepingCapacity: true)
                if Date().timeIntervalSince(lastUIUpdate) > 0.12 {
                    let frac = min(0.80, 0.08 + 0.72 * (Double(received) / Double(total)))
                    let mbDone = String(format: "%.1f", Double(received) / 1_048_576.0)
                    let mbTotal = String(format: "%.1f", Double(total) / 1_048_576.0)
                    state = .downloading(progress: frac, stage: "正在下载更新包：\(mbDone) MB / \(mbTotal) MB")
                    lastUIUpdate = Date()
                }
            }
        }
        if !buffer.isEmpty {
            handle.write(buffer)
        }
    }

    private func launchDetachedReplaceAndRestartScript(
        oldPID: Int32,
        newAppURL: URL,
        targetAppURL: URL,
        cleanupRoot: URL
    ) throws {
        let scriptURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("droidbox_self_update_\(UUID().uuidString).sh")
        let script = """
        #!/bin/zsh
        set -u
        OLD_PID="\(oldPID)"
        NEW_APP=\(shellQuote(newAppURL.path))
        TARGET_APP=\(shellQuote(targetAppURL.path))
        BACKUP_APP="${TARGET_APP}.bak_$$"
        CLEANUP_ROOT=\(shellQuote(cleanupRoot.path))

        # 等待旧进程退出（最多 3 秒），若仍未退出则主动终止确保后续 open 启动的是全新进程
        for i in $(seq 1 15); do
          if ! kill -0 "$OLD_PID" 2>/dev/null; then
            break
          fi
          sleep 0.2
        done
        if kill -0 "$OLD_PID" 2>/dev/null; then
          kill -TERM "$OLD_PID" 2>/dev/null || true
          sleep 0.6
          kill -KILL "$OLD_PID" 2>/dev/null || true
          sleep 0.3
        fi

        # 原子替换并保留回滚保险
        if [ -d "$TARGET_APP" ]; then
          mv "$TARGET_APP" "$BACKUP_APP" || exit 1
        fi

        if mv "$NEW_APP" "$TARGET_APP"; then
          xattr -dr com.apple.quarantine "$TARGET_APP" 2>/dev/null || true
          rm -rf "$BACKUP_APP" "$CLEANUP_ROOT"
          open -n "$TARGET_APP"
        else
          # 失败自动回滚
          if [ -d "$BACKUP_APP" ] && [ ! -d "$TARGET_APP" ]; then
            mv "$BACKUP_APP" "$TARGET_APP"
          fi
          open "$TARGET_APP" 2>/dev/null || true
        fi
        rm -f "$0"
        """
        try script.write(to: scriptURL, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: scriptURL.path)

        let launcher = Process()
        launcher.executableURL = URL(fileURLWithPath: "/usr/bin/nohup")
        launcher.arguments = ["/bin/zsh", scriptURL.path]
        launcher.standardInput = FileHandle.nullDevice
        launcher.standardOutput = FileHandle.nullDevice
        launcher.standardError = FileHandle.nullDevice
        try launcher.run()
    }

    private func shellQuote(_ s: String) -> String {
        "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
