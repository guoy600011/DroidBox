import SwiftUI

final class AppSearchUIState: ObservableObject {
    @Published var query: String = ""
    @Published var source: AppSearchSource = .chinaMainstream
    @Published var results: [AppSearchResult] = []
    @Published var isSearching: Bool = false
    @Published var errorMessage: String?
    @Published var targetInstanceId: String = ""
}

struct AppSearchView: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var ui = AppSearchUIState()

    private let quickTagsChina = ["Via浏览器", "酷安", "TapTap", "微信", "哔哩哔哩", "抖音", "小红书", "高德地图", "王者荣耀", "搜狗输入法"]
    private let quickTagsFDroid = ["F-Droid", "Termux", "Fennec", "fcitx5", "VLC", "LocalSend"]

    private var runningInstances: [VMInstanceConfig] {
        store.instances.filter { store.runtimeStates[$0.id]?.isRunning == true }
    }

    private var activeTargetInstance: VMInstanceConfig? {
        if let hit = runningInstances.first(where: { $0.id == ui.targetInstanceId }) {
            return hit
        }
        return runningInstances.first
    }

    private var installedAppsMap: [String: ADBService.InstalledAppInfo] {
        guard let target = activeTargetInstance,
              let list = store.installedAppsByInstance[target.id] else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.packageName, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部搜索与目标手机栏
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("应用搜索与一键安装")
                            .font(.title2.bold())
                        Text("免梯直连搜索国内应用、手游与开源精品，自动下载纯净本体 APK（拦截捆绑包）并一键装入手机。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    if let target = activeTargetInstance {
                        HStack(spacing: 8) {
                            Picker("安装到手机", selection: $ui.targetInstanceId) {
                                ForEach(runningInstances) { inst in
                                    Text("📱 \(inst.displayName)").tag(inst.id)
                                }
                            }
                            .frame(width: 210)
                            .onAppear {
                                if ui.targetInstanceId.isEmpty { ui.targetInstanceId = target.id }
                                Task { await store.refreshInstalledApps(for: target) }
                            }

                            Button {
                                Task {
                                    await store.refreshInstalledApps(for: target)
                                    store.showToast("已刷新「\(target.displayName)」的已安装应用状态")
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .help("刷新目标手机已安装应用状态")
                        }
                    } else {
                        Label("请先启动一台虚拟机后再安装", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.bold())
                            .foregroundColor(.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }

                HStack(spacing: 10) {
                    Picker("", selection: $ui.source) {
                        ForEach(AppSearchSource.allCases) { src in
                            Text(src.rawValue).tag(src)
                        }
                    }
                    .frame(width: 230)

                    TextField("输入应用或手游名称（如：微信、Via浏览器、酷安、原神...）", text: $ui.query)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { performSearch() }

                    Button {
                        performSearch()
                    } label: {
                        Label(ui.isSearching ? "搜索中..." : "搜索", systemImage: "magnifyingglass")
                            .frame(minWidth: 72)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(ui.isSearching || ui.query.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                // 装机必备快捷搜索标签
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text("常用快搜：")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        let tags = ui.source == .chinaMainstream ? quickTagsChina : quickTagsFDroid
                        ForEach(tags, id: \.self) { tag in
                            Button(tag) {
                                ui.query = tag
                                performSearch()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                    }
                }
            }
            .padding(18)

            Divider()

            // 搜索结果区域
            if ui.isSearching {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在免梯直连检索应用...").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = ui.errorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(err).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if ui.results.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.secondary)
                    Text("搜索任意 App，一键装进你的纯净安卓手机")
                        .font(.headline)
                    Text("推荐新机先点上方「Via浏览器」或「酷安 / TapTap」，装好后即可告别系统自带的毛坯测试浏览器。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(ui.results) { app in
                            appRowCard(app)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .onAppear {
            if let target = activeTargetInstance {
                if ui.targetInstanceId.isEmpty { ui.targetInstanceId = target.id }
                Task { await store.refreshInstalledApps(for: target) }
            }
        }
        .onChange(of: ui.targetInstanceId) { _, _ in
            if let target = activeTargetInstance {
                Task { await store.refreshInstalledApps(for: target) }
            }
        }
        .onChange(of: runningInstances.count) { _, _ in
            if let first = runningInstances.first, !runningInstances.contains(where: { $0.id == ui.targetInstanceId }) {
                ui.targetInstanceId = first.id
            }
            if let target = activeTargetInstance {
                Task { await store.refreshInstalledApps(for: target) }
            }
        }
    }

    private func appRowCard(_ app: AppSearchResult) -> some View {
        let isInstalling = store.installingAppPackages.contains(app.packageName)
        let statusText = store.appInstallStatusText[app.packageName]
        let installedInfo = installedAppsMap[app.packageName]
        let isInstalled = (installedInfo != nil)

        return HStack(spacing: 14) {
            AsyncImage(url: URL(string: app.iconURL)) { phase in
                switch phase {
                case .success(let img):
                    img.resizable().scaledToFill()
                default:
                    ZStack {
                        RoundedRectangle(cornerRadius: 12)
                            .fill(Color.secondary.opacity(0.15))
                        Image(systemName: "app.fill")
                            .font(.title2)
                            .foregroundColor(.secondary)
                    }
                }
            }
            .frame(width: 48, height: 48)
            .clipShape(RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 8) {
                    Text(app.name)
                        .font(.headline)

                    if let installed = installedInfo {
                        let verSuffix = installed.versionName.isEmpty ? "" : " v\(installed.versionName)"
                        Label("已安装\(verSuffix)", systemImage: "checkmark.circle.fill")
                            .font(.caption2.bold())
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color.green.opacity(0.16), in: Capsule())
                            .foregroundColor(.green)
                    }

                    if !app.metaText.isEmpty {
                        Text(app.metaText)
                            .font(.caption2)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.12), in: Capsule())
                            .foregroundColor(.secondary)
                    }
                }
                Text(app.summary)
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(2)
                Text(app.packageName)
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundColor(.secondary.opacity(0.75))
            }

            Spacer()

            if isInstalling {
                HStack(spacing: 8) {
                    ProgressView().controlSize(.small)
                    Text(statusText ?? "下载安装中...")
                        .font(.caption)
                        .foregroundColor(.accentColor)
                }
            } else if isInstalled {
                HStack(spacing: 8) {
                    Button {
                        guard let target = activeTargetInstance else { return }
                        store.openInstalledApp(packageName: app.packageName, displayName: app.name, on: target)
                    } label: {
                        Label("打开", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(activeTargetInstance == nil)

                    Button {
                        guard let target = activeTargetInstance else { return }
                        store.downloadAndInstallApp(app, to: target, isUpdate: true)
                    } label: {
                        Label("更新", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .buttonStyle(.bordered)
                    .disabled(activeTargetInstance == nil)
                    .help("重新拉取最新纯净版 APK 覆盖更新")
                }
            } else {
                Button {
                    guard let target = activeTargetInstance else {
                        store.showToast("请先启动一台虚拟机，再一键安装 App")
                        return
                    }
                    store.downloadAndInstallApp(app, to: target, isUpdate: false)
                } label: {
                    Label("下载并安装", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(activeTargetInstance == nil)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func performSearch() {
        let q = ui.query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        ui.isSearching = true
        ui.errorMessage = nil

        Task {
            do {
                let items = try await store.appStoreService.searchApps(query: q, source: ui.source)
                ui.results = items
                if items.isEmpty {
                    ui.errorMessage = "未找到「\(q)」相关应用，可以换个关键词或切换上方搜索源试试"
                }
            } catch {
                ui.errorMessage = error.localizedDescription
            }
            ui.isSearching = false
        }
    }
}
