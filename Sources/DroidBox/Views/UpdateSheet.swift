import SwiftUI
import AppKit

/// 软件更新弹窗（支持检测 GitHub Releases 新版、查看更新日志、校验 SHA256 并一键下载替换重启）
struct UpdateSheet: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var updater: UpdateService
    @Environment(\.dismiss) var dismiss

    private var runningVMCount: Int {
        store.runtimeStates.values.filter { $0.isRunning }.count
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部标题
            HStack(spacing: 12) {
                Image(nsImage: NSApp.applicationIconImage)
                    .resizable()
                    .interpolation(.high)
                    .frame(width: 42, height: 42)
                    .shadow(color: .black.opacity(0.15), radius: 3, y: 1)

                VStack(alignment: .leading, spacing: 2) {
                    Text("DroidBox 软件更新")
                        .font(.title3.bold())
                    Text("当前版本：v\(updater.currentVersion) · 通过 GitHub Releases 自动检测")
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

            VStack(alignment: .leading, spacing: 14) {
                switch updater.state {
                case .idle, .checking:
                    HStack(spacing: 12) {
                        ProgressView()
                            .controlSize(.regular)
                        Text("正在从 GitHub Releases 检查最新版本...")
                            .font(.subheadline)
                    }
                    .frame(maxWidth: .infinity, minHeight: 160)

                case .upToDate(let current):
                    VStack(spacing: 10) {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 40))
                            .foregroundColor(.green)
                        Text("当前已是最新版本 (v\(current))")
                            .font(.headline)
                        Text("每当你发布新 GitHub Release 后，DroidBox 启动时会自动检测到新版本并提示升级。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity, minHeight: 170)

                case .failed(let message):
                    VStack(spacing: 10) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .font(.system(size: 36))
                            .foregroundColor(.orange)
                        Text("更新操作未完成")
                            .font(.headline)
                        Text(message)
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 460)
                    }
                    .frame(maxWidth: .infinity, minHeight: 170)

                case .downloading(let progress, let stage):
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.title2)
                                .foregroundColor(.accentColor)
                            Text(stage)
                                .font(.subheadline.bold())
                            Spacer()
                            Text("\(Int((progress * 100).rounded()))%")
                                .font(.caption.monospacedDigit())
                                .foregroundColor(.secondary)
                        }
                        ProgressView(value: progress)
                            .progressViewStyle(.linear)
                        Text("下载完成后将自动校验完整性（SHA256）、原子替换应用包并重启到新版本。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 170, alignment: .center)

                case .updateAvailable(let release):
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Text("发现新版本：\(release.title)")
                                .font(.headline)
                            Text("v\(release.version)")
                                .font(.caption.bold().monospaced())
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(Color.accentColor.opacity(0.18), in: Capsule())
                                .foregroundColor(.accentColor)
                            Spacer()
                            if let zip = release.zipAsset, zip.sizeBytes > 0 {
                                Text(ByteCountFormatter.string(fromByteCount: zip.sizeBytes, countStyle: .file))
                                    .font(.caption.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }

                        if runningVMCount > 0 {
                            HStack(spacing: 6) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundColor(.orange)
                                Text("当前有 \(runningVMCount) 台虚拟机正在运行；点击更新将在新包校验通过后自动落盘并关闭虚拟机，再重启到新版本。")
                                    .font(.caption)
                                    .foregroundColor(.orange)
                            }
                            .padding(8)
                            .background(Color.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
                        }

                        Text("更新日志")
                            .font(.caption.bold())
                            .foregroundColor(.secondary)

                        ScrollView {
                            Text(release.releaseNotes.isEmpty ? "（该版本未填写详细更新说明）" : release.releaseNotes)
                                .font(.system(size: 12.5))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(10)
                        }
                        .frame(height: 185)
                        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                        .overlay(
                            RoundedRectangle(cornerRadius: 8)
                                .stroke(Color.primary.opacity(0.12), lineWidth: 1)
                        )
                    }
                }
            }
            .padding(18)

            Divider()

            // 底部按钮栏
            HStack(spacing: 10) {
                if case .updateAvailable(let release) = updater.state {
                    Button("跳过此版本") {
                        updater.skipVersion(release.version)
                    }
                    .buttonStyle(.plain)
                    .foregroundColor(.secondary)

                    Spacer()

                    Button("前往 GitHub 下载") {
                        NSWorkspace.shared.open(release.htmlURL)
                    }
                    .buttonStyle(.bordered)

                    if release.zipAsset != nil {
                        Button(runningVMCount > 0 ? "关闭虚拟机并一键更新" : "一键下载并更新重启") {
                            Task {
                                await updater.downloadAndInstallUpdate(
                                    release,
                                    beforeRestartCleanup: {
                                        await store.shutdownAllForSelfUpdate()
                                    }
                                ) { line in
                                    Task { @MainActor in store.appendLog(line) }
                                }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else if case .downloading = updater.state {
                    Spacer()
                    Text("升级进行中，请勿关闭窗口…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                } else {
                    Button("打开 GitHub Releases") {
                        let base = FeedbackService.configuredGitHubRepoURL
                        if let url = URL(string: "\(base)/releases") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    .buttonStyle(.bordered)

                    Spacer()

                    Button("重新检查") {
                        store.checkForUpdates(userInitiated: true)
                    }
                    .buttonStyle(.bordered)

                    Button("关闭") {
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .padding(.horizontal, 18)
            .padding(.vertical, 12)
        }
        .frame(width: 540)
    }
}
