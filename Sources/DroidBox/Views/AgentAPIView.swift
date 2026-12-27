import SwiftUI
import AppKit

final class AgentAPIUIState: ObservableObject {
    @Published var revealToken: Bool = false
    @Published var portText: String = "18900"
    @Published var isAuditing: Bool = false
    @Published var auditReport: DeviceRiskAuditReport?
}

struct AgentAPIView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var server: AgentAPIServer
    @StateObject private var ui = AgentAPIUIState()

    private var maskedToken: String {
        guard server.bearerToken.count > 12 else { return "••••••••" }
        return "\(server.bearerToken.prefix(6))••••••••••••••••••••\(server.bearerToken.suffix(6))"
    }

    private var readyPhysicalDevices: [ConnectedAndroidDevice] {
        store.physicalDevices.filter { $0.isReady }
    }

    private var activeDefaultDeviceSummary: (title: String, isPhysical: Bool, serial: String?, vmConfig: VMInstanceConfig?) {
        if server.preferPhysicalDevice, let phys = readyPhysicalDevices.first {
            return ("\(phys.displayName) (\(phys.kind.label))", true, phys.serial, nil)
        }
        if let inst = store.instances.first(where: { store.runtimeStates[$0.id]?.isRunning == true }),
           let serial = store.runtimeStates[inst.id]?.serial {
            return ("\(inst.displayName) (\(serial))", false, serial, inst)
        }
        if let phys = readyPhysicalDevices.first {
            return ("\(phys.displayName) (\(phys.kind.label))", true, phys.serial, nil)
        }
        return ("当前无运行中的手机实例", false, nil, nil)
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
                        Text("供 Muse、OpenClaw 或任意 AI Agent 安全操控手机：默认启用免 Root 内核级 uinput 拟人触控（无 INJECTED 标记 + 随机落点 + 贝塞尔曲线）+ 虚拟机深度抹痕 + 视觉读屏。")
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

                // 当前路由目标与防风控加固/体检卡片
                let target = activeDefaultDeviceSummary
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        Image(systemName: target.serial == nil ? "iphone.slash" : "checkmark.shield.fill")
                            .font(.title3)
                            .foregroundColor(target.serial == nil ? .secondary : .accentColor)

                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text("当前操控目标：\(target.title)")
                                    .font(.subheadline.bold())
                                if target.serial != nil {
                                    Text(target.isPhysical ? "物理真机" : "ARM64 虚拟机")
                                        .font(.caption2.bold())
                                        .padding(.horizontal, 7)
                                        .padding(.vertical, 2)
                                        .background(Color.accentColor.opacity(0.16), in: Capsule())
                                        .foregroundColor(.accentColor)
                                }
                            }
                            Text("已启用免 Root 内核级 uinput 拟人触控与手持传感器微抖；点击右侧可一键执行深度反检测抹痕或实时体检。")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        Spacer()

                        if let vmCfg = target.vmConfig {
                            Button {
                                store.applyVMStealthHardeningNow(for: vmCfg)
                                Task {
                                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                                    await MainActor.run {
                                        runHealthAudit(serial: target.serial, isPhysical: false)
                                    }
                                }
                            } label: {
                                Label(vmCfg.enableMagiskRoot ? "深度属性抹痕" : "优化遥测与微抖", systemImage: "shield.lefthalf.filled")
                            }
                            .buttonStyle(.borderedProminent)
                            .disabled(ui.isAuditing)
                        }

                        Button {
                            runHealthAudit(serial: target.serial, isPhysical: target.isPhysical)
                        } label: {
                            Label(ui.isAuditing ? "体检中..." : "环境体检", systemImage: "stethoscope")
                        }
                        .buttonStyle(.bordered)
                        .disabled(target.serial == nil || ui.isAuditing)
                    }

                    if let report = ui.auditReport {
                        Divider()
                        HStack {
                            Text("防风控评分：\(report.score) / 100 · \(report.grade)")
                                .font(.caption.bold())
                                .foregroundColor(report.score >= 70 ? .green : (report.score >= 50 ? .orange : .red))
                            Spacer()
                            Text("触控通道：\(report.touchEngineTier)")
                                .font(.caption2.monospaced())
                                .foregroundColor(.secondary)
                        }
                        Text(report.summary)
                            .font(.caption)
                            .foregroundColor(.secondary)

                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                            ForEach(report.items) { item in
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: item.status == "pass" ? "checkmark.circle.fill" : (item.status == "warn" ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                                        .font(.caption)
                                        .foregroundColor(item.status == "pass" ? .green : (item.status == "warn" ? .orange : .red))
                                    VStack(alignment: .leading, spacing: 1) {
                                        Text(item.title).font(.caption.bold())
                                        Text(item.value)
                                            .font(.caption2)
                                            .foregroundColor(.secondary)
                                            .lineLimit(2)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .padding(7)
                                .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 7))
                            }
                        }
                    }
                }
                .padding(14)
                .background(Color.accentColor.opacity(0.07), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.22), lineWidth: 1))

                // 配置与安全卡片
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 8) {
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

                            Toggle("允许局域网设备访问（默认仅本机 127.0.0.1）", isOn: $server.allowLAN)
                                .font(.caption)
                                .disabled(server.isRunning)

                            Spacer()
                        }

                        HStack(spacing: 18) {
                            Toggle("启用免 Root 内核拟人触控（uinput 无 INJECTED 标记 + 随机落点 + 贝塞尔曲线）", isOn: $server.humanizedInput)
                                .font(.caption)
                            Toggle("随 DroidBox 启动自动开启（更新/重启后保持隧道与 AI 助手不断连）", isOn: $server.autoStartOnLaunch)
                                .font(.caption)
                            if !store.physicalDevices.isEmpty {
                                Toggle("默认优先路由到已连接的物理真机", isOn: $server.preferPhysicalDevice)
                                    .font(.caption)
                            }
                            Spacer()
                        }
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
                            copyString(server.buildAgentPromptGuide(), toast: "📋 已复制完整接入指南（含真机/视觉防风控策略与令牌），直接发给 Muse 即可！")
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
                        endpointRow("GET", "/v1/devices  |  /v1/device-health", "列出在线真机/虚拟机与风控等级；实时硬件/GPU/触控通道体检")
                        endpointRow("GET", "/v1/screenshot", "视觉主控：高清原图/压缩 JPEG/Base64（强风控 App 推荐优先走视觉）")
                        endpointRow("GET", "/v1/ui-tree", "导出页面控件树与中心坐标（辅助定位，强风控页面建议少调用）")
                        endpointRow("POST", "/v1/tap  |  /v1/swipe  |  /v1/key", "内核 uinput 拟人点击（支持 bounds 偏移）、贝塞尔弧线滑动与实体按键")
                        endpointRow("POST", "/v1/text", "ASCII 拟人节律键入 + 中文/Emoji 剪贴板粘贴、清空与提交")
                        endpointRow("GET/POST", "/v1/apps  |  /v1/app/launch  |  /stop  |  /install", "应用列表（含版本号）、启动/深链、强停与本地/URL 装包")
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
                        Text("开启服务后，AI 对真机或虚拟机发起的每一次读屏、拟人点击、滑动、输入或装包操作都会实时显示在这里，随时点击顶部「停止服务」即可立即切断。")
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

    private func runHealthAudit(serial: String?, isPhysical: Bool) {
        guard let serial else { return }
        ui.isAuditing = true
        Task {
            let report = await store.adbService.auditDeviceAntiBotHealth(
                serial: serial,
                isPhysical: isPhysical,
                touchEngine: server.touchEngine
            )
            await MainActor.run {
                ui.auditReport = report
                ui.isAuditing = false
                store.appendLog("🩺 防风控体检完成 [\(serial)]：\(report.score)/100 (\(report.grade))")
            }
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
                .frame(minWidth: 230, alignment: .leading)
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
