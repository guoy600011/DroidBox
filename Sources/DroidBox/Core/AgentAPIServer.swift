import Foundation
import Network
import Security
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

/// 单条 AI 操控接口审计日志
struct AgentAPICallLog: Identifiable, Equatable {
    let id = UUID()
    let timestamp: String
    let method: String
    let path: String
    let statusCode: Int
    let durationMs: Int
    let detail: String
}

/// UI 控件树节点（解析自 uiautomator dump XML，已自动计算精确中心坐标）
struct UIElementNode: Codable {
    let index: Int
    let text: String
    let contentDesc: String
    let resourceId: String
    let className: String
    let packageName: String
    let clickable: Bool
    let scrollable: Bool
    let editable: Bool
    let checked: Bool
    let focused: Bool
    let bounds: [Int]      // [x1, y1, x2, y2]
    let center: [Int]      // [cx, cy]
}

/// 轻量级 Android uiautomator XML 解析器
private final class UITreeXMLParser: NSObject, XMLParserDelegate {
    private var nodes: [UIElementNode] = []
    private let compactOnly: Bool
    private var seq = 0

    init(compactOnly: Bool) {
        self.compactOnly = compactOnly
    }

    func parse(xmlData: Data) -> [UIElementNode] {
        let parser = XMLParser(data: xmlData)
        parser.delegate = self
        parser.parse()
        return nodes
    }

    func parser(
        _ parser: XMLParser,
        didStartElement elementName: String,
        namespaceURI: String?,
        qualifiedName qName: String?,
        attributes attributeDict: [String: String] = [:]
    ) {
        guard elementName == "node" else { return }
        let text = (attributeDict["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let desc = (attributeDict["content-desc"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        let resId = attributeDict["resource-id"] ?? ""
        let cls = attributeDict["class"] ?? ""
        let pkg = attributeDict["package"] ?? ""
        let clickable = attributeDict["clickable"] == "true"
        let scrollable = attributeDict["scrollable"] == "true"
        let editable = cls.lowercased().contains("edittext") || attributeDict["focusable"] == "true" && cls.lowercased().contains("edit")
        let checked = attributeDict["checked"] == "true"
        let focused = attributeDict["focused"] == "true"
        let boundsStr = attributeDict["bounds"] ?? ""

        guard let bounds = parseBounds(boundsStr), bounds.count == 4 else { return }
        let width = bounds[2] - bounds[0]
        let height = bounds[3] - bounds[1]
        if width <= 0 || height <= 0 { return }

        // compact 模式过滤纯布局容器空节点，大幅降低 AI Token 消耗
        if compactOnly && text.isEmpty && desc.isEmpty && !clickable && !scrollable && !editable {
            return
        }

        let cx = (bounds[0] + bounds[2]) / 2
        let cy = (bounds[1] + bounds[3]) / 2
        let shortCls = cls.split(separator: ".").last.map(String.init) ?? cls
        let shortResId = resId.split(separator: "/").last.map(String.init) ?? resId

        nodes.append(UIElementNode(
            index: seq,
            text: text,
            contentDesc: desc,
            resourceId: shortResId,
            className: shortCls,
            packageName: pkg,
            clickable: clickable,
            scrollable: scrollable,
            editable: editable,
            checked: checked,
            focused: focused,
            bounds: bounds,
            center: [cx, cy]
        ))
        seq += 1
    }

    private func parseBounds(_ raw: String) -> [Int]? {
        // 格式: [x1,y1][x2,y2]
        let nums = raw
            .replacingOccurrences(of: "][", with: ",")
            .replacingOccurrences(of: "[", with: "")
            .replacingOccurrences(of: "]", with: "")
            .split(separator: ",")
            .compactMap { Int($0) }
        return nums.count == 4 ? nums : nil
    }
}

/// 本地 AI Agent 双模控制 HTTP API 服务（默认关闭；仅显式开启后监听，强 Bearer Token 鉴权）
/// 支持真机 USB / 无线真机 + 虚拟机双引擎自动路由，默认启用免 Root 内核级 `uinput` 拟人化触控（无 INJECTED 标记）
@MainActor
final class AgentAPIServer: ObservableObject {
    @Published var isRunning: Bool = false
    @Published var port: Int = 18900
    @Published var allowLAN: Bool = false
    @Published var autoStartOnLaunch: Bool = false {
        didSet { UserDefaults.standard.set(autoStartOnLaunch, forKey: autoStartDefaultsKey) }
    }
    @Published var humanizedInput: Bool = true {
        didSet { UserDefaults.standard.set(humanizedInput, forKey: humanizedDefaultsKey) }
    }
    @Published var preferPhysicalDevice: Bool = true {
        didSet { UserDefaults.standard.set(preferPhysicalDevice, forKey: preferPhysicalDefaultsKey) }
    }
    @Published var bearerToken: String = ""
    @Published var statusText: String = "已关闭（默认不监听任何端口）"
    @Published var recentCalls: [AgentAPICallLog] = []

    let touchEngine = HumanizedTouchEngine()

    private var listener: NWListener?
    private let networkQueue = DispatchQueue(label: "com.droidbox.agentapi", qos: .userInitiated)
    private let tokenFileURL = DroidBoxPaths.appSupportRoot.appendingPathComponent("agent_api_token")
    private let portDefaultsKey = "droidbox.agentapi.port"
    private let lanDefaultsKey = "droidbox.agentapi.allowLAN"
    private let autoStartDefaultsKey = "droidbox.agentapi.autoStartOnLaunch"
    private let humanizedDefaultsKey = "droidbox.agentapi.humanizedInput"
    private let preferPhysicalDefaultsKey = "droidbox.agentapi.preferPhysicalDevice"

    private weak var store: AppStore?

    init() {
        let savedPort = UserDefaults.standard.integer(forKey: portDefaultsKey)
        if savedPort >= 1024 && savedPort <= 65535 {
            self.port = savedPort
        }
        self.allowLAN = UserDefaults.standard.bool(forKey: lanDefaultsKey)
        self.autoStartOnLaunch = UserDefaults.standard.bool(forKey: autoStartDefaultsKey)
        if UserDefaults.standard.object(forKey: humanizedDefaultsKey) != nil {
            self.humanizedInput = UserDefaults.standard.bool(forKey: humanizedDefaultsKey)
        }
        if UserDefaults.standard.object(forKey: preferPhysicalDefaultsKey) != nil {
            self.preferPhysicalDevice = UserDefaults.standard.bool(forKey: preferPhysicalDefaultsKey)
        }
        self.bearerToken = loadOrCreateToken()
    }

    func bindStore(_ store: AppStore) {
        self.store = store
    }

    var localEndpointURL: String {
        "http://127.0.0.1:\(port)"
    }

    var lanEndpointURL: String? {
        guard let ip = Self.detectPrimaryLANIPv4() else { return nil }
        return "http://\(ip):\(port)"
    }

    func start(onLog: @escaping @Sendable (String) -> Void) {
        stop()
        let clampedPort = max(1024, min(65535, port))
        port = clampedPort
        UserDefaults.standard.set(clampedPort, forKey: portDefaultsKey)
        UserDefaults.standard.set(allowLAN, forKey: lanDefaultsKey)

        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(clampedPort)) else {
            statusText = "端口号无效：\(clampedPort)"
            return
        }

        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            if !allowLAN {
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: .ipv4(.loopback), port: nwPort)
            }
            let newListener = allowLAN
                ? try NWListener(using: params, on: nwPort)
                : try NWListener(using: params)

            newListener.stateUpdateHandler = { [weak self] newState in
                Task { @MainActor in
                    guard let self else { return }
                    switch newState {
                    case .ready:
                        self.isRunning = true
                        let bindLabel = self.allowLAN
                            ? "局域网 + 本机 (0.0.0.0:\(clampedPort))"
                            : "仅本机回环 (127.0.0.1:\(clampedPort))"
                        self.statusText = "运行中 · \(bindLabel)"
                        onLog("🤖 本地 AI Agent 操控接口已启动：\(bindLabel)（已启用 Bearer Token 鉴权）")
                    case .failed(let err):
                        self.isRunning = false
                        self.statusText = "启动失败：\(err.localizedDescription)"
                        onLog("❌ AI 操控接口启动失败：\(err.localizedDescription)")
                    case .cancelled:
                        self.isRunning = false
                        self.statusText = "已关闭（默认不监听任何端口）"
                    default:
                        break
                    }
                }
            }

            newListener.newConnectionHandler = { [weak self] conn in
                guard let self else {
                    conn.cancel()
                    return
                }
                self.handleConnection(conn, onLog: onLog)
            }
            newListener.start(queue: networkQueue)
            listener = newListener
        } catch {
            isRunning = false
            statusText = "监听端口 \(clampedPort) 失败：\(error.localizedDescription)"
            onLog("❌ AI 操控接口监听失败：\(error.localizedDescription)")
        }
    }

    func stop() {
        listener?.cancel()
        listener = nil
        touchEngine.stopAll()
        isRunning = false
        statusText = "已关闭（默认不监听任何端口）"
    }

    deinit {
        listener?.cancel()
        touchEngine.stopAll()
    }

    func regenerateToken() {
        let newToken = Self.generateSecureHexToken(byteCount: 32)
        saveToken(newToken)
        bearerToken = newToken
    }

    func clearLogs() {
        recentCalls.removeAll()
    }

    /// 生成可直接粘贴发给 Muse / AI Agent 的精简接入文档（含真实地址、Token、真机优先与视觉抗风控策略）
    func buildAgentPromptGuide() -> String {
        let endpoint = (allowLAN ? (lanEndpointURL ?? localEndpointURL) : localEndpointURL)
        return """
        # DroidBox AI 手机操控接口接入说明（真机 + 虚拟机双引擎 · 拟人触控版）

        - **服务地址**：`\(endpoint)`
        - **鉴权请求头**（所有 `/v1/*` 接口必填）：`Authorization: Bearer \(bearerToken)`
        - **风控与读屏核心策略（重要）**：
          1. **视觉读屏优先**：操作出行、电商、社交等强风控 App 时，**优先使用 `GET /v1/screenshot?format=jpeg&maxWidth=720` 视觉读屏**，尽量少调或不调 `/v1/ui-tree`（避免高频拉起 `uiautomator` 增加自动化暴露特征）。
          2. **内核级拟人触控与环境抹痕已自动启用**：所有 `/v1/tap` 与 `/v1/swipe` 均自动通过免 Root 内核 `uinput` 触摸屏通道注入（正数 `deviceId`、无 `INJECTED` 标记），自带随机落点偏移、真实压感曲线、按压驻留、三次贝塞尔弧线滑动与触屏微震动。建议每次点击间隔 1–3 秒，有元素框时可传 `bounds: [x1,y1,x2,y2]`。
          3. **环境自检与多设备选择**：可调用 `GET /v1/devices` 与 `GET /v1/device-health` 查看当前在线手机及环境体检评分（若有直连物理真机则默认优先路由）。

        ## 可用接口清单
        1. `GET /health` — 连通性检查（无需鉴权）
        2. `GET /v1/devices` — 查询所有在线真机（USB/无线）与虚拟机、屏幕分辨率、风控等级与当前前台应用
        3. `GET /v1/device-health?serial=...` — 实时防风控环境体检（硬件/GPU/签名/传感器/Root/内核触控通道评分）
        4. `GET /v1/screenshot?format=jpeg&maxWidth=720` — 获取手机实时高清画面（推荐主控，支持 `format=png|jpeg|base64`，响应头 `X-Screen-Width`/`X-Screen-Height` 为真实物理像素）
        5. `GET /v1/ui-tree?serial=...&compact=true` — 导出页面控件树与中心坐标（无强风控场景或纯文字列表辅助使用）
        6. `POST /v1/tap` — 拟人点击/长按，JSON: `{"x": 540, "y": 1200, "bounds": [420,1150,660,1250], "normalized": false, "longPressMs": 0, "humanized": true}`
        7. `POST /v1/swipe` — 拟人贝塞尔曲线滑动，JSON: `{"x1": 540, "y1": 1800, "x2": 540, "y2": 600, "durationMs": 320, "humanized": true}`
        8. `POST /v1/key` — 按键，JSON: `{"key": "back" | "home" | "recents" | "enter" | "delete" | "wakeup"}`
        9. `POST /v1/text` — 智能输入文本（ASCII 拟人节律键入 + 中文/Emoji 剪贴板粘贴），JSON: `{"text": "北京到上海机票", "clearFirst": false, "submit": true}`
        10. `GET /v1/apps` — 列出已安装第三方应用包名与版本号
        11. `POST /v1/app/launch` — 启动应用或打开链接，JSON: `{"package": "com.example.app"}` 或 `{"uri": "https://..."}`
        12. `POST /v1/app/stop` — 停止应用，JSON: `{"package": "com.example.app"}`
        13. `POST /v1/app/install` — 安装 APK，JSON: `{"apkPath": "/path/to/app.apk"}` 或 `{"url": "https://.../app.apk"}`

        ## 快速自检示例
        ```bash
        curl -H "Authorization: Bearer \(bearerToken)" "\(endpoint)/v1/devices"
        ```
        """
    }

    // MARK: - HTTP 连接与请求解析

    private nonisolated func handleConnection(_ conn: NWConnection, onLog: @escaping @Sendable (String) -> Void) {
        conn.start(queue: networkQueue)
        receiveHTTPRequest(on: conn, buffer: Data()) { [weak self] requestData in
            guard let self, let requestData else {
                conn.cancel()
                return
            }
            Task { @MainActor in
                let responseData = await self.processRawHTTP(requestData, onLog: onLog)
                conn.send(content: responseData, completion: .contentProcessed { _ in
                    conn.cancel()
                })
            }
        }
    }

    private nonisolated func receiveHTTPRequest(
        on conn: NWConnection,
        buffer: Data,
        completion: @escaping @Sendable (Data?) -> Void
    ) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] chunk, _, isComplete, error in
            guard let self else { completion(nil); return }
            if error != nil {
                completion(buffer.isEmpty ? nil : buffer)
                return
            }
            var acc = buffer
            if let chunk { acc.append(chunk) }

            // 限制单次 HTTP 请求体最大 2MB，防止异常内存占用
            if acc.count > 2 * 1024 * 1024 {
                completion(nil)
                return
            }

            if let headerEnd = acc.range(of: Data("\r\n\r\n".utf8)) {
                let headerBytes = acc[..<headerEnd.lowerBound]
                let headerStr = String(data: headerBytes, encoding: .utf8) ?? ""
                var expectedContentLength = 0
                for line in headerStr.components(separatedBy: "\r\n") {
                    if line.lowercased().hasPrefix("content-length:") {
                        let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                        expectedContentLength = Int(val) ?? 0
                        break
                    }
                }
                let bodyLen = acc.count - headerEnd.upperBound
                if bodyLen >= expectedContentLength || isComplete {
                    completion(acc)
                    return
                }
            } else if isComplete {
                completion(acc.isEmpty ? nil : acc)
                return
            }

            self.receiveHTTPRequest(on: conn, buffer: acc, completion: completion)
        }
    }

    private struct ParsedHTTPRequest {
        let method: String
        let path: String
        let query: [String: String]
        let headers: [String: String] // lowercased keys
        let body: Data
    }

    private func parseHTTPRequest(_ raw: Data) -> ParsedHTTPRequest? {
        guard let sep = raw.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        let headData = raw[..<sep.lowerBound]
        let bodyData = raw[sep.upperBound...]
        guard let headStr = String(data: headData, encoding: .utf8) else { return nil }
        let lines = headStr.components(separatedBy: "\r\n")
        guard let reqLine = lines.first else { return nil }
        let parts = reqLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let comps = URLComponents(string: "http://localhost" + rawTarget)
        let path = comps?.path ?? rawTarget
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] {
            query[item.name] = item.value ?? ""
        }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = String(line[..<colon]).trimmingCharacters(in: .whitespaces).lowercased()
                let v = String(line[line.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        return ParsedHTTPRequest(method: method, path: path, query: query, headers: headers, body: Data(bodyData))
    }

    // MARK: - 路由分发与鉴权

    private func processRawHTTP(_ raw: Data, onLog: @escaping @Sendable (String) -> Void) async -> Data {
        let start = Date()
        guard let req = parseHTTPRequest(raw) else {
            return makeJSONResponse(status: 400, payload: ["ok": false, "error": "Malformed HTTP request"])
        }

        // 1. 公开健康检查（不返回设备敏感信息）
        if req.method == "GET" && req.path == "/health" {
            let ver = (Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String) ?? "1.5.3"
            return makeJSONResponse(status: 200, payload: [
                "ok": true,
                "service": "DroidBox Agent API",
                "version": ver,
                "humanizedInput": humanizedInput,
                "preferPhysicalDevice": preferPhysicalDevice
            ])
        }

        // 2. 强 Bearer Token 鉴权（常量时间比对）
        let authHeader = req.headers["authorization"] ?? ""
        let expectedAuth = "Bearer \(bearerToken)"
        guard Self.constantTimeEquals(authHeader, expectedAuth) else {
            recordCall(method: req.method, path: req.path, status: 401, start: start, detail: "鉴权失败 (Token 缺失或错误)")
            return makeJSONResponse(status: 401, payload: ["ok": false, "error": "Unauthorized: missing or invalid Bearer token"])
        }

        // 3. 解析 JSON 请求体（若有）
        let jsonBody: [String: Any] = {
            guard !req.body.isEmpty,
                  let obj = try? JSONSerialization.jsonObject(with: req.body) as? [String: Any] else {
                return [:]
            }
            return obj
        }()

        // 4. 路由执行
        let (statusCode, responseData, detail) = await dispatchAuthorized(req: req, body: jsonBody, onLog: onLog)
        recordCall(method: req.method, path: req.path, status: statusCode, start: start, detail: detail)
        return responseData
    }

    private func dispatchAuthorized(
        req: ParsedHTTPRequest,
        body: [String: Any],
        onLog: @escaping @Sendable (String) -> Void
    ) async -> (Int, Data, String) {
        let adb = DroidBoxPaths.adbPath.path
        guard FileManager.default.isExecutableFile(atPath: adb) else {
            return (503, makeJSONResponse(status: 503, payload: ["ok": false, "error": "ADB toolchain not ready"]), "ADB 未就绪")
        }

        switch (req.method, req.path) {
        case ("GET", "/v1/devices"):
            return await handleListDevices()

        case ("GET", "/v1/device-health"):
            guard let target = await resolveTargetDevice(req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleDeviceHealth(device: target)

        case ("GET", "/v1/ui-tree"):
            guard let serial = await resolveTargetSerial(req.query["serial"]) else {
                return noDeviceResponse()
            }
            let compact = (req.query["compact"] ?? "true").lowercased() != "false"
            let includeRaw = (req.query["raw"] ?? "false").lowercased() == "true"
            return await handleUITree(serial: serial, compact: compact, includeRaw: includeRaw)

        case ("GET", "/v1/screenshot"):
            guard let serial = await resolveTargetSerial(req.query["serial"]) else {
                return noDeviceResponse()
            }
            let format = (req.query["format"] ?? "png").lowercased()
            let maxWidth = Int(req.query["maxWidth"] ?? "0") ?? 0
            let quality = Double(req.query["quality"] ?? "0.78") ?? 0.78
            return await handleScreenshot(serial: serial, format: format, maxWidth: maxWidth, quality: quality)

        case ("POST", "/v1/tap"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleTap(serial: serial, body: body)

        case ("POST", "/v1/swipe"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleSwipe(serial: serial, body: body)

        case ("POST", "/v1/key"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleKey(serial: serial, body: body)

        case ("POST", "/v1/text"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleText(serial: serial, body: body, onLog: onLog)

        case ("GET", "/v1/apps"):
            guard let serial = await resolveTargetSerial(req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleListApps(serial: serial)

        case ("POST", "/v1/app/launch"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleLaunchApp(serial: serial, body: body, onLog: onLog)

        case ("POST", "/v1/app/stop"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleStopApp(serial: serial, body: body, onLog: onLog)

        case ("POST", "/v1/app/install"):
            guard let serial = await resolveTargetSerial((body["serial"] as? String) ?? req.query["serial"]) else {
                return noDeviceResponse()
            }
            return await handleInstallApp(serial: serial, body: body, onLog: onLog)

        default:
            return (404, makeJSONResponse(status: 404, payload: ["ok": false, "error": "Unknown endpoint: \(req.method) \(req.path)"]), "未知端点")
        }
    }

    // MARK: - 具体端点实现

    private func handleListDevices() async -> (Int, Data, String) {
        let adbService = store?.adbService ?? ADBService()
        let connected = await adbService.listConnectedDevices()
        let defaultSerial = pickDefaultSerial(from: connected)
        var devices: [[String: Any]] = []

        for dev in connected where dev.isReady {
            var displayName = dev.displayName
            var avdName = ""
            if !dev.isPhysical {
                avdName = await adbService.getAVDName(serial: dev.serial) ?? ""
                displayName = store?.instances.first(where: { $0.id == avdName })?.displayName ?? (avdName.isEmpty ? dev.serial : avdName)
            }
            let (w, h, dpi, rot) = await fetchScreenMetricsAndRotation(serial: dev.serial)
            let focus = await fetchCurrentFocus(serial: dev.serial)
            var item: [String: Any] = [
                "serial": dev.serial,
                "kind": dev.kind.rawValue,
                "isPhysical": dev.isPhysical,
                "riskLevel": dev.isPhysical ? "low_real_device" : "high_emulator",
                "recommended": dev.serial == defaultSerial,
                "avdName": avdName,
                "displayName": displayName,
                "manufacturer": dev.manufacturer,
                "model": dev.model,
                "androidVersion": dev.androidVersion,
                "width": w,
                "height": h,
                "dpi": dpi,
                "rotation": rot,
                "currentFocus": focus
            ]
            if let bat = dev.batteryLevel {
                item["batteryLevel"] = bat
            }
            devices.append(item)
        }
        let physCount = devices.filter { ($0["isPhysical"] as? Bool) == true }.count
        return (200, makeJSONResponse(status: 200, payload: [
            "ok": true,
            "defaultSerial": defaultSerial ?? "",
            "humanizedInput": humanizedInput,
            "preferPhysicalDevice": preferPhysicalDevice,
            "devices": devices
        ]), "发现 \(devices.count) 台在线设备（含 \(physCount) 台真机）")
    }

    private func handleDeviceHealth(device: ConnectedAndroidDevice) async -> (Int, Data, String) {
        let adbService = store?.adbService ?? ADBService()
        let report = await adbService.auditDeviceAntiBotHealth(
            serial: device.serial,
            isPhysical: device.isPhysical,
            touchEngine: touchEngine
        )
        let encoder = JSONEncoder()
        if let raw = try? encoder.encode(report),
           var dict = (try? JSONSerialization.jsonObject(with: raw)) as? [String: Any] {
            dict["ok"] = true
            return (200, makeJSONResponse(status: 200, payload: dict), "\(device.serial) 风控体检 \(report.score)分 (\(report.touchEngineTier))")
        }
        return (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": "Failed to encode audit report"]), "体检编码失败")
    }

    private func handleUITree(serial: String, compact: Bool, includeRaw: Bool) async -> (Int, Data, String) {
        let adb = DroidBoxPaths.adbPath.path
        let dumpPath = "/data/local/tmp/droidbox_agent_ui.xml"
        let dumpRes = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "uiautomator dump \(dumpPath) >/dev/null 2>&1 && cat \(dumpPath) && rm -f \(dumpPath)"])
        let (w, h, dpi) = await fetchScreenMetrics(serial: serial)
        let focus = await fetchCurrentFocus(serial: serial)

        guard dumpRes.isSuccess, let xmlStart = dumpRes.stdout.range(of: "<?xml") ?? dumpRes.stdout.range(of: "<hierarchy") else {
            return (200, makeJSONResponse(status: 200, payload: [
                "ok": true,
                "serial": serial,
                "screen": ["width": w, "height": h, "dpi": dpi],
                "currentFocus": focus,
                "uiTreeEmpty": true,
                "hint": "当前页面无法导出控件树（可能处于锁屏、动画、Flutter/Canvas 或受反自动化限制），请调用 GET /v1/screenshot?format=jpeg&maxWidth=720 使用视觉识别。",
                "elements": []
            ]), "\(serial) 控件树为空（已提示切换视觉）")
        }

        let cleanXML = String(dumpRes.stdout[xmlStart.lowerBound...])
        let xmlData = Data(cleanXML.utf8)
        let parsed = UITreeXMLParser(compactOnly: compact).parse(xmlData: xmlData)

        let encoder = JSONEncoder()
        let nodesJSON: Any = (try? JSONSerialization.jsonObject(with: encoder.encode(parsed))) ?? []
        var payload: [String: Any] = [
            "ok": true,
            "serial": serial,
            "screen": ["width": w, "height": h, "dpi": dpi],
            "currentFocus": focus,
            "count": parsed.count,
            "uiTreeEmpty": parsed.isEmpty,
            "elements": nodesJSON
        ]
        if parsed.isEmpty {
            payload["hint"] = "页面未解析出可交互元素，建议调用 GET /v1/screenshot?format=jpeg&maxWidth=720 结合视觉识别。"
        }
        if includeRaw {
            payload["rawXml"] = cleanXML
        }
        return (200, makeJSONResponse(status: 200, payload: payload), "\(serial) 返回 \(parsed.count) 个控件节点")
    }

    private func handleScreenshot(serial: String, format: String, maxWidth: Int, quality: Double) async -> (Int, Data, String) {
        let adb = DroidBoxPaths.adbPath.path
        let pngData = await captureRawPNG(adbPath: adb, serial: serial)
        guard let pngData, !pngData.isEmpty else {
            return (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": "Failed to capture screenshot via adb"]), "截屏失败")
        }

        let (origW, origH, _) = await fetchScreenMetrics(serial: serial)
        let clampedQuality = max(0.3, min(1.0, quality))

        // 按需缩放 / 转 JPEG 压缩（适合 AI 视觉模型高速读取）
        let (outData, outMime, outW, outH): (Data, String, Int, Int) = {
            let wantJPEG = (format == "jpeg" || format == "jpg" || format == "base64")
            let needResize = maxWidth > 0 && maxWidth < origW
            if !wantJPEG && !needResize {
                return (pngData, "image/png", origW, origH)
            }
            if let transformed = Self.transformImage(pngData: pngData, asJPEG: wantJPEG, maxWidth: maxWidth, quality: clampedQuality) {
                return transformed
            }
            return (pngData, "image/png", origW, origH)
        }()

        if format == "base64" {
            return (200, makeJSONResponse(status: 200, payload: [
                "ok": true,
                "serial": serial,
                "width": origW,
                "height": origH,
                "imageWidth": outW,
                "imageHeight": outH,
                "mimeType": outMime,
                "bytes": outData.count,
                "base64": outData.base64EncodedString()
            ]), "\(serial) 视觉截图 base64 (\(outW)x\(outH), \(outData.count / 1024)KB)")
        }

        let resp = makeBinaryResponse(
            status: 200,
            contentType: outMime,
            body: outData,
            extraHeaders: [
                "X-Device-Serial": serial,
                "X-Screen-Width": "\(origW)",
                "X-Screen-Height": "\(origH)",
                "X-Image-Width": "\(outW)",
                "X-Image-Height": "\(outH)"
            ]
        )
        return (200, resp, "\(serial) 视觉截图 \(outMime) (\(outW)x\(outH), \(outData.count / 1024)KB)")
    }

    private func handleTap(serial: String, body: [String: Any]) async -> (Int, Data, String) {
        let boundsArr: [Int]? = (body["bounds"] as? [Any])?.compactMap { numberValue($0).map { Int($0.rounded()) } }
        let validBounds: [Int]? = (boundsArr?.count == 4) ? boundsArr : nil

        let rawX: Double
        let rawY: Double
        if let bx = numberValue(body["x"]), let by = numberValue(body["y"]) {
            rawX = bx
            rawY = by
        } else if let b = validBounds {
            rawX = Double(b[0] + b[2]) * 0.5
            rawY = Double(b[1] + b[3]) * 0.5
        } else {
            return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Missing numeric x/y or bounds"]), "缺少坐标")
        }

        let normalized = (body["normalized"] as? Bool) ?? false
        let (w, h, _, rot) = await fetchScreenMetricsAndRotation(serial: serial)
        let px = normalized ? (rawX * Double(w)) : rawX
        let py = normalized ? (rawY * Double(h)) : rawY
        let longPressMs = Int(numberValue(body["longPressMs"]) ?? 0)
        let useHumanized = (body["humanized"] as? Bool) ?? humanizedInput

        let result = await touchEngine.performTap(
            serial: serial,
            x: px,
            y: py,
            bounds: normalized ? nil : validBounds,
            screenWidth: w,
            screenHeight: h,
            rotation: rot,
            longPressMs: longPressMs,
            humanized: useHumanized
        )
        if result.success && useHumanized && serial.hasPrefix("emulator-") {
            let adbService = store?.adbService ?? ADBService()
            Task { await adbService.emitTouchVibrationImpulse(serial: serial) }
        }
        guard result.success else {
            return (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": "Touch injection failed", "engine": result.engine]), "点击失败")
        }
        return (200, makeJSONResponse(status: 200, payload: [
            "ok": true,
            "serial": serial,
            "x": result.actualX,
            "y": result.actualY,
            "engine": result.engine,
            "humanized": useHumanized
        ]), "\(serial) \(result.detail)")
    }

    private func handleSwipe(serial: String, body: [String: Any]) async -> (Int, Data, String) {
        guard let rx1 = numberValue(body["x1"]), let ry1 = numberValue(body["y1"]),
              let rx2 = numberValue(body["x2"]), let ry2 = numberValue(body["y2"]) else {
            return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Missing numeric x1/y1/x2/y2"]), "缺少滑动坐标")
        }
        let normalized = (body["normalized"] as? Bool) ?? false
        let (w, h, _, rot) = await fetchScreenMetricsAndRotation(serial: serial)
        let x1 = normalized ? (rx1 * Double(w)) : rx1
        let y1 = normalized ? (ry1 * Double(h)) : ry1
        let x2 = normalized ? (rx2 * Double(w)) : rx2
        let y2 = normalized ? (ry2 * Double(h)) : ry2
        let dur = max(80, min(3500, Int(numberValue(body["durationMs"]) ?? 320)))
        let useHumanized = (body["humanized"] as? Bool) ?? humanizedInput

        let result = await touchEngine.performSwipe(
            serial: serial,
            x1: x1, y1: y1, x2: x2, y2: y2,
            screenWidth: w,
            screenHeight: h,
            rotation: rot,
            durationMs: dur,
            humanized: useHumanized
        )
        if result.success && useHumanized && serial.hasPrefix("emulator-") {
            let adbService = store?.adbService ?? ADBService()
            Task { await adbService.emitTouchVibrationImpulse(serial: serial) }
        }
        guard result.success else {
            return (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": "Swipe injection failed", "engine": result.engine]), "滑动失败")
        }
        return (200, makeJSONResponse(status: 200, payload: [
            "ok": true,
            "serial": serial,
            "engine": result.engine,
            "humanized": useHumanized
        ]), "\(serial) \(result.detail)")
    }

    private func handleKey(serial: String, body: [String: Any]) async -> (Int, Data, String) {
        let keyCode: Int
        if let intCode = numberValue(body["key"]) {
            keyCode = Int(intCode)
        } else if let name = (body["key"] as? String)?.lowercased().trimmingCharacters(in: .whitespacesAndNewlines) {
            let map: [String: Int] = [
                "home": 3, "back": 4, "enter": 66, "search": 84,
                "delete": 67, "del": 67, "backspace": 67,
                "tab": 61, "escape": 111, "esc": 111,
                "recents": 187, "app_switch": 187,
                "power": 26, "wakeup": 224, "sleep": 223,
                "volume_up": 24, "volume_down": 25, "paste": 279
            ]
            guard let mapped = map[name] else {
                return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Unsupported key name: \(name)"]), "无效按键 \(name)")
            }
            keyCode = mapped
        } else {
            return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Missing key field"]), "缺少按键")
        }

        let res = await ShellRunner.run(executable: DroidBoxPaths.adbPath.path, arguments: ["-s", serial, "shell", "input", "keyevent", "\(keyCode)"])
        guard res.isSuccess else {
            return (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": res.combinedOutput]), "按键失败")
        }
        return (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "keyCode": keyCode]), "\(serial) keyevent \(keyCode)")
    }

    private func handleText(serial: String, body: [String: Any], onLog: @escaping @Sendable (String) -> Void) async -> (Int, Data, String) {
        guard let text = body["text"] as? String, !text.isEmpty else {
            return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Missing non-empty text"]), "缺少文本")
        }
        let clearFirst = (body["clearFirst"] as? Bool) ?? false
        let submit = (body["submit"] as? Bool) ?? false
        let adb = DroidBoxPaths.adbPath.path

        if clearFirst {
            // Ctrl+A 全选 + Backspace 清空当前输入框
            _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input keycombination 113 29 && input keyevent 67"])
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        let adbService = store?.adbService ?? ADBService()
        let methodUsed = await adbService.inputTextSmart(
            serial: serial,
            text: text,
            autoPasteUnicode: true,
            humanizedTyping: humanizedInput,
            onLog: onLog
        )

        if submit {
            try? await Task.sleep(nanoseconds: UInt64.random(in: 120_000_000...240_000_000))
            _ = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "input", "keyevent", "66"])
        }

        return (200, makeJSONResponse(status: 200, payload: [
            "ok": true,
            "serial": serial,
            "method": methodUsed,
            "submitted": submit
        ]), "\(serial) 输入文本 (\(text.count) 字, \(methodUsed))")
    }

    private func handleListApps(serial: String) async -> (Int, Data, String) {
        let adbService = store?.adbService ?? ADBService()
        let apps = await adbService.listInstalledUserApps(serial: serial)
        let list = apps.map { ["package": $0.packageName, "versionName": $0.versionName, "apkPath": $0.apkPath] }
        return (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "count": list.count, "apps": list]), "\(serial) 已装 \(list.count) 个应用")
    }

    private func handleLaunchApp(serial: String, body: [String: Any], onLog: @escaping @Sendable (String) -> Void) async -> (Int, Data, String) {
        let adb = DroidBoxPaths.adbPath.path
        if let uri = (body["uri"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !uri.isEmpty {
            let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "am", "start", "-a", "android.intent.action.VIEW", "-d", uri])
            guard res.isSuccess else {
                return (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": res.combinedOutput]), "打开 URI 失败")
            }
            return (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "uri": uri]), "\(serial) 打开链接")
        }
        guard let pkg = (body["package"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !pkg.isEmpty else {
            return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Missing package or uri"]), "缺少包名")
        }
        let adbService = store?.adbService ?? ADBService()
        await adbService.launchApp(serial: serial, packageName: pkg, onLog: onLog)
        return (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "package": pkg]), "\(serial) 启动 \(pkg)")
    }

    private func handleStopApp(serial: String, body: [String: Any], onLog: @escaping @Sendable (String) -> Void) async -> (Int, Data, String) {
        guard let pkg = (body["package"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !pkg.isEmpty else {
            return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Missing package"]), "缺少包名")
        }
        let adbService = store?.adbService ?? ADBService()
        await adbService.forceStopApp(serial: serial, packageName: pkg, onLog: onLog)
        return (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "package": pkg]), "\(serial) 停止 \(pkg)")
    }

    private func handleInstallApp(serial: String, body: [String: Any], onLog: @escaping @Sendable (String) -> Void) async -> (Int, Data, String) {
        let adbService = store?.adbService ?? ADBService()

        if let apkPath = (body["apkPath"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !apkPath.isEmpty {
            let fileURL = URL(fileURLWithPath: apkPath)
            guard FileManager.default.fileExists(atPath: fileURL.path) else {
                return (404, makeJSONResponse(status: 404, payload: ["ok": false, "error": "APK file not found: \(apkPath)"]), "APK 不存在")
            }
            let ok = await adbService.installAPK(serial: serial, apkURL: fileURL, onLog: onLog)
            return ok
                ? (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "installed": fileURL.lastPathComponent]), "\(serial) 安装 \(fileURL.lastPathComponent)")
                : (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": "ADB install failed"]), "安装失败")
        }

        if let urlStr = (body["url"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
           urlStr.hasPrefix("http://") || urlStr.hasPrefix("https://") {
            try? DroidBoxPaths.ensureDirectoriesExist()
            let tmpApk = DroidBoxPaths.tempDir.appendingPathComponent("agent_dl_\(UUID().uuidString).apk")
            defer { try? FileManager.default.removeItem(at: tmpApk) }
            let dl = await ShellRunner.run(executable: "/usr/bin/curl", arguments: ["-fL", "--retry", "2", "--connect-timeout", "15", "-sS", "-o", tmpApk.path, urlStr])
            guard dl.isSuccess, FileManager.default.fileExists(atPath: tmpApk.path) else {
                return (502, makeJSONResponse(status: 502, payload: ["ok": false, "error": "Download APK failed: \(dl.stderr)"]), "下载 APK 失败")
            }
            let ok = await adbService.installAPK(serial: serial, apkURL: tmpApk, onLog: onLog)
            return ok
                ? (200, makeJSONResponse(status: 200, payload: ["ok": true, "serial": serial, "sourceUrl": urlStr]), "\(serial) 远程安装 APK")
                : (500, makeJSONResponse(status: 500, payload: ["ok": false, "error": "ADB install failed"]), "安装失败")
        }

        return (400, makeJSONResponse(status: 400, payload: ["ok": false, "error": "Provide apkPath or url"]), "缺少 apkPath/url")
    }

    // MARK: - 设备辅助查询与图像缩放（支持真机优先 -> 纯净无插件虚拟机优先 -> Root 虚拟机兜底）

    private func isMagiskRootEmulator(serial: String) -> Bool {
        guard let store else { return false }
        if let inst = store.instances.first(where: { store.runtimeStates[$0.id]?.serial == serial }) {
            return inst.enableMagiskRoot
        }
        return false
    }

    private func pickDefaultSerial(from devices: [ConnectedAndroidDevice]) -> String? {
        let ready = devices.filter { $0.isReady }
        guard !ready.isEmpty else { return nil }
        if preferPhysicalDevice, let phys = ready.first(where: { $0.isPhysical }) {
            return phys.serial
        }
        // 多台虚拟机同时在线时，自动优先选择纯净无 Magisk 插件的实例给 AI 助手，避开 Root 机触发插件拦截
        if let cleanVM = ready.first(where: { !$0.isPhysical && !isMagiskRootEmulator(serial: $0.serial) }) {
            return cleanVM.serial
        }
        return ready.first?.serial
    }

    private func resolveTargetDevice(_ requested: String?) async -> ConnectedAndroidDevice? {
        let adbService = store?.adbService ?? ADBService()
        let ready = (await adbService.listConnectedDevices()).filter { $0.isReady }
        guard !ready.isEmpty else { return nil }
        if let req = requested?.trimmingCharacters(in: .whitespacesAndNewlines), !req.isEmpty {
            return ready.first(where: { $0.serial == req })
        }
        if preferPhysicalDevice, let phys = ready.first(where: { $0.isPhysical }) {
            return phys
        }
        if let cleanVM = ready.first(where: { !$0.isPhysical && !isMagiskRootEmulator(serial: $0.serial) }) {
            return cleanVM
        }
        return ready.first
    }

    private func resolveTargetSerial(_ requested: String?) async -> String? {
        await resolveTargetDevice(requested)?.serial
    }

    private func noDeviceResponse() -> (Int, Data, String) {
        (404, makeJSONResponse(status: 404, payload: ["ok": false, "error": "No online Android physical phone or VM found. Plug in an Android phone (USB debugging on) or start a VM in DroidBox."]), "无在线设备")
    }

    private func fetchScreenMetrics(serial: String) async -> (Int, Int, Int) {
        let (w, h, dpi, _) = await fetchScreenMetricsAndRotation(serial: serial)
        return (w, h, dpi)
    }

    private func fetchScreenMetricsAndRotation(serial: String) async -> (Int, Int, Int, Int) {
        let adb = DroidBoxPaths.adbPath.path
        let out = await ShellRunner.run(
            executable: adb,
            arguments: ["-s", serial, "shell", "wm size; wm density; dumpsys window displays 2>/dev/null | grep -E 'SurfaceOrientation|mCurrentOrientation|rotation=' | head -n 4"]
        ).stdout
        var physW = 1080, physH = 2400, dpi = 440, rotation = 0
        if let m = out.range(of: #"([0-9]+)x([0-9]+)"#, options: .regularExpression) {
            let parts = out[m].split(separator: "x").compactMap { Int($0) }
            if parts.count == 2 { physW = parts[0]; physH = parts[1] }
        }
        if let d = out.range(of: #"density:\s*([0-9]+)"#, options: .regularExpression) {
            let digits = out[d].filter(\.isNumber)
            if let v = Int(digits) { dpi = v }
        }
        let rotPatterns = [
            #"SurfaceOrientation:\s*([0-3])"#,
            #"mCurrentOrientation=([0-3])"#,
            #"rotation\s*([0-3])"#,
            #"rotation=([0-3])"#
        ]
        for pat in rotPatterns {
            if let m = out.range(of: pat, options: .regularExpression),
               let digit = out[m].last, let val = Int(String(digit)) {
                rotation = val
                break
            }
        }
        // 横屏时当前显示宽高互换
        let curW = (rotation == 1 || rotation == 3) ? max(physW, physH) : min(physW, physH)
        let curH = (rotation == 1 || rotation == 3) ? min(physW, physH) : max(physW, physH)
        return (curW, curH, dpi, rotation)
    }

    private func fetchCurrentFocus(serial: String) async -> String {
        let adb = DroidBoxPaths.adbPath.path
        let res = await ShellRunner.run(executable: adb, arguments: ["-s", serial, "shell", "dumpsys window | grep -E 'mCurrentFocus' | grep -v 'null' | tail -n 1"])
        let line = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        if let m = line.range(of: #"[a-zA-Z0-9._]+/[a-zA-Z0-9._$]+"#, options: .regularExpression) {
            return String(line[m])
        }
        return ""
    }

    private func captureRawPNG(adbPath: String, serial: String) async -> Data? {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let proc = Process()
                proc.executableURL = URL(fileURLWithPath: adbPath)
                proc.arguments = ["-s", serial, "exec-out", "screencap", "-p"]
                proc.environment = DroidBoxPaths.baseEnvironment()
                let pipe = Pipe()
                proc.standardOutput = pipe
                proc.standardError = Pipe()
                do {
                    try proc.run()
                    let data = pipe.fileHandleForReading.readDataToEndOfFile()
                    proc.waitUntilExit()
                    continuation.resume(returning: proc.terminationStatus == 0 && !data.isEmpty ? data : nil)
                } catch {
                    continuation.resume(returning: nil)
                }
            }
        }
    }

    private static func transformImage(pngData: Data, asJPEG: Bool, maxWidth: Int, quality: Double) -> (Data, String, Int, Int)? {
        guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
              let cgImage = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            return nil
        }

        let targetImage: CGImage
        let outW: Int
        let outH: Int

        if maxWidth > 0 && cgImage.width > maxWidth {
            let scale = Double(maxWidth) / Double(cgImage.width)
            outW = maxWidth
            outH = max(1, Int((Double(cgImage.height) * scale).rounded()))
            let colorSpace = CGColorSpaceCreateDeviceRGB()
            guard let ctx = CGContext(
                data: nil,
                width: outW,
                height: outH,
                bitsPerComponent: 8,
                bytesPerRow: 0,
                space: colorSpace,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return nil }
            ctx.interpolationQuality = .high
            ctx.draw(cgImage, in: CGRect(x: 0, y: 0, width: outW, height: outH))
            guard let resized = ctx.makeImage() else { return nil }
            targetImage = resized
        } else {
            targetImage = cgImage
            outW = cgImage.width
            outH = cgImage.height
        }

        let mutableData = NSMutableData()
        let uti = (asJPEG ? UTType.jpeg.identifier : UTType.png.identifier) as CFString
        guard let dest = CGImageDestinationCreateWithData(mutableData, uti, 1, nil) else { return nil }
        let props: [CFString: Any] = asJPEG ? [kCGImageDestinationLossyCompressionQuality: quality] : [:]
        CGImageDestinationAddImage(dest, targetImage, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }

        return (mutableData as Data, asJPEG ? "image/jpeg" : "image/png", outW, outH)
    }

    // MARK: - 响应构造、Token 持久化、局域网 IP 探测与审计记录

    private func makeJSONResponse(status: Int, payload: [String: Any]) -> Data {
        let jsonData = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        return makeBinaryResponse(status: status, contentType: "application/json; charset=utf-8", body: jsonData)
    }

    private func makeBinaryResponse(
        status: Int,
        contentType: String,
        body: Data,
        extraHeaders: [String: String] = [:]
    ) -> Data {
        let reason: String
        switch status {
        case 200: reason = "OK"
        case 400: reason = "Bad Request"
        case 401: reason = "Unauthorized"
        case 404: reason = "Not Found"
        case 502: reason = "Bad Gateway"
        case 503: reason = "Service Unavailable"
        default: reason = "Internal Server Error"
        }

        var head = "HTTP/1.1 \(status) \(reason)\r\n"
        head += "Content-Type: \(contentType)\r\n"
        head += "Content-Length: \(body.count)\r\n"
        head += "Cache-Control: no-store\r\n"
        head += "Connection: close\r\n"
        for (k, v) in extraHeaders {
            head += "\(k): \(v)\r\n"
        }
        head += "\r\n"

        var out = Data(head.utf8)
        out.append(body)
        return out
    }

    private func recordCall(method: String, path: String, status: Int, start: Date, detail: String) {
        let ms = Int((Date().timeIntervalSince(start) * 1000).rounded())
        let fmt = DateFormatter()
        fmt.dateFormat = "HH:mm:ss"
        let entry = AgentAPICallLog(
            timestamp: fmt.string(from: Date()),
            method: method,
            path: path,
            statusCode: status,
            durationMs: ms,
            detail: detail
        )
        recentCalls.insert(entry, at: 0)
        if recentCalls.count > 100 {
            recentCalls.removeLast(recentCalls.count - 100)
        }
    }

    private func numberValue(_ raw: Any?) -> Double? {
        if let d = raw as? Double { return d }
        if let i = raw as? Int { return Double(i) }
        if let n = raw as? NSNumber { return n.doubleValue }
        if let s = raw as? String { return Double(s) }
        return nil
    }

    private func loadOrCreateToken() -> String {
        if let existing = try? String(contentsOf: tokenFileURL, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines),
           existing.count >= 32 {
            return existing
        }
        let fresh = Self.generateSecureHexToken(byteCount: 32)
        saveToken(fresh)
        return fresh
    }

    private func saveToken(_ token: String) {
        try? DroidBoxPaths.ensureDirectoriesExist()
        try? token.write(to: tokenFileURL, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: tokenFileURL.path)
    }

    private static func generateSecureHexToken(byteCount: Int) -> String {
        var bytes = [UInt8](repeating: 0, count: byteCount)
        _ = SecRandomCopyBytes(kSecRandomDefault, byteCount, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    private static func constantTimeEquals(_ a: String, _ b: String) -> Bool {
        let aBytes = Array(a.utf8)
        let bBytes = Array(b.utf8)
        guard aBytes.count == bBytes.count else { return false }
        var diff: UInt8 = 0
        for i in 0..<aBytes.count {
            diff |= aBytes[i] ^ bBytes[i]
        }
        return diff == 0
    }

    static func detectPrimaryLANIPv4() -> String? {
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var fallback: String?
        var ptr: UnsafeMutablePointer<ifaddrs>? = first
        while let cur = ptr {
            let flags = Int32(cur.pointee.ifa_flags)
            let isUp = (flags & (IFF_UP | IFF_RUNNING)) == (IFF_UP | IFF_RUNNING)
            let isLoopback = (flags & IFF_LOOPBACK) != 0
            if isUp && !isLoopback, let addr = cur.pointee.ifa_addr, addr.pointee.sa_family == UInt8(AF_INET) {
                var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                if getnameinfo(addr, socklen_t(addr.pointee.sa_len), &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
                    let ip = String(cString: host)
                    let name = String(cString: cur.pointee.ifa_name)
                    if name == "en0" || name == "en1" {
                        return ip
                    }
                    if fallback == nil { fallback = ip }
                }
            }
            ptr = cur.pointee.ifa_next
        }
        return fallback
    }
}
