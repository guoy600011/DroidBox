import SwiftUI
import AppKit

final class TrafficInspectorUIState: ObservableObject {
    @Published var targetInstanceId: String = ""
    @Published var onlyBusiness: Bool = true
    @Published var onlyHighlights: Bool = false
    @Published var searchKeyword: String = ""
    @Published var selectedEntryId: Int?
}

struct TrafficInspectorView: View {
    @EnvironmentObject var store: AppStore
    @ObservedObject var inspector: TrafficInspectorService
    @StateObject private var ui = TrafficInspectorUIState()

    private var runningInstances: [VMInstanceConfig] {
        store.instances.filter { store.runtimeStates[$0.id]?.isRunning == true }
    }

    private var activeTarget: VMInstanceConfig? {
        runningInstances.first(where: { $0.id == ui.targetInstanceId }) ?? runningInstances.first
    }

    private var filteredEntries: [TrafficEntry] {
        let kw = ui.searchKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return inspector.entries.filter { e in
            if ui.onlyBusiness && e.category == "media" { return false }
            if ui.onlyHighlights && !(e.isRiskHit || e.isPriceHit || e.isPinning) { return false }
            if !kw.isEmpty {
                return e.host.lowercased().contains(kw)
                    || e.path.lowercased().contains(kw)
                    || e.summary.lowercased().contains(kw)
                    || e.responsePreview.lowercased().contains(kw)
            }
            return true
        }
    }

    private var selectedEntry: TrafficEntry? {
        filteredEntries.first(where: { $0.id == ui.selectedEntryId }) ?? filteredEntries.first
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部小白控制栏
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("小白可视化抓包与流量诊断")
                            .font(.title2.bold())
                        Text("免手动装证书、遇到强加密 App 自动透传防断网。自动标红疑似风控、限流、价格/优惠券和设备指纹信号。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    if let target = activeTarget {
                        Picker("诊断手机", selection: $ui.targetInstanceId) {
                            ForEach(runningInstances) { inst in
                                Text("📱 \(inst.displayName)").tag(inst.id)
                            }
                        }
                        .frame(width: 200)
                        .disabled(inspector.isCapturing)
                        .onAppear {
                            if ui.targetInstanceId.isEmpty { ui.targetInstanceId = target.id }
                        }

                        if !inspector.isCapturing {
                            Button {
                                guard let serial = store.runtimeStates[target.id]?.serial else { return }
                                Task {
                                    let ok = await inspector.startCapture(
                                        serial: serial,
                                        instanceName: target.displayName
                                    ) { line in
                                        Task { @MainActor in store.appendLog(line) }
                                    }
                                    if ok {
                                        store.showToast("🔍 抓包诊断已开启，现在在手机里打开 App 刷新即可看到实时信号")
                                    }
                                }
                            } label: {
                                Label("一键开启抓包", systemImage: "play.fill")
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Button(role: .destructive) {
                                Task {
                                    await inspector.stopCapture { line in
                                        Task { @MainActor in store.appendLog(line) }
                                    }
                                    store.showToast("🌐 已停止抓包并自动还原手机网络")
                                }
                            } label: {
                                Label("停止并还原网络", systemImage: "stop.fill")
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.red)
                        }
                    } else {
                        Label("请先启动一台虚拟机", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.bold())
                            .foregroundColor(.orange)
                    }
                }

                // 实时诊断统计卡片
                HStack(spacing: 10) {
                    statBadge("业务请求", value: "\(inspector.businessCount)", color: .blue)
                    statBadge("🔴 风控/限流信号", value: "\(inspector.riskHitCount)", color: .red)
                    statBadge("🟠 价格/优惠接口", value: "\(inspector.priceHitCount)", color: .orange)
                    statBadge("🔐 证书绑定直连", value: "\(inspector.pinningCount)", color: .purple)

                    Spacer()

                    Button {
                        let report = inspector.generateDiagnosticReport(filterKeyword: ui.searchKeyword)
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(report, forType: .string)
                        store.showToast("📋 已复制结构化诊断摘要，可粘贴给 AI 或附入反馈报告分析")
                    } label: {
                        Label("复制诊断摘要", systemImage: "doc.on.clipboard")
                    }
                    .buttonStyle(.bordered)
                    .disabled(inspector.entries.isEmpty)

                    Button("清空") {
                        inspector.clearEntries()
                    }
                    .disabled(inspector.entries.isEmpty)
                }

                // 过滤栏
                HStack(spacing: 12) {
                    TextField("按域名或关键词过滤（如 api / price / risk / token）...", text: $ui.searchKeyword)
                        .textFieldStyle(.roundedBorder)
                    Toggle("过滤图片/视频噪音", isOn: $ui.onlyBusiness)
                    Toggle("只看标红/重点信号", isOn: $ui.onlyHighlights)
                }
            }
            .padding(16)

            Divider()

            // 主体：左列表 + 右侧小白解读详情
            if filteredEntries.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "waveform.path.ecg.rectangle")
                        .font(.system(size: 46))
                        .foregroundStyle(.secondary)
                    Text(inspector.isCapturing ? "正在监听手机流量，请在手机里打开任意目标 App 刷新页面..." : "点击右上角「一键开启抓包」开始实时流量诊断")
                        .font(.headline)
                    Text("提示：抓包代理完全在你的 Mac 本地运行，CA 证书首次启动时现场独立生成；抓到流量后可点击「复制诊断摘要」或通过左下角「问题反馈」打包分析。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                        .frame(maxWidth: 520)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                HSplitView {
                    // 左侧流量卡片列表
                    List(filteredEntries, selection: $ui.selectedEntryId) { item in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(item.method)
                                    .font(.caption2.bold().monospaced())
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Color.secondary.opacity(0.18), in: RoundedRectangle(cornerRadius: 4))

                                Text(item.host)
                                    .font(.system(size: 12.5, weight: .semibold))
                                    .lineLimit(1)

                                Spacer()

                                if item.statusCode > 0 {
                                    Text("\(item.statusCode)")
                                        .font(.caption2.bold().monospacedDigit())
                                        .foregroundColor(item.statusCode >= 400 ? .red : .green)
                                }
                                Text(item.shortTime)
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }

                            Text(item.summary)
                                .font(.caption)
                                .foregroundColor(item.isRiskHit ? .red : (item.isPriceHit ? .orange : .secondary))
                                .lineLimit(1)

                            if !item.tags.isEmpty {
                                HStack(spacing: 4) {
                                    ForEach(item.tags, id: \.self) { tag in
                                        Text(tag)
                                            .font(.system(size: 10, weight: .medium))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 1)
                                            .background(tagColor(tag).opacity(0.18), in: Capsule())
                                            .foregroundColor(tagColor(tag))
                                    }
                                }
                            }
                        }
                        .padding(.vertical, 3)
                        .tag(item.id)
                    }
                    .frame(minWidth: 340, idealWidth: 420)

                    // 右侧小白可读详情面板
                    if let detail = selectedEntry {
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                GroupBox("小白解读摘要") {
                                    VStack(alignment: .leading, spacing: 6) {
                                        Text(detail.summary)
                                            .font(.headline)
                                            .foregroundColor(detail.isRiskHit ? .red : (detail.isPriceHit ? .orange : .primary))
                                        Text("完整地址：\(detail.scheme)://\(detail.host)\(detail.path)")
                                            .font(.caption.monospaced())
                                            .textSelection(.enabled)
                                        Text("状态码：\(detail.statusCode) · 耗时：\(detail.durationMs) ms · 响应大小：\(detail.responseBytes) 字节 · 类型：\(detail.contentType)")
                                            .font(.caption)
                                            .foregroundColor(.secondary)
                                        if !detail.matchedKeywords.isEmpty {
                                            Text("命中关键词：\(detail.matchedKeywords.joined(separator: "、"))")
                                                .font(.caption.bold())
                                                .foregroundColor(.orange)
                                        }
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.top, 4)
                                }

                                if !detail.requestPreview.isEmpty {
                                    GroupBox("发出的数据片段（请求体）") {
                                        Text(detail.requestPreview)
                                            .font(.system(size: 11.5, design: .monospaced))
                                            .textSelection(.enabled)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                            .padding(.top, 4)
                                    }
                                }

                                GroupBox("服务器返回的数据片段（响应体）") {
                                    Text(detail.responsePreview.isEmpty ? "（无文本响应体）" : detail.responsePreview)
                                        .font(.system(size: 11.5, design: .monospaced))
                                        .textSelection(.enabled)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .padding(.top, 4)
                                }
                            }
                            .padding(14)
                        }
                        .frame(minWidth: 320)
                    }
                }
            }
        }
    }

    private func statBadge(_ title: String, value: String, color: Color) -> some View {
        HStack(spacing: 6) {
            Text(title).font(.caption).foregroundColor(.secondary)
            Text(value).font(.caption.bold().monospacedDigit()).foregroundColor(color)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(color.opacity(0.10), in: Capsule())
    }

    private func tagColor(_ tag: String) -> Color {
        if tag.contains("风控") || tag.contains("失败") { return .red }
        if tag.contains("价格") { return .orange }
        if tag.contains("证书") { return .purple }
        return .blue
    }
}
