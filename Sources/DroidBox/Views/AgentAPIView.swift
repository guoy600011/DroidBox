import SwiftUI
import AppKit

final class AgentAPIUIState: ObservableObject {
    @Published var revealToken: Bool = false
    @Published var portText: String = "18900"
}

struct AgentAPIView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var server: AgentAPIServer
    @StateObject private var ui = AgentAPIUIState()

    private var maskedToken: String {
        guard server.bearerToken.count > 12 else { return "••••••••" }
        return "\(server.bearerToken.prefix(6))••••••••••••••••••••\(server.bearerToken.suffix(6))"
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                // 顶部标题与启停开关
                HStack(alignment: .top) {
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text("本地 AI 手机操控接口")
                                .font(.title2.bold())
                            Text(server.isRunning ? "运行中" : "已关闭")
                                .font(.caption.bold())
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(server.isRunning ? Color.green.opacity(0.18) : Color.secondary.opacity(0.16), in: Capsule())
                                .foregroundColor(server.isRunning ? .green : .secondary)
                        }
                        Text("供 Muse、OpenClaw 或任意 AI Agent 安全接管手机：支持原生控件树（精确坐标不抢鼠标）+ 高清截图视觉兜底 + 原生中文输入。默认关闭，开启后强 Bearer Token 鉴权。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    if server.isRunning {
                        Button(role: .destructive) {
                            server.stop()
                            store.appendLog("⏹ 已停止本地 AI 手机操控接口")
                            store.showToast("已停止 AI 操控接口")
                        } label: {
                            Label("停止服务", systemImage: "stop.fill")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                    } else {
                        Button {
                            if let p = Int(ui.portText.trimmingCharacters(in: .whitespaces)), p >= 1024, p <= 65535 {
                                server.port = p
                            }
                            server.start { line in
                                Task { @MainActor in store.appendLog(line) }
                            }
                            store.showToast("🤖 本地 AI 操控接口已启动")
                        } label: {
                            Label("开启 AI 操控接口", systemImage: "play.fill")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }

                // 配置与安全卡片
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 14) {
                        HStack(spacing: 6) {
                            Text("监听端口：")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                            TextField("18900", text: $ui.portText)
                                .textFieldStyle(.roundedBorder)
                                .frame(width: 84)
                                .disabled(server.isRunning)
                                .onAppear { ui.portText = "\(server.port)" }
                        }

                        Toggle("允许局域网设备访问（默认仅本机 127.0.0.1，需跨机连接时再勾选）", isOn: $server.allowLAN)
                            .font(.caption)
                            .disabled(server.isRunning)

                        Spacer()
                    }

                    Divider()

                    // 服务地址
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 8) {
                            Text("本机地址：")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                                .frame(width: 74, alignment: .leading)
                            Text(server.localEndpointURL)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                            Button("复制") {
                                copyString(server.localEndpointURL, toast: "已复制本机接口地址")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }

                        if server.allowLAN, let lanURL = server.lanEndpointURL {
                            HStack(spacing: 8) {
                                Text("局域网地址：")
                                    .font(.caption.bold())
                                    .foregroundColor(.orange)
                                    .frame(width: 74, alignment: .leading)
                                Text(lanURL)
                                    .font(.system(size: 12, design: .monospaced))
                                    .textSelection(.enabled)
                                Button("复制") {
                                    copyString(lanURL, toast: "已复制局域网接口地址")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.mini)
                            }
                        }

                        // Bearer Token
                        HStack(spacing: 8) {
                            Text("访问令牌：")
                                .font(.caption.bold())
                                .foregroundColor(.secondary)
                                .frame(width: 74, alignment: .leading)
                            Text(ui.revealToken ? server.bearerToken : maskedToken)
                                .font(.system(size: 12, design: .monospaced))
                                .textSelection(.enabled)
                            Button(ui.revealToken ? "隐藏" : "显示") {
                                ui.revealToken.toggle()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button("复制令牌") {
                                copyString(server.bearerToken, toast: "已复制 Bearer Token")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)

                            Button("重置令牌") {
                                server.regenerateToken()
                                store.appendLog("🔑 已重置 AI 操控接口 Bearer Token（旧令牌已立即失效）")
                                store.showToast("🔑 已生成全新访问令牌")
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.mini)
                        }
                    }

                    HStack(spacing: 10) {
                        Button {
                            copyString(server.buildAgentPromptGuide(), toast: "📋 已复制完整接入指南（含地址与令牌），直接粘贴发给 Muse / AI 即可使用！")
                        } label: {
                            Label("一键复制给 Muse / AI 的完整接入指南", systemImage: "doc.on.clipboard.fill")
                        }
                        .buttonStyle(.borderedProminent)

                        Text("状态：\(server.statusText)")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Spacer()
                    }
                }
                .padding(14)
                .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))

                // 双模端点说明
                VStack(alignment: .leading, spacing: 8) {
                    Text("已开放双模接口（所有 /v1/* 均需 Authorization: Bearer <Token>）")
                        .font(.subheadline.bold())

                    VStack(alignment: .leading, spacing: 5) {
                        endpointRow("GET", "/v1/devices", "查询在线手机列表、物理分辨率与当前前台界面")
                        endpointRow("GET", "/v1/ui-tree", "导出结构化页面控件树 + 按钮中心坐标（主控模式，不抢鼠标）")
                        endpointRow("GET", "/v1/screenshot", "获取高清手机原图/压缩 JPEG/Base64（视觉兜底，免录屏权限）")
                        endpointRow("POST", "/v1/tap  |  /v1/swipe  |  /v1/key", "精确点击、长按、滑动、返回/主页/回车等按键")
                        endpointRow("POST", "/v1/text", "智能输入文本（原生支持中文、Emoji、自动清空与回车提交）")
                        endpointRow("GET/POST", "/v1/apps  |  /v1/app/launch  |  /stop  |  /install", "应用列表、启动/深链、强停与本地/URL 静默装包")
                    }
                    .padding(12)
                    .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
                }

                // 实时调用审计流
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text("实时 AI 操作审计日志（最近 \(server.recentCalls.count) 条）")
                            .font(.subheadline.bold())
                        Spacer()
                        Button("清空记录") {
                            server.clearLogs()
                        }
                        .controlSize(.small)
                        .disabled(server.recentCalls.isEmpty)
                    }

                    if server.recentCalls.isEmpty {
                        Text("开启服务后，AI 对手机发起的每一次读取、截图、点击、输入或装包操作都会实时显示在这里，随时点击顶部「停止服务」即可立即切断。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                    } else {
                        VStack(spacing: 4) {
                            ForEach(server.recentCalls.prefix(40)) { item in
                                HStack(spacing: 8) {
                                    Text(item.timestamp)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(.secondary)
                                    Text(item.method)
                                        .font(.caption2.bold().monospaced())
                                        .padding(.horizontal, 5)
                                        .padding(.vertical, 1)
                                        .background(Color.accentColor.opacity(0.15), in: RoundedRectangle(cornerRadius: 4))
                                    Text(item.path)
                                        .font(.caption.monospaced())
                                        .lineLimit(1)
                                    Text("HTTP \(item.statusCode)")
                                        .font(.caption2.bold().monospacedDigit())
                                        .foregroundColor(item.statusCode < 400 ? .green : .red)
                                    Text(item.detail)
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text("\(item.durationMs)ms")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundColor(.secondary)
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 5)
                                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 6))
                            }
                        }
                    }
                }
            }
            .padding(20)
        }
    }

    private func endpointRow(_ method: String, _ path: String, _ desc: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(method)
                .font(.caption2.bold().monospaced())
                .frame(width: 58, alignment: .leading)
                .foregroundColor(.accentColor)
            Text(path)
                .font(.caption.monospaced())
                .frame(minWidth: 220, alignment: .leading)
            Text(desc)
                .font(.caption)
                .foregroundColor(.secondary)
            Spacer()
        }
    }

    private func copyString(_ value: String, toast: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        store.showToast(toast)
    }
}
