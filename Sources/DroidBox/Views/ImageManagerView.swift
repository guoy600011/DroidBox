import SwiftUI

struct ImageManagerView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("ARM64 原生系统镜像中心")
                            .font(.title2.bold())
                        Text("所有镜像均为 Apple Silicon 原生 arm64-v8a，无需指令转译。下载一次后可无限次秒建多开实例。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Picker("下载通道", selection: $store.downloadMirrorMode) {
                        ForEach(DownloadMirrorMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                    .frame(width: 290)
                    Button {
                        store.refreshToolchainStatus()
                    } label: {
                        Label("刷新状态", systemImage: "arrow.clockwise")
                    }
                }

                ForEach(AndroidSystemImageItem.catalog) { item in
                    let isInstalled = store.toolchainStatus.installedImages.contains(item.sdkPackage)
                    let isDownloading = store.downloadingImagePackages.contains(item.sdkPackage)

                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(item.isPrivacyFocused ? Color.green.opacity(0.16) : Color.blue.opacity(0.14))
                                .frame(width: 48, height: 48)
                            Text("A\(item.androidVersion)")
                                .font(.system(size: 18, weight: .bold, design: .rounded))
                                .foregroundColor(item.isPrivacyFocused ? .green : .blue)
                        }

                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                Text(item.shortLabel)
                                    .font(.headline)
                                Text(item.apiLabel)
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())

                                if item.isRecommended {
                                    Text("最新推荐")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.2), in: Capsule())
                                        .foregroundColor(.accentColor)
                                }
                                if item.isPrivacyFocused {
                                    Text("无谷歌纯净版")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.18), in: Capsule())
                                        .foregroundColor(.green)
                                }
                                if item.supportsRoot {
                                    Text("支持 Root")
                                        .font(.caption2)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.orange.opacity(0.16), in: Capsule())
                                        .foregroundColor(.orange)
                                }
                            }

                            Text(item.description)
                                .font(.caption)
                                .foregroundColor(.secondary)

                            Text(item.sdkPackage)
                                .font(.system(size: 10.5, design: .monospaced))
                                .foregroundColor(.secondary.opacity(0.8))
                        }

                        Spacer()

                        if isDownloading {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("下载中...").font(.caption)
                            }
                        } else if isInstalled {
                            HStack(spacing: 8) {
                                Label("已安装", systemImage: "checkmark.circle.fill")
                                    .font(.caption.bold())
                                    .foregroundColor(.green)
                                Button("卸载", role: .destructive) {
                                    store.removeSystemImage(item)
                                }
                                .controlSize(.small)
                            }
                        } else {
                            Button("免费下载") {
                                store.downloadSystemImage(item)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!store.toolchainStatus.isCoreReady)
                        }
                    }
                    .padding(14)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                }

                Divider().padding(.vertical, 6)

                // 可选增强扩展：scrcpy 无侧栏引擎 + Magisk 官方 Root 按需拉取
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("可选增强扩展（按需从官方 GitHub 拉取）")
                            .font(.title3.bold())
                        Text("所有扩展均直接从上游官方 GitHub Releases 实时下载至本机数据目录，不预打包第三方二进制。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }

                    // 1. scrcpy 无侧栏纯净显示引擎
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.indigo.opacity(0.15))
                                .frame(width: 48, height: 48)
                            Image(systemName: "macwindow")
                                .font(.title2)
                                .foregroundColor(.indigo)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("纯净无侧栏显示引擎 (scrcpy)")
                                    .font(.headline)
                                Text("Apache-2.0")
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                            }
                            Text("启用后自动隐藏原生模拟器右侧工具栏，仅以 Apple Silicon 原生窗口呈现极简手机屏幕。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()
                        if store.isInstallingScrcpy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("下载安装中...").font(.caption)
                            }
                        } else if store.toolchainStatus.hasScrcpy {
                            HStack(spacing: 8) {
                                Label("已安装", systemImage: "checkmark.circle.fill")
                                    .font(.caption.bold())
                                    .foregroundColor(.green)
                                Button("卸载", role: .destructive) {
                                    store.uninstallScrcpy()
                                }
                                .controlSize(.small)
                            }
                        } else {
                            Button("一键安装") {
                                store.installScrcpy()
                            }
                            .buttonStyle(.borderedProminent)
                        }
                    }
                    .padding(14)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

                    // 2. Magisk Root 内核支持
                    HStack(alignment: .center, spacing: 14) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12)
                                .fill(Color.orange.opacity(0.16))
                                .frame(width: 48, height: 48)
                            Image(systemName: "lock.open.trianglebadge.exclamationmark")
                                .font(.title2)
                                .foregroundColor(.orange)
                        }
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text("Magisk Root 内核支持（单实例可选）")
                                    .font(.headline)
                                Text("topjohnwu/Magisk · GPLv3")
                                    .font(.caption2.monospaced())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.secondary.opacity(0.14), in: Capsule())
                            }
                            let patched = store.toolchainStatus.patchedMagiskAPIs.sorted()
                            Text(
                                patched.isEmpty
                                    ? "按需从官方 GitHub 拉取最新 Magisk 并借助运行中虚拟机自动修补 ramdisk（支持 Zygisk / LSPosed 模块，原镜像自动备份）。"
                                    : "已修补就绪的 API 版本：\(patched.map { "API \($0)" }.joined(separator: "、"))。可在单台实例的「硬件设置」中独立开关 Magisk Root。"
                            )
                            .font(.caption)
                            .foregroundColor(.secondary)
                        }
                        Spacer()
                        if store.isInstallingMagisk {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text(store.magiskInstallStageText.isEmpty ? "处理中..." : "修补中...")
                                    .font(.caption)
                            }
                        } else {
                            let hasRunningNonPlay = store.instances.contains {
                                !$0.systemImagePackage.contains("playstore") && store.runtimeStates[$0.id]?.isRunning == true
                            }
                            Button(hasRunningNonPlay ? "一键拉取并修补运行中实例" : (store.toolchainStatus.hasMagiskApk ? "请先启动实例后修补" : "下载官方 Magisk")) {
                                store.installAndPatchMagisk(for: nil)
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(!store.toolchainStatus.isCoreReady || (store.toolchainStatus.hasMagiskApk && !hasRunningNonPlay))
                        }
                    }
                    .padding(14)
                    .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
                }
            }
            .padding(20)
        }
    }
}
