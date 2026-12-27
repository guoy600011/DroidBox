import SwiftUI
import UniformTypeIdentifiers
import AppKit

final class InstanceDetailUIState: ObservableObject {
    @Published var editableConfig: VMInstanceConfig
    @Published var isDropTargeted = false
    @Published var newSnapshotName = ""
    @Published var geoLat = "31.2304"
    @Published var geoLon = "121.4737"
    @Published var geoAddressQuery = ""
    @Published var geoResolvedLabel = ""
    @Published var isGeocoding = false
    @Published var quickTextToSend = ""
    @Published var batteryLevel = 78
    @Published var batteryCharging = false
    @Published var showDeleteConfirm = false
    @Published var showRenamePopover = false
    @Published var renameDraft = ""
    @Published var activeSubTab = 0

    init(config: VMInstanceConfig) {
        self.editableConfig = config
    }
}

struct InstanceDetailView: View {
    @EnvironmentObject var store: AppStore
    let config: VMInstanceConfig
    let onOpenCreateSheet: () -> Void

    @StateObject private var ui: InstanceDetailUIState

    init(config: VMInstanceConfig, onOpenCreateSheet: @escaping () -> Void) {
        self.config = config
        self.onOpenCreateSheet = onOpenCreateSheet
        _ui = StateObject(wrappedValue: InstanceDetailUIState(config: config))
    }

    private var state: VMRuntimeState {
        store.runtimeStates[config.id] ?? .stopped
    }

    private var isKeymapActiveForThis: Bool {
        store.keymapEngine.isActive && store.keymapTargetInstanceId == config.id
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                headerCard

                Picker("", selection: $ui.activeSubTab) {
                    Text("控制台 & 精装工具").tag(0)
                    Text("已装应用管理").tag(1)
                    Text("隐私沙箱 & 快照").tag(2)
                    Text("真机硬件 & 代理").tag(3)
                }
                .pickerStyle(.segmented)

                if ui.activeSubTab == 0 {
                    controlAndToolsSection
                } else if ui.activeSubTab == 1 {
                    installedAppsSection
                } else if ui.activeSubTab == 2 {
                    snapshotSandboxSection
                } else {
                    hardwareSettingsSection
                }
            }
            .padding(20)
        }
        .onChange(of: config) { _, newVal in
            ui.editableConfig = newVal
        }
        .confirmationDialog("确定删除「\(config.displayName)」吗？", isPresented: $ui.showDeleteConfirm, titleVisibility: .visible) {
            Button("永久删除磁盘数据", role: .destructive) {
                store.deleteInstance(config)
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("该虚拟机的所有应用与本地数据将被清空，此操作不可撤销。")
        }
    }

    // MARK: - 头部控制卡片

    private var headerCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 8) {
                        Text(config.displayName)
                            .font(.title2.bold())

                        Button {
                            ui.renameDraft = config.displayName
                            ui.showRenamePopover = true
                        } label: {
                            Image(systemName: "pencil")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .help("修改虚拟机名称")
                        .popover(isPresented: $ui.showRenamePopover) {
                            VStack(alignment: .leading, spacing: 10) {
                                Text("重命名虚拟机")
                                    .font(.headline)
                                TextField("输入新的名称（支持中文/英文）", text: $ui.renameDraft)
                                    .textFieldStyle(.roundedBorder)
                                    .onSubmit { commitRename() }
                                HStack {
                                    Spacer()
                                    Button("取消") { ui.showRenamePopover = false }
                                    Button("保存") { commitRename() }
                                        .buttonStyle(.borderedProminent)
                                        .disabled(ui.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                                }
                            }
                            .padding(14)
                            .frame(width: 270)
                        }

                        Text(state.statusLabel)
                            .font(.caption.bold())
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(state.isRunning ? (state.isSandboxMode ? Color.purple.opacity(0.2) : Color.green.opacity(0.2)) : Color.secondary.opacity(0.15))
                            .foregroundColor(state.isRunning ? (state.isSandboxMode ? .purple : .green) : .secondary)
                            .clipShape(Capsule())

                        // 防平板识别状态徽章
                        Label(
                            config.isPhoneFormFactorSafe ? "真机手机形态 (sw\(config.calculatedSmallestWidthDp)dp)" : "平板风险 (sw\(config.calculatedSmallestWidthDp)dp)",
                            systemImage: config.isPhoneFormFactorSafe ? "checkmark.shield.fill" : "exclamationmark.triangle.fill"
                        )
                        .font(.caption.weight(.medium))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(config.isPhoneFormFactorSafe ? Color.blue.opacity(0.14) : Color.orange.opacity(0.2))
                        .foregroundColor(config.isPhoneFormFactorSafe ? .blue : .orange)
                        .clipShape(Capsule())
                    }

                    Text("\(config.androidVersionLabel) · \(config.cpuCores)核 / \(config.ramMB / 1024)GB 内存 · \(config.customWidth)×\(config.customHeight) @ \(config.customDPI)DPI · \(config.carrierPreset.operatorName) · \(config.deviceManufacturer) \(config.deviceModel)")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }

                Spacer()

                HStack(spacing: 8) {
                    Button {
                        onOpenCreateSheet()
                    } label: {
                        Label("新建", systemImage: "plus")
                    }

                    Button {
                        store.cloneInstance(config)
                    } label: {
                        Label("克隆多开", systemImage: "doc.on.doc")
                    }
                    .disabled(state.isRunning || store.isBusyOperation)

                    Button(role: .destructive) {
                        ui.showDeleteConfirm = true
                    } label: {
                        Image(systemName: "trash")
                    }
                    .disabled(state.isRunning)
                }
            }

            Divider()

            HStack(spacing: 10) {
                if state == .starting {
                    ProgressView()
                        .controlSize(.small)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在启动 Android 系统，就绪后自动弹出并置顶手机画面…")
                            .font(.subheadline.bold())
                        Text("快速启动约 5–15 秒，首次开机或启用 Magisk 冷启动约 25–55 秒，请稍候")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()
                    Button(role: .destructive) {
                        store.stopInstance(config)
                    } label: {
                        Label("取消启动", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.bordered)
                } else if !state.isRunning {
                    Button {
                        store.startInstance(config, sandboxMode: false, coldBoot: false)
                    } label: {
                        Label("正常启动", systemImage: "play.fill")
                            .frame(minWidth: 100)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(state.isBusy || !store.toolchainStatus.isCoreReady)

                    Button {
                        store.startInstance(config, sandboxMode: true, coldBoot: false)
                    } label: {
                        Label("隐私沙箱启动 (阅后即焚)", systemImage: "lock.shield.fill")
                    }
                    .buttonStyle(.bordered)
                    .tint(.purple)
                    .controlSize(.large)
                    .disabled(state.isBusy || !store.toolchainStatus.isCoreReady)
                    .help("启动后不保存任何磁盘改动，关闭即彻底销毁所有运行痕迹与隐私数据")

                    Button("冷启动") {
                        store.startInstance(config, sandboxMode: false, coldBoot: true)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                    .disabled(state.isBusy || !store.toolchainStatus.isCoreReady)
                } else {
                    Button(role: .destructive) {
                        store.stopInstance(config)
                    } label: {
                        Label("关闭虚拟机", systemImage: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)

                    Button {
                        store.openCleanDisplay(for: config)
                    } label: {
                        Label("置顶显示手机画面", systemImage: "iphone")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)

                    Button {
                        store.toggleKeymap(for: config)
                    } label: {
                        Label(isKeymapActiveForThis ? "关闭手游键鼠映射" : "开启手游键鼠映射", systemImage: "gamecontroller.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(isKeymapActiveForThis ? .orange : .indigo)
                    .controlSize(.large)

                    if isKeymapActiveForThis {
                        Button {
                            store.toggleKeymapEditMode()
                        } label: {
                            Label(store.keymapEngine.isEditMode ? "保存键位" : "拖拽摆键", systemImage: "hand.draw")
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.large)
                    }
                }

                Spacer()

                if let serial = state.serial {
                    Text(serial)
                        .font(.system(size: 11, design: .monospaced))
                        .foregroundColor(.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 6))
                }
            }
        }
        .padding(16)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    // MARK: - 日常工具、APK 拖拽与手游辅助

    private var controlAndToolsSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            // 方案 1：一键精装美化横幅（告别毛坯房）
            HStack(spacing: 12) {
                Image(systemName: "wand.and.stars")
                    .font(.title2)
                    .foregroundColor(.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("一键精装美化（iPhone 无抽屉桌面 + 鼠标防误触）")
                        .font(.headline)
                    Text("自动安装零广告 iPhone 平铺桌面（无抽屉/不误触）、启用底部三键导航、隐藏复古测试壳、0.5x 极速动效并装好 Via 浏览器。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
                Button("✨ 一键精装美化") {
                    store.runOneClickBeautify(for: config, installViaBrowser: true, darkMode: true)
                }
                .buttonStyle(.borderedProminent)
                .disabled(!state.isRunning || store.isBusyOperation)
            }
            .padding(14)
            .background(Color.accentColor.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
            .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.accentColor.opacity(0.25), lineWidth: 1))

            // 商业模拟器级实体按键与录屏条
            GroupBox("手机实体按键 & 高清录屏 / 文本输入") {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 8) {
                        keyActionBtn("返回", icon: "chevron.backward", code: 4)
                        keyActionBtn("主页", icon: "house", code: 3)
                        keyActionBtn("多任务", icon: "square.on.square", code: 187)
                        keyActionBtn("音量+", icon: "speaker.plus", code: 24)
                        keyActionBtn("音量-", icon: "speaker.minus", code: 25)
                        keyActionBtn("锁屏", icon: "power", code: 26)

                        Spacer()

                        let isRec = store.recordingInstances.contains(config.id)
                        Button {
                            store.toggleScreenRecording(for: config)
                        } label: {
                            Label(isRec ? "停止录屏存桌面" : "高清录屏", systemImage: isRec ? "stop.circle.fill" : "record.circle")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(isRec ? .red : .pink)
                        .disabled(!state.isRunning)
                    }

                    HStack(spacing: 8) {
                        TextField("输入密码 / 网址 / 文本，一键发送到手机输入框或剪贴板...", text: $ui.quickTextToSend)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { sendQuickText() }
                        Button("发送文本") { sendQuickText() }
                            .disabled(!state.isRunning || ui.quickTextToSend.isEmpty)
                        Button("粘贴 Mac 剪贴板") {
                            if let clip = NSPasteboard.general.string(forType: .string), !clip.isEmpty, let s = state.serial {
                                Task {
                                    await store.adbService.sendTextToDevice(serial: s, text: clip) { l in Task { @MainActor in store.appendLog(l) } }
                                    await MainActor.run { store.showToast("📋 已发送 Mac 剪贴板到手机") }
                                }
                            }
                        }
                        .disabled(!state.isRunning)
                    }
                }
                .padding(.top, 4)
            }

            // APK 拖拽与文件互传区
            VStack(spacing: 10) {
                Image(systemName: ui.isDropTargeted ? "arrow.down.doc.fill" : "shippingbox.and.arrow.backward")
                    .font(.system(size: 32))
                    .foregroundColor(ui.isDropTargeted ? .accentColor : .secondary)
                Text("拖拽 APK 安装包或任意文件到此处")
                    .font(.headline)
                Text(state.isRunning
                     ? "拖入 .apk 自动静默安装并授权；拖入图片/视频/压缩包自动传送至手机「下载 (Download)」目录"
                     : "请先启动此虚拟机后再拖入 APK 或文件")
                    .font(.caption)
                    .foregroundColor(.secondary)

                Button("选择本地 APK / 文件...") {
                    pickFilesToInstall()
                }
                .disabled(!state.isRunning)
            }
            .frame(maxWidth: .infinity)
            .padding(22)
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

            // 实用控制网格
            GroupBox("真机控制与国内优化工具箱") {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 165), spacing: 10)], spacing: 10) {
                    toolButton("🛡 深度反检测抹痕", icon: "shield.lefthalf.filled", tint: .indigo) {
                        store.applyVMStealthHardeningNow(for: config)
                    }
                    toolButton("🛡 一键隐私权限防火墙", icon: "hand.raised.shield.fill", tint: .green) {
                        store.applyPrivacyFirewallNow(for: config)
                    }
                    toolButton("验证真机手机身份", icon: "iphone.badge.checkmark", tint: .blue) {
                        store.verifyPhoneIdentityNow(for: config)
                    }
                    toolButton("一键中文 + 消感叹号", icon: "globe.asia.australia.fill", tint: .green) {
                        store.applyChinaLocalizationNow(for: config)
                    }
                    toolButton("一键获取 ADB Root", icon: "lock.open.fill", tint: .orange) {
                        store.enableRoot(for: config)
                    }
                    toolButton("手机横屏 (玩手游)", icon: "rectangle.landscape.rotate", tint: .indigo) {
                        if let s = state.serial {
                            Task { await store.adbService.setScreenLandscape(serial: s, landscape: true) { l in Task { @MainActor in store.appendLog(l) } } }
                        }
                    }
                    toolButton("手机竖屏 / 自动旋转", icon: "rectangle.portrait.rotate", tint: .teal) {
                        if let s = state.serial {
                            Task { await store.adbService.enableAutoRotation(serial: s) { l in Task { @MainActor in store.appendLog(l) } } }
                        }
                    }
                    toolButton("高清截屏存桌面", icon: "camera.viewfinder", tint: .pink) {
                        if let s = state.serial {
                            Task {
                                if let url = await store.adbService.captureScreenshot(serial: s, displayName: config.displayName, onLog: { l in Task { @MainActor in store.appendLog(l) } }) {
                                    await MainActor.run { store.showToast("📸 截图已存至桌面：\(url.lastPathComponent)") }
                                }
                            }
                        }
                    }
                    toolButton("随机化 Android ID", icon: "person.badge.shield.checkmark", tint: .purple) {
                        if let s = state.serial {
                            Task {
                                if let newId = await store.adbService.randomizeAndroidID(serial: s, onLog: { l in Task { @MainActor in store.appendLog(l) } }) {
                                    await MainActor.run { store.showToast("🎭 新 Android ID: \(newId)") }
                                }
                            }
                        }
                    }
                    toolButton("一键断网离线隔离", icon: "wifi.slash", tint: .red) {
                        if let s = state.serial {
                            Task {
                                await store.adbService.setNetworkIsolated(serial: s, isolated: true) { l in Task { @MainActor in store.appendLog(l) } }
                                await MainActor.run { store.showToast("🔒 虚拟机已断网（沙箱离线隔离）") }
                            }
                        }
                    }
                    toolButton("恢复虚拟机网络", icon: "wifi", tint: .green) {
                        if let s = state.serial {
                            Task {
                                await store.adbService.setNetworkIsolated(serial: s, isolated: false) { l in Task { @MainActor in store.appendLog(l) } }
                                await MainActor.run { store.showToast("🌐 已恢复网络连接") }
                            }
                        }
                    }
                    toolButton("模拟摇一摇", icon: "iphone.radiowaves.left.and.right", tint: .cyan) {
                        if let s = state.serial {
                            Task {
                                await store.adbService.simulateShake(serial: s) { l in Task { @MainActor in store.appendLog(l) } }
                                await MainActor.run { store.showToast("📳 已触发手机摇一摇") }
                            }
                        }
                    }
                    toolButton("软重启刷新语言", icon: "arrow.clockwise", tint: .gray) {
                        if let s = state.serial {
                            Task {
                                await store.adbService.rebootDevice(serial: s)
                                await MainActor.run { store.showToast("正在重启安卓系统...") }
                            }
                        }
                    }
                }
                .padding(.top, 6)
            }

            // 模拟定位与电量
            GroupBox("虚拟 GPS 定位（支持手动输入任意地址） & 电池电量模拟") {
                VStack(alignment: .leading, spacing: 10) {
                    // 手动指定中文地址/地标一键定位
                    HStack(spacing: 8) {
                        TextField("输入任意城市、街道或地标（如：北京国贸、上海浦东机场、深圳科技园...）", text: $ui.geoAddressQuery)
                            .textFieldStyle(.roundedBorder)
                            .onSubmit { resolveAndApplyAddress() }
                        Button {
                            resolveAndApplyAddress()
                        } label: {
                            Label(ui.isGeocoding ? "解析中..." : "搜索并定位", systemImage: "location.magnifyingglass")
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!state.isRunning || ui.isGeocoding || ui.geoAddressQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                    }

                    if !ui.geoResolvedLabel.isEmpty {
                        Text("📍 当前已定位：\(ui.geoResolvedLabel)")
                            .font(.caption)
                            .foregroundColor(.green)
                    }

                    HStack(spacing: 10) {
                        TextField("纬度 (如 31.2304)", text: $ui.geoLat)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 130)
                        TextField("经度 (如 121.4737)", text: $ui.geoLon)
                            .textFieldStyle(.roundedBorder)
                            .frame(width: 130)
                        Button("按坐标定位") {
                            applyRawCoordinates(label: "自定义坐标")
                        }
                        .disabled(!state.isRunning)

                        Spacer()

                        Button("北京") { quickApplyCity("北京市", lat: 39.9042, lon: 116.4074) }.buttonStyle(.link)
                        Button("上海") { quickApplyCity("上海市", lat: 31.2304, lon: 121.4737) }.buttonStyle(.link)
                        Button("深圳") { quickApplyCity("深圳市", lat: 22.5431, lon: 114.0579) }.buttonStyle(.link)
                        Button("广州") { quickApplyCity("广州市", lat: 23.1291, lon: 113.2644) }.buttonStyle(.link)
                        Button("杭州") { quickApplyCity("杭州市", lat: 30.2741, lon: 120.1551) }.buttonStyle(.link)
                        Button("成都") { quickApplyCity("成都市", lat: 30.5728, lon: 104.0668) }.buttonStyle(.link)
                    }

                    Divider()

                    HStack(spacing: 12) {
                        Stepper("模拟电量：\(ui.batteryLevel)%", value: $ui.batteryLevel, in: 5...100, step: 5)
                            .frame(width: 170)
                        Toggle("充电中", isOn: $ui.batteryCharging)
                        Button("应用电量") {
                            if let s = state.serial {
                                Task {
                                    await store.adbService.setBatterySimulation(serial: s, level: ui.batteryLevel, charging: ui.batteryCharging) { l in Task { @MainActor in store.appendLog(l) } }
                                    await MainActor.run { store.showToast("🔋 模拟电量已生效") }
                                }
                            }
                        }
                        .disabled(!state.isRunning)

                        Divider().frame(height: 18)

                        Picker("虚拟运营商", selection: $ui.editableConfig.carrierPreset) {
                            ForEach(CarrierPreset.allCases) { c in
                                Text(c.rawValue).tag(c)
                            }
                        }
                        .frame(width: 240)
                        Button("保存运营商 (重启生效)") {
                            store.switchCarrierNow(for: config, carrier: ui.editableConfig.carrierPreset)
                        }
                        Spacer()
                    }
                }
                .padding(.top, 4)
            }
        }
    }

    // MARK: - 已装应用管理（我的应用）

    private var installedAppsSection: some View {
        GroupBox("手机内已安装的第三方应用") {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("管理当前手机已装 App：一键启动、强停、清缓存或卸载。需要新软件请切到左侧「搜索安装 App」。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                    Spacer()
                    Button {
                        Task { await store.refreshInstalledApps(for: config) }
                    } label: {
                        Label("刷新列表", systemImage: "arrow.clockwise")
                    }
                    .disabled(!state.isRunning)
                }

                let apps = store.installedAppsByInstance[config.id] ?? []
                if !state.isRunning {
                    Text("启动该虚拟机后即可查看和管理已安装的应用。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .padding(.vertical, 12)
                } else if apps.isEmpty {
                    VStack(spacing: 8) {
                        Text("尚未检测到第三方应用（或点击右上角刷新）。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        Button("去「搜索安装 App」装软件") {
                            store.selectedTab = .appStore
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 16)
                } else {
                    ForEach(apps) { app in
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
                                store.openInstalledApp(packageName: app.packageName, displayName: app.packageName, on: config)
                            }
                            Button("强停") {
                                if let s = state.serial {
                                    Task { await store.adbService.forceStopApp(serial: s, packageName: app.packageName) { l in Task { @MainActor in store.appendLog(l) } } }
                                }
                            }
                            Button("清缓存") {
                                if let s = state.serial {
                                    Task {
                                        await store.adbService.clearAppData(serial: s, packageName: app.packageName) { l in Task { @MainActor in store.appendLog(l) } }
                                        await MainActor.run { store.showToast("🧹 已清除 \(app.packageName) 数据") }
                                    }
                                }
                            }
                            Button("卸载", role: .destructive) {
                                if let s = state.serial {
                                    Task {
                                        _ = await store.adbService.uninstallApp(serial: s, packageName: app.packageName) { l in Task { @MainActor in store.appendLog(l) } }
                                        await store.refreshInstalledApps(for: config)
                                    }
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
        .onAppear {
            if state.isRunning {
                Task { await store.refreshInstalledApps(for: config) }
            }
        }
    }

    // MARK: - 隐私沙箱与快照管理

    private var snapshotSandboxSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("阅后即焚隐私沙箱工作流") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. 正常启动虚拟机，完成中文设置并装好常用基础软件后，点击下方「保存为纯净基线快照」。")
                    Text("2. 以后测试可疑 APK 或需要隐私隔离时，点击顶部「隐私沙箱启动 (阅后即焚)」。")
                    Text("3. 虚拟机将秒级从纯净快照启动，退出时自动丢弃所有改动，不留任何木马、缓存或账号痕迹。")
                }
                .font(.caption)
                .foregroundColor(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.top, 4)
            }

            GroupBox("快照列表与即时回滚") {
                VStack(alignment: .leading, spacing: 12) {
                    HStack {
                        TextField("输入新快照名称（仅英文/数字/下划线）", text: $ui.newSnapshotName)
                            .textFieldStyle(.roundedBorder)
                        Button("保存新快照") {
                            store.saveSnapshot(for: config, name: ui.newSnapshotName)
                            ui.newSnapshotName = ""
                        }
                        .disabled(!state.isRunning || ui.newSnapshotName.trimmingCharacters(in: .whitespaces).isEmpty)

                        Button("保存纯净基线快照 (\(config.cleanSnapshotName))") {
                            store.saveSnapshot(for: config, name: config.cleanSnapshotName)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.purple)
                        .disabled(!state.isRunning)

                        Button {
                            Task { await store.refreshSnapshots(for: config) }
                        } label: {
                            Image(systemName: "arrow.clockwise")
                        }
                        .disabled(!state.isRunning)
                    }

                    let snapshots = store.snapshotsByInstance[config.id] ?? []
                    if !state.isRunning {
                        Text("启动虚拟机后可实时管理、创建与秒级回滚快照。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 10)
                    } else if snapshots.isEmpty {
                        Text("暂无已保存的快照。建议点击右侧按钮创建一个纯净基线快照。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                            .padding(.vertical, 10)
                    } else {
                        ForEach(snapshots) { snap in
                            HStack {
                                Image(systemName: snap.isCleanBaseline ? "lock.shield.fill" : "camera.aperture")
                                    .foregroundColor(snap.isCleanBaseline ? .purple : .accentColor)
                                VStack(alignment: .leading, spacing: 2) {
                                    HStack(spacing: 6) {
                                        Text(snap.name).font(.headline)
                                        if snap.isCleanBaseline {
                                            Text("隐私沙箱基线")
                                                .font(.caption2.bold())
                                                .padding(.horizontal, 6)
                                                .padding(.vertical, 2)
                                                .background(Color.purple.opacity(0.18), in: Capsule())
                                                .foregroundColor(.purple)
                                        }
                                    }
                                    Text("\(snap.sizeText) · \(snap.dateText)")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }
                                Spacer()
                                Button("立即回滚") {
                                    store.loadSnapshot(for: config, name: snap.name)
                                }
                                Button("删除", role: .destructive) {
                                    store.deleteSnapshot(for: config, name: snap.name)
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
    }

    // MARK: - 真机硬件与高级设置

    private var hardwareSettingsSection: some View {
        VStack(alignment: .leading, spacing: 14) {
            GroupBox("硬件性能与真机手机身份设置（修改后下次启动生效）") {
                Form {
                    TextField("实例名称", text: $ui.editableConfig.displayName)

                    Stepper("CPU 核心数：\(ui.editableConfig.cpuCores) 核", value: $ui.editableConfig.cpuCores, in: 2...8)
                    Stepper("运行内存：\(ui.editableConfig.ramMB) MB (\(ui.editableConfig.ramMB / 1024) GB)", value: $ui.editableConfig.ramMB, in: 2048...8192, step: 1024)
                    Stepper("内部存储空间：\(ui.editableConfig.diskSizeMB / 1024) GB", value: $ui.editableConfig.diskSizeMB, in: 8192...65536, step: 4096)

                    Picker("真机屏幕规格", selection: $ui.editableConfig.screenPreset) {
                        ForEach(DeviceScreenPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }
                    .onChange(of: ui.editableConfig.screenPreset) { _, newPreset in
                        ui.editableConfig.customWidth = newPreset.width
                        ui.editableConfig.customHeight = newPreset.height
                        ui.editableConfig.customDPI = newPreset.dpi
                    }

                    HStack {
                        TextField("宽", value: $ui.editableConfig.customWidth, format: .number)
                            .frame(width: 80)
                        Text("×")
                        TextField("高", value: $ui.editableConfig.customHeight, format: .number)
                            .frame(width: 80)
                        Text("DPI:")
                        TextField("DPI", value: $ui.editableConfig.customDPI, format: .number)
                            .frame(width: 70)
                        Text("→ sw\(ui.editableConfig.calculatedSmallestWidthDp)dp")
                            .font(.caption.bold())
                            .foregroundColor(ui.editableConfig.isPhoneFormFactorSafe ? .green : .orange)
                    }

                    Toggle("强制真机手机形态防平板误判（sw<540dp + GSM 蜂窝基带 + 竖屏启动）", isOn: $ui.editableConfig.enforcePhoneIdentity)
                    Toggle("开启 Vulkan 高帧率硬件加速（手游推荐）", isOn: $ui.editableConfig.enableVulkan)
                    Toggle("开机自动应用国内优化（简体中文、北京时间、消除 Wi-Fi 感叹号）", isOn: $ui.editableConfig.enableChinaLocalization)
                    Toggle("启用 Magisk Root 内核挂载（关闭 = 纯净无 Root 日常机）", isOn: $ui.editableConfig.enableMagiskRoot)
                    if ui.editableConfig.enableMagiskRoot && !ui.editableConfig.systemImagePackage.contains("playstore") {
                        let apiVer = ui.editableConfig.systemImagePackage
                            .split(separator: ";").dropFirst().first
                            .map { String($0).replacingOccurrences(of: "android-", with: "") } ?? ""
                        if !apiVer.isEmpty && !store.toolchainStatus.patchedMagiskAPIs.contains(apiVer) {
                            HStack(spacing: 8) {
                                Image(systemName: "info.circle.fill")
                                    .foregroundColor(.orange)
                                Text("尚未生成 API \(apiVer) 的 Magisk 内核镜像，启动后点击右侧按钮可一键下载并自动修补。")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                Button(store.isInstallingMagisk ? "修补中..." : "一键修补 Magisk") {
                                    store.installAndPatchMagisk(for: config)
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .disabled(store.isInstallingMagisk || !(store.runtimeStates[config.id]?.isRunning ?? false))
                            }
                        }
                    }
                    Toggle("允许 Root 可写系统分区 (-writable-system)", isOn: $ui.editableConfig.enableWritableSystem)
                    Toggle("默认断网离线沙箱模式", isOn: $ui.editableConfig.isolateNetwork)

                    Picker("虚拟 SIM 卡运营商", selection: $ui.editableConfig.carrierPreset) {
                        ForEach(CarrierPreset.allCases) { carrier in
                            Text(carrier.rawValue).tag(carrier)
                        }
                    }

                    TextField("设备厂商 (如 Xiaomi / OnePlus / Google)", text: $ui.editableConfig.deviceManufacturer)
                    TextField("设备型号 (如 24129PN74C / Pixel 9 Pro)", text: $ui.editableConfig.deviceModel)
                    TextField("独立 HTTP 代理 (可选，如 127.0.0.1:7890)", text: $ui.editableConfig.httpProxy)

                    HStack {
                        TextField("自定义第三方开源 system.img / GSI 路径 (可选留空)", text: $ui.editableConfig.customSystemImagePath)
                        Button("浏览...") {
                            let panel = NSOpenPanel()
                            panel.canChooseFiles = true
                            panel.canChooseDirectories = false
                            if panel.runModal() == .OK, let url = panel.url {
                                ui.editableConfig.customSystemImagePath = url.path
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }

            HStack {
                Spacer()
                Button("保存硬件与身份配置") {
                    store.updateInstanceConfig(ui.editableConfig)
                }
                .buttonStyle(.borderedProminent)
                .disabled(state.isRunning)
            }
        }
    }

    private func keyActionBtn(_ title: String, icon: String, code: Int) -> some View {
        Button {
            if let s = state.serial {
                Task { await store.adbService.sendKeyEvent(serial: s, keyCode: code) }
            }
        } label: {
            Label(title, systemImage: icon)
                .font(.caption)
        }
        .buttonStyle(.bordered)
        .controlSize(.small)
        .disabled(!state.isRunning)
    }

    private func resolveAndApplyAddress() {
        guard let s = state.serial else { return }
        let query = ui.geoAddressQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty else { return }
        ui.isGeocoding = true
        Task {
            defer { Task { @MainActor in ui.isGeocoding = false } }
            do {
                let res = try await store.adbService.geocodeAddress(query)
                await MainActor.run {
                    ui.geoLat = String(format: "%.6f", res.latitude)
                    ui.geoLon = String(format: "%.6f", res.longitude)
                    ui.geoResolvedLabel = "\(res.formattedAddress) (\(ui.geoLat), \(ui.geoLon))"
                }
                _ = await store.adbService.setGeoLocation(serial: s, latitude: res.latitude, longitude: res.longitude) { l in
                    Task { @MainActor in store.appendLog(l) }
                }
                await MainActor.run { store.showToast("📍 已定位到：\(res.formattedAddress)") }
            } catch {
                await MainActor.run { store.showToast("❌ 地址解析失败：\(error.localizedDescription)") }
            }
        }
    }

    private func quickApplyCity(_ name: String, lat: Double, lon: Double) {
        ui.geoLat = String(format: "%.4f", lat)
        ui.geoLon = String(format: "%.4f", lon)
        ui.geoAddressQuery = name
        applyRawCoordinates(label: name)
    }

    private func applyRawCoordinates(label: String) {
        guard let s = state.serial, let lat = Double(ui.geoLat), let lon = Double(ui.geoLon) else { return }
        Task {
            _ = await store.adbService.setGeoLocation(serial: s, latitude: lat, longitude: lon) { l in
                Task { @MainActor in store.appendLog(l) }
            }
            await MainActor.run {
                ui.geoResolvedLabel = "\(label) (\(ui.geoLat), \(ui.geoLon))"
                store.showToast("📍 已更新定位：\(label)")
            }
        }
    }

    private func commitRename() {
        let newName = ui.renameDraft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !newName.isEmpty else { return }
        store.renameInstance(config, to: newName)
        ui.showRenamePopover = false
    }

    private func sendQuickText() {
        guard let s = state.serial, !ui.quickTextToSend.isEmpty else { return }
        let text = ui.quickTextToSend
        ui.quickTextToSend = ""
        Task {
            await store.adbService.sendTextToDevice(serial: s, text: text) { l in Task { @MainActor in store.appendLog(l) } }
            await MainActor.run { store.showToast("⌨️ 文本已发送至手机") }
        }
    }

    private func toolButton(_ title: String, icon: String, tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: icon)
                    .foregroundColor(tint)
                    .frame(width: 18)
                Text(title)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.08), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .disabled(!state.isRunning)
        .opacity(state.isRunning ? 1.0 : 0.48)
    }

    private func pickFilesToInstall() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.title = "选择要安装的 APK 或传输的文件"
        if panel.runModal() == .OK {
            store.installAPKs(urls: panel.urls, for: config)
        }
    }

    private func handleDrop(providers: [NSItemProvider]) -> Bool {
        var found = false
        for provider in providers {
            if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                found = true
                provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier, options: nil) { item, _ in
                    if let data = item as? Data, let url = URL(dataRepresentation: data, relativeTo: nil) {
                        Task { @MainActor in
                            store.installAPKs(urls: [url], for: config)
                        }
                    } else if let url = item as? URL {
                        Task { @MainActor in
                            store.installAPKs(urls: [url], for: config)
                        }
                    }
                }
            }
        }
        return found
    }
}
