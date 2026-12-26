import SwiftUI
import AppKit
import UniformTypeIdentifiers

final class FeedbackUIState: ObservableObject {
    @Published var category: FeedbackCategory = .bug
    @Published var title: String = ""
    @Published var description: String = ""
    @Published var includeAppLogs: Bool = true
    @Published var includeADBLogs: Bool = true
    @Published var includeTrafficSummary: Bool = false
    @Published var extraAttachments: [URL] = []
    @Published var repoURLText: String = FeedbackService.configuredGitHubRepoURL
    @Published var showRepoEditor: Bool = FeedbackService.configuredGitHubRepoURL.isEmpty
    @Published var showPreview: Bool = false
    @Published var isExporting: Bool = false
    @Published var lastExportResult: DiagnosticBundleResult?
    @Published var errorText: String?
    @Published var infoText: String?
}

struct FeedbackSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var ui = FeedbackUIState()

    private var runningCount: Int {
        store.runtimeStates.values.filter { $0.isRunning }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: "bubble.left.and.exclamationmark.bubble.right.fill")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("问题反馈与诊断日志上报")
                        .font(.title3.bold())
                    Text("自动脱敏本机路径与凭据，一键打包日志 .zip 并支持直接拖入 GitHub Issue 上传")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.title3)
                        .foregroundColor(.secondary)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 14)

            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    // 1. 问题类型与标题
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("反馈类型")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                            Picker("", selection: $ui.category) {
                                ForEach(FeedbackCategory.allCases) { cat in
                                    Text(cat.rawValue).tag(cat)
                                }
                            }
                            .labelsHidden()
                            .frame(width: 210)
                        }

                        VStack(alignment: .leading, spacing: 4) {
                            Text("问题标题")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                            TextField("例如：启动 Android 17 时卡在黑屏 / 某 App 闪退", text: $ui.title)
                                .textFieldStyle(.roundedBorder)
                        }
                    }

                    // 2. 详细描述
                    VStack(alignment: .leading, spacing: 4) {
                        Text("详细描述与复现步骤")
                            .font(.caption.bold())
                            .foregroundColor(.secondary)
                        ZStack(alignment: .topLeading) {
                            TextEditor(text: $ui.description)
                                .font(.system(size: 13))
                                .frame(minHeight: 110, maxHeight: 150)
                                .padding(4)
                                .background(Color(nsColor: .textBackgroundColor))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 6)
                                        .stroke(Color.primary.opacity(0.15), lineWidth: 1)
                                )
                            if ui.description.isEmpty {
                                Text("请描述你做了什么操作、实际发生了什么现象、以及期望结果（越具体越容易定位）...")
                                    .font(.system(size: 12.5))
                                    .foregroundColor(.secondary.opacity(0.75))
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 10)
                                    .allowsHitTesting(false)
                            }
                        }
                    }

                    // 3. 自动采集的诊断日志与附件
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Label("诊断日志与上传附件", systemImage: "doc.zipper")
                                .font(.subheadline.bold())
                            Spacer()
                            Text("已启用自动脱敏（隐藏本机用户名与凭据）")
                                .font(.caption2)
                                .foregroundColor(.green)
                        }

                        Toggle("附带 DroidBox 运行日志（当前 \(store.logs.count) 行）", isOn: $ui.includeAppLogs)
                            .font(.system(size: 12.5))

                        Toggle(
                            runningCount > 0
                                ? "附带 ADB 状态与运行中虚拟机 logcat（当前 \(runningCount) 台在线，末尾 400 行）"
                                : "附带 ADB 设备与基础日志（当前无运行中手机，仅记录基础状态）",
                            isOn: $ui.includeADBLogs
                        )
                        .font(.system(size: 12.5))

                        Toggle(
                            store.trafficInspector.entries.isEmpty
                                ? "附带抓包诊断摘要（当前无抓包记录）"
                                : "附带抓包诊断摘要（\(store.trafficInspector.entries.count) 条记录，仅反馈网络问题时勾选）",
                            isOn: $ui.includeTrafficSummary
                        )
                        .font(.system(size: 12.5))
                        .disabled(store.trafficInspector.entries.isEmpty)

                        Divider().padding(.vertical, 2)

                        HStack {
                            Text("附加截图 / 录屏 / 日志文件（单文件上限 20MB）")
                                .font(.caption)
                                .foregroundColor(.secondary)
                            Spacer()
                            Button {
                                pickExtraAttachments()
                            } label: {
                                Label("添加文件…", systemImage: "paperclip")
                                    .font(.caption)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }

                        if !ui.extraAttachments.isEmpty {
                            VStack(spacing: 4) {
                                ForEach(ui.extraAttachments, id: \.self) { url in
                                    HStack(spacing: 8) {
                                        Image(systemName: "doc.fill")
                                            .foregroundColor(.accentColor)
                                            .font(.caption)
                                        Text(url.lastPathComponent)
                                            .font(.caption)
                                            .lineLimit(1)
                                        Spacer()
                                        Text(formatFileSize(url))
                                            .font(.caption2.monospacedDigit())
                                            .foregroundColor(.secondary)
                                        Button {
                                            ui.extraAttachments.removeAll { $0 == url }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundColor(.secondary)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                                }
                            }
                        }
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 10))
                    .overlay(
                        RoundedRectangle(cornerRadius: 10)
                            .stroke(Color.primary.opacity(0.08), lineWidth: 1)
                    )

                    // 4. GitHub 反馈仓库配置
                    VStack(alignment: .leading, spacing: 6) {
                        HStack {
                            Label("GitHub 反馈仓库", systemImage: "link")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                            if !ui.showRepoEditor, !ui.repoURLText.isEmpty {
                                Text(ui.repoURLText)
                                    .font(.caption.monospaced())
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button(ui.showRepoEditor ? "收起" : "修改") {
                                ui.showRepoEditor.toggle()
                            }
                            .buttonStyle(.link)
                            .font(.caption)
                        }

                        if ui.showRepoEditor {
                            HStack(spacing: 8) {
                                TextField("例如：https://github.com/yourname/DroidBox 或 yourname/DroidBox", text: $ui.repoURLText)
                                    .textFieldStyle(.roundedBorder)
                                    .font(.caption.monospaced())
                                Button("保存") {
                                    FeedbackService.saveCustomGitHubRepoURL(ui.repoURLText)
                                    ui.repoURLText = FeedbackService.configuredGitHubRepoURL
                                    ui.showRepoEditor = false
                                    store.showToast("✅ 已更新 GitHub 反馈仓库地址")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                        }
                    }

                    // 5. 诊断内容预览
                    DisclosureGroup("预览将包含的脱敏诊断摘要", isExpanded: $ui.showPreview) {
                        let preview = FeedbackService.buildMarkdownReport(
                            category: ui.category,
                            title: ui.title,
                            description: ui.description,
                            store: store,
                            includeAppLogs: ui.includeAppLogs,
                            includeTrafficSummary: ui.includeTrafficSummary
                        )
                        ScrollView {
                            Text(preview)
                                .font(.system(size: 11, design: .monospaced))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(8)
                        }
                        .frame(height: 150)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    }
                    .font(.caption.bold())

                    // 6. 结果 / 错误状态反馈条
                    if let err = ui.errorText {
                        HStack(spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundColor(.red)
                            Text(err)
                                .font(.caption)
                                .foregroundColor(.red)
                            Spacer()
                        }
                        .padding(10)
                        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
                    }

                    if let res = ui.lastExportResult {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundColor(.green)
                                Text("诊断包已生成：\(res.zipURL.lastPathComponent) (\(ByteCountFormatter.string(fromByteCount: res.fileSizeBytes, countStyle: .file)))")
                                    .font(.caption.bold())
                                Spacer()
                                Button("在 Finder 中显示") {
                                    NSWorkspace.shared.activateFileViewerSelecting([res.zipURL])
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            }
                            if let info = ui.infoText {
                                Text(info)
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }
                            Text("包含文件：\(res.includedFiles.joined(separator: "、"))")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                                .lineLimit(2)
                        }
                        .padding(10)
                        .background(Color.green.opacity(0.09), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.green.opacity(0.25), lineWidth: 1)
                        )
                    }
                }
                .padding(18)
            }

            Divider()

            // 底部操作区
            HStack(spacing: 10) {
                Button {
                    copyDiagnosticMarkdown()
                } label: {
                    Label("复制诊断文本", systemImage: "doc.on.doc")
                }
                .buttonStyle(.bordered)
                .disabled(ui.isExporting)

                Spacer()

                if ui.isExporting {
                    ProgressView()
                        .controlSize(.small)
                    Text("正在采集脱敏日志并打包…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Button {
                    exportOnly()
                } label: {
                    Label("仅导出日志包 (.zip)", systemImage: "archivebox")
                }
                .buttonStyle(.bordered)
                .disabled(ui.isExporting)

                Button {
                    exportAndOpenGitHubIssue()
                } label: {
                    Label("打包日志并打开 GitHub 反馈", systemImage: "paperplane.fill")
                }
                .buttonStyle(.borderedProminent)
                .disabled(ui.isExporting)
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 660, height: 640)
    }

    // MARK: - 操作逻辑

    private func pickExtraAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "添加到诊断包"
        panel.message = "选择截图、录屏或相关日志文件（单文件上限 20MB）"
        if panel.runModal() == .OK {
            for url in panel.urls where !ui.extraAttachments.contains(url) {
                ui.extraAttachments.append(url)
            }
        }
    }

    private func copyDiagnosticMarkdown() {
        let report = FeedbackService.buildMarkdownReport(
            category: ui.category,
            title: ui.title,
            description: ui.description,
            store: store,
            includeAppLogs: ui.includeAppLogs,
            includeTrafficSummary: ui.includeTrafficSummary
        )
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(report, forType: .string)
        store.showToast("📋 已复制脱敏诊断报告到剪贴板")
    }

    private func exportOnly() {
        runBundleExport(openGitHubAfter: false)
    }

    private func exportAndOpenGitHubIssue() {
        let trimmedRepo = ui.repoURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedRepo.isEmpty {
            FeedbackService.saveCustomGitHubRepoURL(trimmedRepo)
            ui.repoURLText = FeedbackService.configuredGitHubRepoURL
        }
        runBundleExport(openGitHubAfter: true)
    }

    private func runBundleExport(openGitHubAfter: Bool) {
        guard !ui.isExporting else { return }
        ui.isExporting = true
        ui.errorText = nil
        ui.infoText = nil

        let category = ui.category
        let title = ui.title
        let desc = ui.description
        let includeApp = ui.includeAppLogs
        let includeAdb = ui.includeADBLogs
        let includeTraffic = ui.includeTrafficSummary
        let attachments = ui.extraAttachments
        let repoURL = FeedbackService.configuredGitHubRepoURL

        Task {
            do {
                let result = try await FeedbackService.exportDiagnosticBundle(
                    category: category,
                    title: title,
                    description: desc,
                    store: store,
                    includeAppLogs: includeApp,
                    includeADBLogs: includeAdb,
                    includeTrafficSummary: includeTraffic,
                    extraAttachments: attachments
                )
                ui.lastExportResult = result

                // 同时把完整 Markdown 写入剪贴板，方便粘贴
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(result.reportMarkdown, forType: .string)

                // 在 Finder 中高亮显示刚生成的 .zip 诊断包
                NSWorkspace.shared.activateFileViewerSelecting([result.zipURL])

                if openGitHubAfter {
                    if let issueURL = FeedbackService.buildGitHubIssueURL(
                        repoURL: repoURL,
                        category: category,
                        title: title,
                        markdownBody: result.reportMarkdown
                    ) {
                        NSWorkspace.shared.open(issueURL)
                        ui.infoText = "已打开 GitHub Issue 页面并复制完整报告。请将 Finder 中高亮的 .zip 直接拖入 GitHub 反馈框即可完成日志上传。"
                        store.showToast("📦 诊断包已就绪并打开 GitHub 反馈页")
                    } else {
                        ui.showRepoEditor = true
                        ui.infoText = "诊断包已保存到桌面并打开 Finder！上方尚未配置 GitHub 仓库地址，填入仓库地址保存后即可一键跳转提交，或直接将 .zip 发送给开发者。"
                        store.showToast("📦 诊断包已保存到桌面（请先配置 GitHub 仓库地址）")
                    }
                } else {
                    ui.infoText = "诊断包已保存到桌面并在 Finder 中选中，可直接发送给开发者或拖入 GitHub Issue 上传。"
                    store.showToast("📦 脱敏诊断包已导出至桌面")
                }
                store.appendLog("📦 已导出问题反馈诊断包：\(result.zipURL.lastPathComponent)")
            } catch {
                ui.errorText = error.localizedDescription
                store.appendLog("❌ 导出诊断包失败：\(error.localizedDescription)")
            }
            ui.isExporting = false
        }
    }

    private func formatFileSize(_ url: URL) -> String {
        let attrs = try? FileManager.default.attributesOfItem(atPath: url.path)
        let bytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}
