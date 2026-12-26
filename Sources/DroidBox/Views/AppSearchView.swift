import SwiftUI

/// 应用搜索与安装目标（同时支持 USB/无线物理真机与运行中虚拟机）
private struct AppInstallTarget: Identifiable, Equatable {
    var id: String { serial }
    let serial: String
    let displayName: String
    let isPhysical: Bool
}

struct AppSearchView: View {
    @EnvironmentObject var store: AppStore

    private let quickTagsChina = ["Via浏览器", "酷安", "TapTap", "微信", "哔哩哔哩", "抖音", "小红书", "高德地图", "王者荣耀", "搜狗输入法"]
    private let quickTagsFDroid = ["F-Droid", "Termux", "Fennec", "fcitx5", "VLC", "LocalSend"]

    private var availableTargets: [AppInstallTarget] {
        var list: [AppInstallTarget] = []
        // 优先列出已就绪的物理真机
        for dev in store.physicalDevices where dev.isReady {
            list.append(AppInstallTarget(serial: dev.serial, displayName: "📱 真机 · \(dev.displayName)", isPhysical: true))
        }
        for inst in store.instances {
            if let serial = store.runtimeStates[inst.id]?.serial {
                list.append(AppInstallTarget(serial: serial, displayName: "🖥 虚拟机 · \(inst.displayName)", isPhysical: false))
            }
        }
        return list
    }

    private var activeTarget: AppInstallTarget? {
        if let hit = availableTargets.first(where: { $0.serial == store.appSearchTargetSerial }) {
            return hit
        }
        return availableTargets.first
    }

    private var installedAppsMap: [String: ADBService.InstalledAppInfo] {
        guard let target = activeTarget,
              let list = store.installedAppsBySerial[target.serial] else {
            return [:]
        }
        return Dictionary(uniqueKeysWithValues: list.map { ($0.packageName, $0) })
    }

    var body: some View {
        VStack(spacing: 0) {
            // 顶部搜索与目标设备栏
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text("应用搜索与一键安装（64位 6线程加速）")
                            .font(.title2.bold())
                        Text("免梯直连搜索国内应用、手游与开源精品，优先匹配 64 位 arm64-v8a 纯净直链，支持一键装入物理真机或虚拟机。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    if let target = activeTarget {
                        HStack(spacing: 8) {
                            Picker("安装到设备", selection: $store.appSearchTargetSerial) {
                                ForEach(availableTargets) { t in
                                    Text(t.displayName).tag(t.serial)
                                }
                            }
                            .frame(width: 240)
                            .onAppear {
                                if store.appSearchTargetSerial.isEmpty || !availableTargets.contains(where: { $0.serial == store.appSearchTargetSerial }) {
                                    store.appSearchTargetSerial = target.serial
                                }
                                Task { await store.refreshInstalledApps(forSerial: target.serial) }
                            }

                            Button {
                                Task {
                                    await store.refreshInstalledApps(forSerial: target.serial)
                                    await checkUpdatesForInstalledResults()
                                    store.showToast("已刷新「\(target.displayName)」的已安装应用与版本状态")
                                }
                            } label: {
                                Image(systemName: "arrow.clockwise")
                            }
                            .buttonStyle(.bordered)
                            .help("刷新目标设备已安装应用与版本状态")
                        }
                    } else {
                        Label("请先插入真机或启动一台虚拟机后再安装", systemImage: "exclamationmark.triangle.fill")
                            .font(.caption.bold())
                            .foregroundColor(.orange)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.orange.opacity(0.14), in: Capsule())
                    }
                }

                HStack(spacing: 10) {
                    Picker("", selection: $store.appSearchSource) {
                        ForEach(AppSearchSource.allCases) { src in
                            Text(src.rawValue).tag(src)
                        }
                    }
                    .frame(width: 230)

                    TextField("输入应用或手游名称（如：小红书、微信、Via浏览器、酷安、哔哩哔哩...）", text: $store.appSearchQuery)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit { performSearch() }

                    Button {
                        performSearch()
                    } label: {
                        Label(store.isSearchingApps ? "搜索中..." : "搜索", systemImage: "magnifyingglass")
                            .frame(minWidth: 72)
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(store.isSearchingApps || store.appSearchQuery.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                // 装机必备快捷搜索标签
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        Text("常用快搜：")
                            .font(.caption)
                            .foregroundColor(.secondary)
                        let tags = store.appSearchSource == .chinaMainstream ? quickTagsChina : quickTagsFDroid
                        ForEach(tags, id: \.self) { tag in
                            Button(tag) {
                                store.appSearchQuery = tag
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
            if store.isSearchingApps {
                VStack(spacing: 12) {
                    ProgressView()
                    Text("正在免梯直连检索应用...").foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let err = store.appSearchErrorMessage {
                VStack(spacing: 10) {
                    Image(systemName: "wifi.exclamationmark")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text(err).foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if store.appSearchResults.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "square.grid.2x2.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.secondary)
                    Text("搜索任意 App，一键装进你的真机或纯净虚拟机")
                        .font(.headline)
                    Text("已自动启用 64 位 arm64-v8a 优先匹配与 6 线程高速下载；切换其他侧栏页签也不会丢失搜索记录与下载进度。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVStack(spacing: 10) {
                        ForEach(store.appSearchResults) { app in
                            appRowCard(app)
                        }
                    }
                    .padding(18)
                }
            }
        }
        .onAppear {
            if let target = activeTarget {
                if store.appSearchTargetSerial.isEmpty || !availableTargets.contains(where: { $0.serial == store.appSearchTargetSerial }) {
                    store.appSearchTargetSerial = target.serial
                }
                Task {
                    await store.refreshInstalledApps(forSerial: target.serial)
                    await checkUpdatesForInstalledResults()
                }
            }
        }
        .onChange(of: store.appSearchTargetSerial) { _, _ in
            if let target = activeTarget {
                Task {
                    await store.refreshInstalledApps(forSerial: target.serial)
                    await checkUpdatesForInstalledResults()
                }
            }
        }
        .onChange(of: availableTargets.map(\.serial)) { _, _ in
            if let first = availableTargets.first, !availableTargets.contains(where: { $0.serial == store.appSearchTargetSerial }) {
                store.appSearchTargetSerial = first.serial
            }
            if let target = activeTarget {
                Task {
                    await store.refreshInstalledApps(forSerial: target.serial)
                    await checkUpdatesForInstalledResults()
                }
            }
        }
    }

    private func appRowCard(_ app: AppSearchResult) -> some View {
        let isInstalling = store.installingAppPackages.contains(app.packageName)
        let statusText = store.appInstallStatusText[app.packageName]
        let progress = store.appDownloadProgress[app.packageName] ?? 0
        let installedInfo = installedAppsMap[app.packageName]
        let isInstalled = (installedInfo != nil)
        let remoteVer = store.appLatestVersionByPackage[app.packageName]

        // 仅当远端最新版本号严格大于本地已装版本号时才显示「更新」，已是最新版只显示「打开」
        let availableUpdateVersion: String? = {
            guard let local = installedInfo?.versionName, !local.isEmpty,
                  let remote = remoteVer, !remote.isEmpty else {
                return nil
            }
            return UpdateService.compareSemanticVersions(remote, local) > 0 ? remote : nil
        }()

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
                HStack(spacing: 10) {
                    VStack(alignment: .trailing, spacing: 4) {
                        ProgressView(value: min(max(progress, 0.02), 1.0))
                            .progressViewStyle(.linear)
                            .frame(width: 145)
                        Text(statusText ?? "下载安装中...")
                            .font(.caption2.monospacedDigit())
                            .foregroundColor(.accentColor)
                            .lineLimit(1)
                    }
                    Button("取消") {
                        store.cancelAppDownload(packageName: app.packageName)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
            } else if isInstalled {
                HStack(spacing: 8) {
                    if let newVer = availableUpdateVersion {
                        Button {
                            guard let target = activeTarget else { return }
                            store.downloadAndInstallApp(app, toSerial: target.serial, targetName: target.displayName, isUpdate: true)
                        } label: {
                            Label("更新 v\(newVer)", systemImage: "arrow.triangle.2.circlepath")
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                        .disabled(activeTarget == nil)
                        .help("检测到新版本 v\(newVer)，点击下载纯净 64 位 APK 覆盖更新")
                    }

                    Button {
                        guard let target = activeTarget else { return }
                        store.openInstalledApp(packageName: app.packageName, displayName: app.name, serial: target.serial, targetName: target.displayName)
                    } label: {
                        Label("打开", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(activeTarget == nil)
                }
            } else {
                Button {
                    guard let target = activeTarget else {
                        store.showToast("请先插入真机或启动一台虚拟机，再一键安装 App")
                        return
                    }
                    store.downloadAndInstallApp(app, toSerial: target.serial, targetName: target.displayName, isUpdate: false)
                } label: {
                    Label("下载并安装", systemImage: "arrow.down.circle")
                }
                .buttonStyle(.borderedProminent)
                .disabled(activeTarget == nil)
            }
        }
        .padding(12)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.primary.opacity(0.08), lineWidth: 1))
    }

    private func performSearch() {
        let q = store.appSearchQuery.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        store.isSearchingApps = true
        store.appSearchErrorMessage = nil

        Task {
            do {
                let items = try await store.appStoreService.searchApps(query: q, source: store.appSearchSource)
                store.appSearchResults = items
                if items.isEmpty {
                    store.appSearchErrorMessage = "未找到「\(q)」相关应用，可以换个关键词或切换上方搜索源试试"
                } else {
                    await checkUpdatesForInstalledResults()
                }
            } catch {
                store.appSearchErrorMessage = error.localizedDescription
            }
            store.isSearchingApps = false
        }
    }

    /// 仅针对搜索结果中「已安装到当前目标设备」的 App 静默查询远端最新版本号，确认真有新版才展示「更新」按钮
    private func checkUpdatesForInstalledResults() async {
        let installedSet = Set(installedAppsMap.keys)
        let toCheck = store.appSearchResults.filter { installedSet.contains($0.packageName) }
        guard !toCheck.isEmpty else { return }

        await withTaskGroup(of: (String, String?).self) { group in
            for app in toCheck {
                let pkg = app.packageName
                let src = app.source
                let service = store.appStoreService
                group.addTask {
                    let ver = await service.fetchLatestVersionName(packageName: pkg, source: src)
                    return (pkg, ver)
                }
            }
            for await (pkg, ver) in group {
                if let ver, !ver.isEmpty {
                    store.appLatestVersionByPackage[pkg] = ver
                }
            }
        }
    }
}
