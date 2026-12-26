import SwiftUI
import UniformTypeIdentifiers
import AppKit

final class PhysicalDeviceDetailUIState: ObservableObject {
    @Published var isDropTargeted = false
    @Published var quickTextToSend = ""
    @Published var activeSubTab = 0
    @Published var isAuditing = false
    @Published var auditReport: DeviceRiskAuditReport?
}

/// USB / 无线直连物理真机专属控制台（零侵入，不改机、不 Root，专为 AI 助手强风控场景打造）
struct PhysicalDeviceDetailView: View {
    @EnvironmentObject var store: AppStore
    let device: ConnectedAndroidDevice

    @StateObject private var ui = PhysicalDeviceDetailUIState()

    private var installedApps: [ADBService.InstalledAppInfo] {
        store.installedAppsBySerial[device.serial] ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                if !device.isReady {
                    unauthorizedBanner
                } else {
                    Picker("", selection: $ui.activeSubTab) {
                        Text("真机控制 & 防风控体检").tag(0)
                        Text("已装应用管理 (\(installedApps.count))").tag(1)
                    }
                    .pickerStyle(.segmented)

                    if ui.activeSubTab == 0 {
                        controlSection
                    } else {
                        installedAppsSection
                    }
                }
            }
            .padding(20)
        }
        .onAppear {
            if device.isReady {
                Task { await store.refreshInstalledApps(forSerial: device.serial) }
            }
        }
        .onChange(of: device.serial) { _, newSerial in
            ui.auditReport = nil
            if device.isReady {
                Task { await store.refreshInstalledApps(forSerial: newSerial) }
            }
        }
    }

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(device.displayName)
                            .font(.title2.bold())

                        Text(device.isReady ? "已连接就绪" : (device.state == "unauthorized" ? "待手机端授权" : "离线"))
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background((device.isReady ? Color.green : Color.orange).opacity(0.18), in: Capsule())
                            .foregroundColor(device.isReady ? .green : .orange)

                        Label("真机硬件 · 高抗风控", systemImage: "checkmark.shield.fill")
                            .font(.caption.weight(.medium))
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.14), in: Capsule())
                            .foregroundColor(.green)
                    }

                    let metaParts: [String] = [
                        device.kind.label,
                        device.androidVersion.isEmpty ? nil : "Android \(device.androidVersion)",
                        device.screenSize.isEmpty ? nil : device.screenSize,
                        device.batteryLevel.map { "电量 \($0)%" }
                    ].compactMap { $0 }
                    Text(metaParts.joined(separator: " · "))
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    if device.kind == .physicalWiFi {
                        Button(role: .destructive) {
                            store.disconnectWirelessPhysicalDevice(serial: device.serial)
                        } label: {
                            Label("断开无线连接", systemImage: "wifi.slash")
                        }
                    }

                    Text(device.serial)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
            }

            Divider()

            HStack(spacing: 10) {
                Button {
                    store.openCleanDisplayForPhysicalDevice(device)
                } label: {
                    Label("投屏并置顶真机画面", systemImage: "iphone.radiowaves.left.and.right")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(!device.isReady || !store.toolchainStatus.hasScrcpy)

                Button {
                    runAudit()
                } label: {
                    Label(ui.isAuditing ? "体检中..." : "一键防风控体检", systemImage: "stethoscope")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
                .disabled(!device.isReady || ui.isAuditing)

                Button {
                    store.selectedTab = .agentAPI
                } label: {
                    Label("给 Muse 开放操控接口", systemImage: "cpu")
                }
                .buttonStyle(.bordered)
                .controlSize(.large)

                Spacer()
            }

            if !store.toolchainStatus.hasScrcpy {
                HStack(spacing: 8) {
                    Image(systemName: "info.circle.fill").foregroundColor(.orange)
                    Text("尚未安装 scrcpy 显示引擎，安装后可将真机画面实时投屏到 Mac 桌面。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Button("前往安装") { store.selectedTab = .images }
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private var unauthorizedBanner: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                Image(systemName: "hand.tap.fill")
                    .font(.title2)
                    .foregroundColor(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("请在安卓真机屏幕上点击「允许 USB 调试」")
                        .font(.headline)
                    Text("1. 解锁手机屏幕，在弹出的「允许 USB 调试吗？」窗口中勾选「一律允许使用这台计算机进行调试」并点确定。\n2. 若使用小米/红米/OPPO/vivo 手机，请在开发者选项中顺手开启「USB 调试（安全设置）」或「禁止权限监控」，否则部分系统会拦截输入控制。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            Button("我已点击允许，立即刷新") {
                Task { await store.refreshConnectedDevicesNow() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding(16)
        .background(Color.orange.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.orange.opacity(0.28), lineWidth: 1))
    }

    private var controlSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 防风控体检报告
            if let report = ui.auditReport {
                GroupBox("防风控环境体检报告（\(report.score) / 100 · \(report.grade)）") {
                    VStack(alignment: .leading, spacing: 10) {
                        Text(report.summary)
                            .font(.caption)
                            .foregroundColor(.secondary)
                        ForEach(report.items) { item in
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: item.status == "pass" ? "checkmark.circle.fill" : (item.status == "warn" ? "exclamationmark.triangle.fill" : "xmark.octagon.fill"))
                                    .foregroundColor(item.status == "pass" ? .green : (item.status == "warn" ? .orange : .red))
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 8) {
                                        Text(item.title).font(.caption.bold())
                                        Text(item.value).font(.caption.monospaced()).foregroundColor(.secondary)
                                    }
                                    Text(item.advice).font(.caption2).foregroundColor(.secondary)
                                }
                                Spacer()
                            }
                            .padding(.vertical, 2)
                        }
                    }
                    .padding(.top, 4)
                }
            }

            // 真机实体按键、截屏、录屏与文本发送
            GroupBox("真机快捷操作 & 文本发送") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        keyBtn("返回", icon: "chevron.backward", code: 4)
                        keyBtn("主页", icon: "house", code: 3)
                        keyBtn("多任务", icon: "square.on.square", code: 187)
                        keyBtn("音量+", icon: "speaker.plus", code: 24)
                        keyBtn("音量-", icon: "speaker.minus", code: 25)
                        keyBtn("锁屏/亮屏", icon: "power", code: 26)

                        Spacer()

                        Button {
                            Task {
                                if let url = await store.adbService.captureScreenshot(serial: device.serial, displayName: device.displayName, onLog: { l in Task { @MainActor in store.appendLog(l) } }) {
                                    await MainActor.run { store.showToast("📸 真机截图已存桌面：\(url.lastPathComponent)") }
                                }
                            }
                        } label: {
                            Label("高清截屏", systemImage: "camera.viewfinder")
                        }
                        .buttonStyle(.bordered)

                        let isRec = store.recordingSerials.contains(device.serial)
                        Button {
                            store.toggleScreenRecordingForSerial(serial: device.serial, displayName: device.displayName)
                        } label: {
                            Label(isRec ? "停止录屏" : "高清录屏", systemImage: isRec ? "stop.circle.fill" : "record.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isRec ? .red : .pink)
                    }

                    HStack(spacing: 8) {
                        TextField("输入文本（支持中文与 Emoji），一键发到真机输入框...", text: $ui.quickTextToSend)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { sendQuickText() }
                        Button("发送文本") { sendQuickText() }
                            .disabled(ui.quickTextToSend.isEmpty)
                        Button("粘贴 Mac 剪贴板") {
                            if let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty {
                                Task {
                                    await store.adbService.sendTextToDevice(serial: device.serial, text: clip) { l in Task { @MainActor in store.appendLog(l) } }
                                    await MainActor.run { store.showToast("📋 已发送到真机") }
                                }
                            }
                        }
                    }
                }
                .padding(.top, 4)
            }

            // 拖拽装 APK / 传文件到真机
            VStack(spacing: 10) {
                Image(systemName: ui.isDropTargeted ? "arrow.down.doc.fill" : "shippingbox.and.arrow.backward")
                    .font(.system(size: 30))
                    .foregroundColor(ui.isDropTargeted ? .accentColor : .secondary)
                Text("拖拽 APK 安装包或文件到真机")
                    .font(.headline)
                Text("拖入 .apk 直接安装到「\(device.displayName)」；拖入图片/视频/文档自动传至手机 Download 目录。")
                    .font(.caption)
                    .foregroundColor(.secondary)
                Button("选择本地 APK / 文件...") { pickFiles() }
            }
            .frame(maxWidth: .infinity)
            .padding(20)
            .background(
                RoundedRectangle(cornerRadius: 12)
                    .fill(ui.isDropTargeted ? Color.accentColor.opacity(0.14) : Color(nsColor: .controlBackgroundColor))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 12)
                    .strokeBorder(
                        ui.isDropTargeted ? Color.accentColor : Color.secondary.opacity(0.3),
                        style: StrokeStyle(lineWidth: 1.5, dash: [6, 4])
                    )
            )
            .onDrop(of: [.fileURL], isTargeted: $ui.isDropTargeted) { providers in
                handleDrop(providers: providers)
            }
        }
    }

    private var installedAppsSection: some View {
        GroupBox("真机已安装的第三方应用") {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("管理「\(device.displayName)」已装 App，或切到左侧「搜索安装 App」一键安装 64 位纯净软件。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        Task { await store.refreshInstalledApps(forSerial: device.serial) }
                    } label: {
                        Label("刷新列表", systemImage: "arrow.clockwise")
                    }
                }

                if installedApps.isEmpty {
                    Text("暂未读取到第三方应用，点击右上角「刷新列表」重试。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 12)
                } else {
                    ForEach(installedApps) { app in
                        HStack {
                            Image(systemName: "app.badge.checkmark")
                                .foregroundColor(.accentColor)
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(app.packageName)
                                        .font(.system(size: 13, weight: .medium, design: .monospaced))
                                    if !app.versionName.isEmpty {
                                        Text("v\(app.versionName)")
                                            .font(.caption2.monospaced())
                                            .padding(.horizontal, 5)
                                            .padding(.vertical, 1)
                                            .background(Color.secondary.opacity(0.14), in: Capsule())
                                            .foregroundColor(.secondary)
                                    }
                                }
                                Text(app.apkPath)
                                    .font(.caption2)
                                    .foregroundColor(.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            Button("打开") {
                                store.openInstalledApp(packageName: app.packageName, displayName: app.packageName, serial: device.serial, targetName: device.displayName)
                            }
                            Button("强停") {
                                Task { await store.adbService.forceStopApp(serial: device.serial, packageName: app.packageName) { l in Task { @MainActor in store.appendLog(l) } } }
                            }
                            Button("卸载", role: .destructive) {
                                Task {
                                    _ = await store.adbService.uninstallApp(serial: device.serial, packageName: app.packageName) { l in Task { @MainActor in store.appendLog(l) } }
                                    await store.refreshInstalledApps(forSerial: device.serial)
                                }
                            }
                        }
                        .padding(.vertical, 4)
                        Divider()
                    }
                }
            }
            .padding(.top, 6)
        }
    }

    private func runAudit() {
        ui.isAuditing = true
        Task {
            let report = await store.adbService.auditDeviceAntiBotHealth(
                serial: device.serial,
                isPhysical: true,
                touchEngine: store.agentAPIServer.touchEngine
            )
            await MainActor.run {
                ui.auditReport = report
                ui.isAuditing = false
                store.appendLog("🩺 真机防风控体检完成 [\(device.displayName)]：\(report.score)/100")
            }
        }
    }

    private func keyBtn(_ title: String, icon: String, code: Int) -> some View {
        Button {
            Task { await store.adbService.sendKeyEvent(serial: device.serial, keyCode: code) }
        } label: {
            Label(title, systemImage: icon).font(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
    }

    private func sendQuickText() {
        guard !ui.quickTextToSend.isEmpty else { return }
        let text = ui.quickTextToSend
        ui.quickTextToSend = ""
        Task {
            await store.adbService.sendTextToDevice(serial: device.serial, text: text) { l in Task { @MainActor in store.appendLog(l) } }
            await MainActor.run { store.showToast("⌨️ 文本已发送至真机") }
        }
    }

    private func pickFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.title = "选择要安装到真机的 APK 或文件"
        if panel.runModal() == .OK {
            store.installFiles(urls: panel.urls, toSerial: device.serial, targetName: device.displayName)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var found = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                found = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        Task { @MainActor in store.installFiles(urls: [url], toSerial: device.serial, targetName: device.displayName) }
                    } else if let url = item as? URL {
                        Task { @MainActor in store.installFiles(urls: [url], toSerial: device.serial, targetName: device.displayName) }
                    }
                }
            }
        }
        return found
    }
}
