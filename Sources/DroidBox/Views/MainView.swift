import SwiftUI

final class MainUIState: ObservableObject {
    @Published var showCreateSheet = false
    @Published var showWirelessConnectPopover = false
    @Published var wirelessAddress = ""
}

struct MainView: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var ui = MainUIState()

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                // 品牌头部
                HStack(spacing: 10) {
                    Image(nsImage: NSApp.applicationIconImage)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: 38, height: 38)
                        .shadow(color: .black.opacity(0.18), radius: 3, y: 1)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("DroidBox")
                            .font(.headline)
                        Text("ARM64 免费安卓虚拟机")
                            .font(.caption2)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)

                Divider()

                List(selection: $store.selectedTab) {
                    Section("控制台") {
                        ForEach(SidebarTab.allCases) { tab in
                            Label(tab.rawValue, systemImage: tab.icon)
                                .tag(tab)
                        }
                    }

                    Section {
                        if store.physicalDevices.isEmpty {
                            HStack(spacing: 6) {
                                Image(systemName: "cable.connector")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Text("插 USB 真机自动识别")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                            }
                            .padding(.vertical, 2)
                        } else {
                            ForEach(store.physicalDevices) { dev in
                                Button {
                                    store.selectedTab = .instances
                                    store.selectedPhysicalSerial = dev.serial
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(dev.isReady ? Color.green : Color.orange)
                                            .frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(dev.displayName)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                            if dev.isReady {
                                                let bat = dev.batteryLevel.map { " · \($0)%" } ?? ""
                                                Text("\(dev.kind == .physicalUSB ? "USB 真机" : "无线真机")\(bat)")
                                                    .font(.caption2)
                                                    .foregroundColor(.green)
                                            } else {
                                                Text(dev.state == "unauthorized" ? "请在手机点允许调试" : "设备离线")
                                                    .font(.caption2)
                                                    .foregroundColor(.orange)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(
                                    (store.selectedTab == .instances && store.selectedPhysicalSerial == dev.serial)
                                        ? Color.green.opacity(0.18)
                                        : Color.clear
                                )
                            }
                        }
                    } header: {
                        HStack {
                            Text("物理真机（高抗风控）")
                            Spacer()
                            Button {
                                ui.showWirelessConnectPopover = true
                            } label: {
                                Image(systemName: "wifi.circle")
                                    .font(.caption)
                            }
                            .buttonStyle(.plain)
                            .help("通过局域网 IP:端口 连接无线调试真机")
                            .popover(isPresented: $ui.showWirelessConnectPopover) {
                                VStack(alignment: .leading, spacing: 10) {
                                    Text("连接无线调试真机")
                                        .font(.headline)
                                    Text("在安卓手机「开发者选项 → 无线调试」中查看 IP 地址与端口，输入后即可连接。")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    TextField("例如 192.168.1.50:5555", text: $ui.wirelessAddress)
                                        .textFieldStyle(.roundedBorder)
                                        .onSubmit {
                                            store.connectWirelessPhysicalDevice(address: ui.wirelessAddress)
                                            ui.showWirelessConnectPopover = false
                                        }
                                    HStack {
                                        Spacer()
                                        Button("取消") { ui.showWirelessConnectPopover = false }
                                        Button("连接") {
                                            store.connectWirelessPhysicalDevice(address: ui.wirelessAddress)
                                            ui.showWirelessConnectPopover = false
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(ui.wirelessAddress.trimmingCharacters(in: .whitespaces).isEmpty)
                                    }
                                }
                                .padding(14)
                                .frame(width: 280)
                            }
                        }
                    }

                    if !store.instances.isEmpty {
                        Section("我的虚拟机实例 (\(store.instances.count))") {
                            ForEach(store.instances) { inst in
                                let state = store.runtimeStates[inst.id] ?? .stopped
                                Button {
                                    store.selectedTab = .instances
                                    store.selectedPhysicalSerial = nil
                                    store.selectedInstanceId = inst.id
                                } label: {
                                    HStack(spacing: 8) {
                                        Circle()
                                            .fill(statusColor(state))
                                            .frame(width: 8, height: 8)
                                        VStack(alignment: .leading, spacing: 1) {
                                            Text(inst.displayName)
                                                .font(.system(size: 12, weight: .medium))
                                                .lineLimit(1)
                                            if state.isRunning, let usage = store.resourceUsageByInstance[inst.id] {
                                                Text(String(format: "CPU %.0f%% · %.1fGB", usage.cpuPercent, Double(usage.memoryMB) / 1024.0))
                                                    .font(.caption2.monospacedDigit())
                                                    .foregroundColor(.green)
                                            } else {
                                                Text("sw\(inst.calculatedSmallestWidthDp)dp · \(state.statusLabel)")
                                                    .font(.caption2)
                                                    .foregroundColor(.secondary)
                                            }
                                        }
                                        Spacer()
                                    }
                                    .padding(.vertical, 2)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .listRowBackground(
                                    (store.selectedTab == .instances && store.selectedPhysicalSerial == nil && store.selectedInstanceId == inst.id)
                                        ? Color.accentColor.opacity(0.16)
                                        : Color.clear
                                )
                            }
                        }
                    }
                }
                .listStyle(.sidebar)

                Divider()

                // 多开快捷总控栏（窗口平铺 / 批量启停）
                if !store.instances.isEmpty {
                    HStack(spacing: 6) {
                        Button {
                            store.tileAllRunningWindows()
                        } label: {
                            Label("平铺窗口", systemImage: "rectangle.split.2x2")
                                .font(.caption2)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .help("将所有运行中的多开手机窗口整齐平铺排列")

                        Spacer()

                        Button {
                            store.startAllInstances()
                        } label: {
                            Image(systemName: "play.circle")
                        }
                        .buttonStyle(.plain)
                        .help("全部启动")

                        Button {
                            store.stopAllRunningInstances()
                        } label: {
                            Image(systemName: "stop.circle")
                        }
                        .buttonStyle(.plain)
                        .help("全部关闭")
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    Divider()
                }

                // 底部问题反馈入口 + 引擎状态条
                VStack(spacing: 0) {
                    Button {
                        store.showFeedbackSheet = true
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: "bubble.left.and.exclamationmark.bubble.right")
                                .font(.caption)
                                .foregroundColor(.accentColor)
                            Text("问题反馈 / 上传日志")
                                .font(.caption)
                                .foregroundColor(.primary)
                            Spacer()
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundColor(.secondary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .help("反馈问题并自动打包脱敏诊断日志")

                    Divider()

                    HStack(spacing: 8) {
                        Circle()
                            .fill(store.toolchainStatus.isCoreReady ? Color.green : Color.orange)
                            .frame(width: 8, height: 8)
                        Text(store.toolchainStatus.isCoreReady ? "HVF+Metal 就绪" : "待一键部署")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .lineLimit(1)
                        Spacer()
                        Button {
                            store.checkForUpdates(userInitiated: true)
                        } label: {
                            HStack(spacing: 3) {
                                if store.updateService.availableRelease != nil {
                                    Circle().fill(Color.accentColor).frame(width: 6, height: 6)
                                }
                                Text("v\(store.updateService.currentVersion)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundColor(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .help("点击检查 DroidBox 新版本")

                        Button {
                            ui.showCreateSheet = true
                        } label: {
                            Image(systemName: "plus.circle.fill")
                                .font(.system(size: 16))
                        }
                        .buttonStyle(.plain)
                        .help("新建安卓手机虚拟机")
                        .disabled(!store.toolchainStatus.isCoreReady)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 9)
                }
            }
            .navigationSplitViewColumnWidth(min: 220, ideal: 245, max: 290)
        } detail: {
            ZStack(alignment: .bottom) {
                VStack(spacing: 0) {
                    if store.updateService.shouldShowBanner, let rel = store.updateService.availableRelease {
                        UpdateBannerView(release: rel)
                        Divider()
                    }
                    if !store.toolchainStatus.isCoreReady || store.isInstallingToolchain {
                        SetupBannerView()
                        Divider()
                    }

                    Group {
                        switch store.selectedTab {
                        case .instances:
                            if let phys = store.selectedPhysicalDevice {
                                PhysicalDeviceDetailView(device: phys)
                            } else if let instance = store.selectedInstance {
                                InstanceDetailView(config: instance, onOpenCreateSheet: { ui.showCreateSheet = true })
                            } else {
                                emptyInstancesView
                            }
                        case .appStore:
                            AppSearchView()
                        case .traffic:
                            TrafficInspectorView(inspector: store.trafficInspector)
                        case .agentAPI:
                            AgentAPIView(server: store.agentAPIServer)
                        case .images:
                            ImageManagerView()
                        case .keymaps:
                            KeymapConfigView()
                        case .logs:
                            LogConsoleView()
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if let toast = store.toastMessage {
                    Text(toast)
                        .font(.system(size: 13, weight: .medium))
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(.ultraThickMaterial, in: Capsule())
                        .overlay(Capsule().stroke(Color.primary.opacity(0.12), lineWidth: 1))
                        .shadow(radius: 8)
                        .padding(.bottom, 18)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: store.toastMessage)
        }
        .sheet(isPresented: $ui.showCreateSheet) {
            CreateInstanceSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: $store.showFeedbackSheet) {
            FeedbackSheet()
                .environmentObject(store)
        }
        .sheet(isPresented: Binding(
            get: { store.updateService.showUpdateSheet },
            set: { store.updateService.showUpdateSheet = $0 }
        )) {
            UpdateSheet(updater: store.updateService)
                .environmentObject(store)
        }
        .frame(minWidth: 980, minHeight: 660)
    }

    private var emptyInstancesView: some View {
        VStack(spacing: 16) {
            Image(systemName: "iphone.gen3")
                .font(.system(size: 56))
                .foregroundStyle(.secondary)
            Text("还没有安卓手机实例")
                .font(.title2.bold())
            Text(store.toolchainStatus.isCoreReady
                 ? "点击下方按钮创建你的第一台原生 ARM64 真机安卓虚拟机（严格防平板误判）"
                 : "先点击上方「一键部署最新 Android 17 环境」，全自动下载并创建好首台纯净中文真机")
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 460)

            HStack(spacing: 12) {
                if !store.toolchainStatus.isCoreReady {
                    Button("一键部署最新 Android 17 纯净环境") {
                        store.runOneClickSetup(includeDefaultAndroid17: true)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(store.isInstallingToolchain)
                } else {
                    Button("新建安卓手机虚拟机") {
                        ui.showCreateSheet = true
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                }
            }
        }
        .padding(40)
    }

    private func statusColor(_ state: VMRuntimeState) -> Color {
        switch state {
        case .stopped: return .gray.opacity(0.5)
        case .starting, .stopping: return .orange
        case .running(_, _, let sandbox): return sandbox ? .purple : .green
        }
    }
}

struct UpdateBannerView: View {
    @EnvironmentObject var store: AppStore
    let release: AppReleaseInfo

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "arrow.down.app.fill")
                .font(.title3)
                .foregroundColor(.accentColor)
            VStack(alignment: .leading, spacing: 2) {
                Text("发现 DroidBox 新版本 v\(release.version)")
                    .font(.subheadline.bold())
                Text("当前版本 v\(store.updateService.currentVersion) · 支持一键校验更新并自动重启")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button("查看更新") {
                store.updateService.showUpdateSheet = true
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)

            Button {
                store.updateService.bannerDismissed = true
            } label: {
                Image(systemName: "xmark")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .buttonStyle(.plain)
            .help("本次暂不提示")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .background(Color.accentColor.opacity(0.09))
    }
}

struct SetupBannerView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: store.isInstallingToolchain ? "arrow.triangle.2.circlepath.circle.fill" : "sparkles")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text(store.isInstallingToolchain ? "正在全自动部署 DroidBox 原生 ARM64 环境..." : "首次使用：一键全自动部署免费安卓虚拟化引擎")
                        .font(.headline)
                    Text(store.isInstallingToolchain ? store.installStageText : "\(store.toolchainStatus.missingSummary) · 默认国内免梯直连（清华源 + 腾讯云 CDN），无需梯子与 Android Studio")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                if !store.isInstallingToolchain {
                    Picker("", selection: $store.downloadMirrorMode) {
                        ForEach(DownloadMirrorMode.allCases) { mode in
                            Text(mode == .chinaDirect ? "🇨🇳 国内免梯直连" : "🌐 官方源").tag(mode)
                        }
                    }
                    .frame(width: 150)

                    Button("仅装核心引擎") {
                        store.runOneClickSetup(includeDefaultAndroid17: false)
                    }
                    .buttonStyle(.bordered)
                    Button("一键部署 + Android 17 纯净真机") {
                        store.runOneClickSetup(includeDefaultAndroid17: true)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }

            if store.isInstallingToolchain {
                ProgressView(value: store.installProgress)
                    .progressViewStyle(.linear)
            }
        }
        .padding(14)
        .background(Color.accentColor.opacity(0.08))
    }
}

struct LogConsoleView: View {
    @EnvironmentObject var store: AppStore

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("实时运行日志")
                    .font(.headline)
                Spacer()
                Button {
                    store.showFeedbackSheet = true
                } label: {
                    Label("反馈问题 / 打包日志", systemImage: "paperplane")
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.small)
                Button("复制全部") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(store.logs.joined(separator: "\n"), forType: .string)
                    store.showToast("日志已复制到剪贴板")
                }
                Button("清空") {
                    store.logs.removeAll()
                }
            }
            .padding(12)

            Divider()

            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 4) {
                        ForEach(Array(store.logs.enumerated()), id: \.offset) { idx, line in
                            Text(line)
                                .font(.system(size: 11.5, design: .monospaced))
                                .textSelection(.enabled)
                                .foregroundColor(line.contains("❌") ? .red : (line.contains("✅") ? .green : .primary))
                                .id(idx)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: store.logs.count) { _, newCount in
                    if newCount > 0 {
                        proxy.scrollTo(newCount - 1, anchor: .bottom)
                    }
                }
            }
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}
