import Foundation
import AppKit

/// 问题反馈分类
enum FeedbackCategory: String, CaseIterable, Identifiable {
    case bug = "功能异常 / Bug"
    case vmBoot = "虚拟机启动或崩溃"
    case networkTraffic = "网络 / 代理 / 抓包问题"
    case displayInput = "画面显示 / 键鼠映射"
    case featureRequest = "功能建议 / 体验优化"

    var id: String { rawValue }

    var githubLabel: String {
        switch self {
        case .bug: return "bug"
        case .vmBoot: return "vm-boot"
        case .networkTraffic: return "network"
        case .displayInput: return "ui-input"
        case .featureRequest: return "enhancement"
        }
    }

    var titlePrefix: String {
        switch self {
        case .bug: return "[Bug]"
        case .vmBoot: return "[VM]"
        case .networkTraffic: return "[Network]"
        case .displayInput: return "[Display]"
        case .featureRequest: return "[Feature]"
        }
    }
}

/// 打包完成后的诊断包结果
struct DiagnosticBundleResult {
    let zipURL: URL
    let reportMarkdown: String
    let fileSizeBytes: Int64
    let includedFiles: [String]
}

/// 负责问题反馈时的环境信息采集、敏感信息脱敏、诊断日志 ZIP 打包与 GitHub Issue 链接构建
enum FeedbackService {

    /// 内置开源仓库兜底地址（同时会优先读取用户自定义配置与 Info.plist 中的 DroidBoxGitHubRepo）
    static let defaultGitHubRepoURL = "https://github.com/guoy600011/DroidBox"

    /// 默认 GitHub 仓库（优先读取 UserDefaults，其次 Info.plist 中的 DroidBoxGitHubRepo，最后回退内置默认地址）
    static var configuredGitHubRepoURL: String {
        if let custom = UserDefaults.standard.string(forKey: "droidbox.feedback.githubRepo")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !custom.isEmpty {
            return normalizeRepoURL(custom)
        }
        if let plistRepo = Bundle.main.object(forInfoDictionaryKey: "DroidBoxGitHubRepo") as? String {
            let trimmed = plistRepo.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                return normalizeRepoURL(trimmed)
            }
        }
        return defaultGitHubRepoURL
    }

    static func saveCustomGitHubRepoURL(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            UserDefaults.standard.removeObject(forKey: "droidbox.feedback.githubRepo")
        } else {
            UserDefaults.standard.set(normalizeRepoURL(trimmed), forKey: "droidbox.feedback.githubRepo")
        }
    }

    static func normalizeRepoURL(_ raw: String) -> String {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasSuffix(".git") {
            s = String(s.dropLast(4))
        }
        while s.hasSuffix("/") {
            s.removeLast()
        }
        if !s.isEmpty && !s.hasPrefix("http://") && !s.hasPrefix("https://") {
            // 允许用户简写 owner/repo
            if s.contains("/") && !s.contains(" ") {
                s = "https://github.com/\(s)"
            }
        }
        return s
    }

    // MARK: - 脱敏处理

    /// 自动脱敏本机家目录路径、用户名、Token 及 URL 内嵌账号密码
    static func sanitize(_ text: String) -> String {
        var out = text
        let homePath = FileManager.default.homeDirectoryForCurrentUser.path
        let userName = NSUserName()

        if !homePath.isEmpty {
            out = out.replacingOccurrences(of: homePath, with: "~")
        }
        if !userName.isEmpty && userName.count >= 3 {
            out = out.replacingOccurrences(of: "/Users/\(userName)", with: "~")
            out = out.replacingOccurrences(of: "android-\(userName)", with: "android-<user>")
        }

        let patterns: [(String, String)] = [
            // URL 内嵌认证信息 http://user:pass@host
            (#"(https?://)([^/\s:@]+):([^/\s@]+)@"#, "$1<redacted>:<redacted>@"),
            // Emulator console auth token
            (#"(?i)\bauth\s+[A-Za-z0-9+/=_\-]{8,}"#, "auth <redacted>"),
            // GitHub / Bearer / 常见密钥样式
            (#"\b(ghp|gho|ghu|ghs|ghr)_[A-Za-z0-9]{20,}\b"#, "<redacted_github_token>"),
            (#"\bgithub_pat_[A-Za-z0-9_]{20,}\b"#, "<redacted_github_token>"),
            (#"(?i)(authorization\s*[:=]\s*bearer\s+)[^\s\"']+"#, "$1<redacted>"),
            (#"(?i)(ANTIGRAVITY_CSRF_TOKEN=)[^\s]+"#, "$1<redacted>")
        ]
        for (pattern, replacement) in patterns {
            if let regex = try? NSRegularExpression(pattern: pattern) {
                let range = NSRange(out.startIndex..<out.endIndex, in: out)
                out = regex.stringByReplacingMatches(in: out, range: range, withTemplate: replacement)
            }
        }
        return out
    }

    // MARK: - 系统与运行环境摘要

    @MainActor
    static func buildEnvironmentSummary(store: AppStore) -> String {
        let info = Bundle.main.infoDictionary
        let appVer = (info?["CFBundleShortVersionString"] as? String) ?? "1.0.0"
        let buildNum = (info?["CFBundleVersion"] as? String) ?? "1"
        let osVer = ProcessInfo.processInfo.operatingSystemVersionString
        let cpuCount = ProcessInfo.processInfo.processorCount
        let memGB = String(format: "%.1f GB", Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824.0)

        var arch = "arm64"
        var sysinfo = utsname()
        if uname(&sysinfo) == 0 {
            let machineMirror = Mirror(reflecting: sysinfo.machine)
            let decoded = machineMirror.children.reduce("") { acc, elem in
                guard let val = elem.value as? Int8, val != 0 else { return acc }
                return acc + String(UnicodeScalar(UInt8(val)))
            }
            if !decoded.isEmpty { arch = decoded }
        }

        let tc = store.toolchainStatus
        let installedImages = tc.installedImages.sorted()
        var lines: [String] = [
            "- **DroidBox 版本**：`v\(appVer) (\(buildNum))`",
            "- **macOS 系统**：`\(osVer)` (`\(arch)`, \(cpuCount) 核, \(memGB) RAM)",
            "- **工具链状态**：JDK=\(tc.hasJDK ? "✅" : "❌"), cmdline-tools=\(tc.hasCmdlineTools ? "✅" : "❌"), ADB=\(tc.hasPlatformTools ? "✅" : "❌"), Emulator=\(tc.hasEmulator ? "✅" : "❌"), scrcpy=\(DroidBoxPaths.hasCleanDisplayEngine ? "✅" : "❌")",
            "- **已装系统镜像**：\(installedImages.isEmpty ? "无" : installedImages.map { "`\($0)`" }.joined(separator: ", "))",
            "- **虚拟机实例数**：\(store.instances.count) 台"
        ]

        for inst in store.instances {
            let st = store.runtimeStates[inst.id] ?? .stopped
            lines.append("  - `\(inst.androidVersionLabel)` | \(inst.cpuCores)C/\(inst.ramMB)MB | \(inst.customWidth)x\(inst.customHeight)@\(inst.customDPI)dpi | Magisk=\(inst.enableMagiskRoot ? "开" : "关") | 运营商=\(inst.carrierPreset.numericCode) | 状态=\(st.statusLabel)")
        }

        return sanitize(lines.joined(separator: "\n"))
    }

    /// 组装完整的 Markdown 反馈报告（用于预览、剪贴板、Issue 正文及 ZIP 内的 report.md）
    @MainActor
    static func buildMarkdownReport(
        category: FeedbackCategory,
        title: String,
        description: String,
        store: AppStore,
        includeAppLogs: Bool,
        includeTrafficSummary: Bool,
        attachedBundleName: String? = nil
    ) -> String {
        let trimmedDesc = description.trimmingCharacters(in: .whitespacesAndNewlines)
        var sections: [String] = []
        sections.append("## 问题类型\n\(category.rawValue)")
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            sections.append("## 问题摘要\n\(title.trimmingCharacters(in: .whitespacesAndNewlines))")
        }
        sections.append("## 问题描述与复现步骤\n\(trimmedDesc.isEmpty ? "（请补充具体操作步骤与预期结果）" : trimmedDesc)")
        sections.append("## 环境信息（已自动脱敏）\n\(buildEnvironmentSummary(store: store))")

        if let attachedBundleName {
            sections.append("## 诊断日志包\n> 已生成脱敏诊断包 `\(attachedBundleName)`，请将 Finder 中高亮的该 `.zip` 文件直接拖入此处完成上传。")
        }

        if includeAppLogs, !store.logs.isEmpty {
            let recentLogs = store.logs.suffix(60).joined(separator: "\n")
            sections.append("<details>\n<summary>最近运行日志（末尾 \(min(60, store.logs.count)) 行，完整日志见诊断包）</summary>\n\n```text\n\(sanitize(recentLogs))\n```\n\n</details>")
        }

        if includeTrafficSummary, !store.trafficInspector.entries.isEmpty {
            let report = sanitize(store.trafficInspector.generateDiagnosticReport())
            sections.append("<details>\n<summary>流量诊断摘要（已脱敏）</summary>\n\n```text\n\(report)\n```\n\n</details>")
        }

        return sanitize(sections.joined(separator: "\n\n"))
    }

    // MARK: - 采集 ADB 与外部日志并打包 ZIP

    /// 生成标准脱敏诊断 ZIP 包并输出到用户桌面（失败时回退到临时目录）
    @MainActor
    static func exportDiagnosticBundle(
        category: FeedbackCategory,
        title: String,
        description: String,
        store: AppStore,
        includeAppLogs: Bool,
        includeADBLogs: Bool,
        includeTrafficSummary: Bool,
        extraAttachments: [URL]
    ) async throws -> DiagnosticBundleResult {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        let zipName = "DroidBox-Feedback-\(stamp).zip"

        let envSummary = buildEnvironmentSummary(store: store)
        let appLogsSnapshot = store.logs
        let trafficSummary: String? = (includeTrafficSummary && !store.trafficInspector.entries.isEmpty)
            ? sanitize(store.trafficInspector.generateDiagnosticReport())
            : nil
        let runningSerials = store.runtimeStates.values.compactMap { $0.serial }

        let reportMarkdown = buildMarkdownReport(
            category: category,
            title: title,
            description: description,
            store: store,
            includeAppLogs: includeAppLogs,
            includeTrafficSummary: includeTrafficSummary,
            attachedBundleName: zipName
        )

        let adbPath = DroidBoxPaths.adbPath.path
        let hasAdb = FileManager.default.isExecutableFile(atPath: adbPath)

        return try await Task.detached(priority: .userInitiated) {
            let fm = FileManager.default
            let stagingRoot = fm.temporaryDirectory.appendingPathComponent("DroidBoxFeedback_\(UUID().uuidString)", isDirectory: true)
            let bundleDir = stagingRoot.appendingPathComponent("DroidBox-Feedback-\(stamp)", isDirectory: true)
            try fm.createDirectory(at: bundleDir, withIntermediateDirectories: true)
            defer { try? fm.removeItem(at: stagingRoot) }

            var includedFiles: [String] = []

            // 1. 反馈主报告 Markdown
            let reportFile = bundleDir.appendingPathComponent("feedback_report.md")
            try reportMarkdown.write(to: reportFile, atomically: true, encoding: .utf8)
            includedFiles.append("feedback_report.md")

            // 2. 系统与环境摘要
            let envFile = bundleDir.appendingPathComponent("environment.txt")
            try envSummary.write(to: envFile, atomically: true, encoding: .utf8)
            includedFiles.append("environment.txt")

            // 3. DroidBox 全量运行日志
            if includeAppLogs {
                let rawLog = appLogsSnapshot.isEmpty
                    ? "(当前会话尚无运行日志)"
                    : appLogsSnapshot.joined(separator: "\n")
                let logFile = bundleDir.appendingPathComponent("droidbox_app.log")
                try sanitize(rawLog).write(to: logFile, atomically: true, encoding: .utf8)
                includedFiles.append("droidbox_app.log")

                // 若存在 /tmp/droidbox_*.log 辅日志也一并脱敏收集末尾 200 行
                if let tmpItems = try? fm.contentsOfDirectory(atPath: "/tmp") {
                    for name in tmpItems where name.hasPrefix("droidbox_") && name.hasSuffix(".log") {
                        let path = "/tmp/\(name)"
                        if let content = try? String(contentsOfFile: path, encoding: .utf8), !content.isEmpty {
                            let tail = content.components(separatedBy: .newlines).suffix(200).joined(separator: "\n")
                            let dst = bundleDir.appendingPathComponent(name)
                            try? sanitize(tail).write(to: dst, atomically: true, encoding: .utf8)
                            includedFiles.append(name)
                        }
                    }
                }
            }

            // 4. ADB 设备与运行中实例 logcat（带超时保护，绝不卡死）
            if includeADBLogs && hasAdb {
                var adbReport: [String] = []
                let devicesOut = runQuickCommand(executable: adbPath, arguments: ["devices", "-l"], timeoutSeconds: 4.0)
                adbReport.append("=== adb devices -l ===\n\(devicesOut)")

                for serial in runningSerials {
                    let props = runQuickCommand(
                        executable: adbPath,
                        arguments: ["-s", serial, "shell", "getprop ro.build.version.release; getprop ro.build.version.sdk; getprop ro.product.manufacturer; getprop ro.product.model; getprop gsm.sim.operator.alpha; wm size; wm density"],
                        timeoutSeconds: 4.0
                    )
                    adbReport.append("=== \(serial) props ===\n\(props)")

                    let logcat = runQuickCommand(
                        executable: adbPath,
                        arguments: ["-s", serial, "logcat", "-d", "-t", "400", "-v", "time"],
                        timeoutSeconds: 5.0
                    )
                    let logcatFile = bundleDir.appendingPathComponent("logcat_\(serial).log")
                    try? sanitize(logcat).write(to: logcatFile, atomically: true, encoding: .utf8)
                    includedFiles.append("logcat_\(serial).log")
                }

                // 采集本机 adb server 日志末尾片段（若有）
                let tmpDir = fm.temporaryDirectory.path
                if let tmpFiles = try? fm.contentsOfDirectory(atPath: tmpDir) {
                    if let adbLogName = tmpFiles.first(where: { $0.hasPrefix("adb.") && $0.hasSuffix(".log") }) {
                        let fullPath = (tmpDir as NSString).appendingPathComponent(adbLogName)
                        if let content = try? String(contentsOfFile: fullPath, encoding: .utf8) {
                            let tail = content.components(separatedBy: .newlines).suffix(120).joined(separator: "\n")
                            adbReport.append("=== \(adbLogName) (tail) ===\n\(tail)")
                        }
                    }
                }

                let adbFile = bundleDir.appendingPathComponent("adb_diagnostics.txt")
                try sanitize(adbReport.joined(separator: "\n\n")).write(to: adbFile, atomically: true, encoding: .utf8)
                includedFiles.append("adb_diagnostics.txt")
            }

            // 5. 抓包摘要（仅在用户主动勾选时写入）
            if let trafficSummary {
                let tFile = bundleDir.appendingPathComponent("traffic_summary.txt")
                try trafficSummary.write(to: tFile, atomically: true, encoding: .utf8)
                includedFiles.append("traffic_summary.txt")
            }

            // 6. 用户手动附加的截图或日志文件（单个上限 20MB，避免打爆附件体积）
            if !extraAttachments.isEmpty {
                let attachDir = bundleDir.appendingPathComponent("attachments", isDirectory: true)
                try fm.createDirectory(at: attachDir, withIntermediateDirectories: true)
                for src in extraAttachments {
                    guard fm.fileExists(atPath: src.path) else { continue }
                    let attrs = try? fm.attributesOfItem(atPath: src.path)
                    let size = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
                    if size > 20 * 1024 * 1024 { continue }

                    var targetName = src.lastPathComponent
                    var dst = attachDir.appendingPathComponent(targetName)
                    var counter = 1
                    while fm.fileExists(atPath: dst.path) {
                        let base = src.deletingPathExtension().lastPathComponent
                        let ext = src.pathExtension
                        targetName = ext.isEmpty ? "\(base)_\(counter)" : "\(base)_\(counter).\(ext)"
                        dst = attachDir.appendingPathComponent(targetName)
                        counter += 1
                    }
                    try? fm.copyItem(at: src, to: dst)
                    includedFiles.append("attachments/\(targetName)")
                }
            }

            // 7. 压缩为标准 .zip（优先放到桌面，否则放入 DroidBox tmp 目录）
            let desktopURL = fm.urls(for: .desktopDirectory, in: .userDomainMask).first ?? DroidBoxPaths.tempDir
            let outputDir = fm.isWritableFile(atPath: desktopURL.path) ? desktopURL : DroidBoxPaths.tempDir
            let zipURL = outputDir.appendingPathComponent(zipName)
            try? fm.removeItem(at: zipURL)

            let zipProc = Process()
            zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
            zipProc.currentDirectoryURL = stagingRoot
            zipProc.arguments = ["-r", "-q", zipURL.path, bundleDir.lastPathComponent]
            let errPipe = Pipe()
            zipProc.standardError = errPipe
            try zipProc.run()
            zipProc.waitUntilExit()

            guard zipProc.terminationStatus == 0, fm.fileExists(atPath: zipURL.path) else {
                let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
                let errMsg = String(data: errData, encoding: .utf8) ?? "未知压缩错误"
                throw NSError(domain: "DroidBoxFeedback", code: 501, userInfo: [
                    NSLocalizedDescriptionKey: "打包诊断 ZIP 失败：\(errMsg)"
                ])
            }

            let attrs = try? fm.attributesOfItem(atPath: zipURL.path)
            let zipSize = (attrs?[.size] as? NSNumber)?.int64Value ?? 0

            return DiagnosticBundleResult(
                zipURL: zipURL,
                reportMarkdown: reportMarkdown,
                fileSizeBytes: zipSize,
                includedFiles: includedFiles
            )
        }.value
    }

    /// 构建预填标题、标签与脱敏正文的 GitHub Issue URL（URL 过长时自动截断并提示从剪贴板粘贴完整正文）
    static func buildGitHubIssueURL(
        repoURL: String,
        category: FeedbackCategory,
        title: String,
        markdownBody: String
    ) -> URL? {
        let cleanRepo = normalizeRepoURL(repoURL)
        guard !cleanRepo.isEmpty, cleanRepo.hasPrefix("https://") || cleanRepo.hasPrefix("http://") else {
            return nil
        }

        let issueTitle: String
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedTitle.isEmpty {
            issueTitle = "\(category.titlePrefix) 问题反馈"
        } else if trimmedTitle.hasPrefix("[") {
            issueTitle = trimmedTitle
        } else {
            issueTitle = "\(category.titlePrefix) \(trimmedTitle)"
        }

        // GitHub URL 长度受限于浏览器与服务端约 8KB，超长正文自动精简并由调用方把完整正文复制到剪贴板
        var bodyForURL = markdownBody
        if bodyForURL.utf8.count > 3600 {
            let prefixStr = String(bodyForURL.prefix(2400))
            bodyForURL = prefixStr + "\n\n---\n> ⚠️ 完整诊断报告较长，已自动复制到剪贴板，可直接按 `Cmd+V` 替换粘贴，并将 Finder 中的 `.zip` 诊断包拖入此处上传。"
        }

        var comps = URLComponents(string: "\(cleanRepo)/issues/new")
        comps?.queryItems = [
            URLQueryItem(name: "title", value: issueTitle),
            URLQueryItem(name: "labels", value: category.githubLabel),
            URLQueryItem(name: "body", value: bodyForURL)
        ]
        return comps?.url
    }

    private static func runQuickCommand(executable: String, arguments: [String], timeoutSeconds: TimeInterval) -> String {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: executable)
        proc.arguments = arguments
        proc.environment = DroidBoxPaths.baseEnvironment()

        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        do {
            try proc.run()
        } catch {
            return "(执行失败: \(error.localizedDescription))"
        }

        let deadline = Date().addingTimeInterval(timeoutSeconds)
        while proc.isRunning && Date() < deadline {
            Thread.sleep(forTimeInterval: 0.05)
        }
        if proc.isRunning {
            proc.terminate()
            return "(采集超时，已自动跳过)"
        }

        let outData = outPipe.fileHandleForReading.readDataToEndOfFile()
        let errData = errPipe.fileHandleForReading.readDataToEndOfFile()
        let outStr = String(data: outData, encoding: .utf8) ?? ""
        let errStr = String(data: errData, encoding: .utf8) ?? ""
        let combined = [outStr, errStr].filter { !$0.isEmpty }.joined(separator: "\n")
        return combined.isEmpty ? "(无输出)" : combined
    }
}
