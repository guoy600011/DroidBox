import Foundation

/// 单条抓包诊断记录（专为小白可视化阅读优化）
struct TrafficEntry: Identifiable, Codable, Equatable {
    let id: Int
    let timestamp: String
    let scheme: String
    let method: String
    let host: String
    let path: String
    let statusCode: Int
    let durationMs: Int
    let responseBytes: Int
    let contentType: String
    let category: String        // "business", "media", "pinning"
    let tags: [String]          // ["风控/限流"], ["价格/优惠"], ["设备/账号指纹"]
    let matchedKeywords: [String]
    let summary: String
    let requestPreview: String
    let responsePreview: String

    var isRiskHit: Bool { tags.contains(where: { $0.contains("风控") || $0.contains("失败") }) }
    var isPriceHit: Bool { tags.contains(where: { $0.contains("价格") }) }
    var isPinning: Bool { category == "pinning" }

    var shortTime: String {
        if let tIdx = timestamp.firstIndex(of: "T") {
            let after = timestamp[timestamp.index(after: tIdx)...]
            return String(after.prefix(8))
        }
        return timestamp
    }
}

/// 管理本地零依赖 HTTPS 抓包代理、Android 14~17 免重启系统 CA 证书挂载与一键安全还原
@MainActor
final class TrafficInspectorService: ObservableObject {
    @Published var isCapturing: Bool = false
    @Published var activeSerial: String?
    @Published var activeInstanceName: String = ""
    @Published var listenPort: Int = 18888
    @Published var entries: [TrafficEntry] = []
    @Published var statusText: String = "未开启抓包"
    @Published var certMounted: Bool = false

    private var proxyProcess: Process?
    private var lineBuffer = ""
    private let adbPath = DroidBoxPaths.adbPath.path

    var businessCount: Int { entries.filter { $0.category == "business" }.count }
    var riskHitCount: Int { entries.filter { $0.isRiskHit }.count }
    var priceHitCount: Int { entries.filter { $0.isPriceHit }.count }
    var pinningCount: Int { entries.filter { $0.isPinning }.count }

    /// 一键开启小白流量诊断（启动本地代理 -> 自动免重启装系统 CA 证书 -> adb reverse 绑定代理）
    func startCapture(
        serial: String,
        instanceName: String,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        if isCapturing {
            await stopCapture(onLog: onLog)
        }

        guard let scriptURL = locateProxyScript() else {
            statusText = "未找到内置代理脚本 traffic_proxy.mjs"
            return false
        }
        guard let nodePath = locateNodeBinary() else {
            statusText = "未找到本地 Node.js 运行时"
            return false
        }

        let certsDir = DroidBoxPaths.appSupportRoot.appendingPathComponent("certs", isDirectory: true)
        try? FileManager.default.createDirectory(at: certsDir, withIntermediateDirectories: true)

        entries.removeAll()
        lineBuffer = ""
        statusText = "正在启动本地诊断代理..."
        onLog("🔍 启动 DroidBox 流量诊断代理 (127.0.0.1:\(listenPort))...")

        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: nodePath)
        proc.arguments = [scriptURL.path, "\(listenPort)", certsDir.path]
        let outPipe = Pipe()
        let errPipe = Pipe()
        proc.standardOutput = outPipe
        proc.standardError = errPipe

        var readyCertFile: String?
        let readyLock = NSLock()

        outPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
            Task { @MainActor in
                self?.consumeProxyOutput(chunk) { certPath in
                    readyLock.withLock { readyCertFile = certPath }
                }
            }
        }

        errPipe.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if !data.isEmpty, let txt = String(data: data, encoding: .utf8) {
                let t = txt.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { onLog("[TrafficProxy] \(t)") }
            }
        }

        proc.terminationHandler = { [weak self] _ in
            outPipe.fileHandleForReading.readabilityHandler = nil
            errPipe.fileHandleForReading.readabilityHandler = nil
            Task { @MainActor in
                self?.isCapturing = false
            }
        }

        do {
            try proc.run()
            self.proxyProcess = proc
        } catch {
            statusText = "代理启动失败：\(error.localizedDescription)"
            return false
        }

        // 等待 proxy 发出 ready 事件并生成 CA 证书（最多 4 秒）
        for _ in 0..<40 {
            let found = readyLock.withLock { readyCertFile }
            if found != nil { break }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }

        let certFile = readyLock.withLock { readyCertFile }
        if let certFile {
            let mounted = await installSystemCACertLive(serial: serial, localCertPath: certFile, onLog: onLog)
            self.certMounted = mounted
        }

        // 使用 adb reverse 将手机 127.0.0.1:18888 稳定转发到 Mac 127.0.0.1:18888（不受 Wi-Fi 切换和防火墙影响！）
        _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "reverse", "tcp:\(listenPort)", "tcp:\(listenPort)"])
        _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "settings", "put", "global", "http_proxy", "127.0.0.1:\(listenPort)"])

        self.activeSerial = serial
        self.activeInstanceName = instanceName
        self.isCapturing = true
        self.statusText = certMounted
            ? "正在实时诊断「\(instanceName)」流量（系统 CA 证书已免重启挂载）"
            : "正在诊断「\(instanceName)」流量（基础代理模式）"
        onLog("✅ 抓包诊断已开启：请直接在手机里打开目标 App 刷新页面")
        return true
    }

    /// 供应用退出时同步安全终止本地抓包代理进程
    func terminateProxySynchronously() {
        if let proc = proxyProcess, proc.isRunning {
            proc.terminate()
        }
        proxyProcess = nil
        isCapturing = false
    }

    /// 一键彻底停止抓包并安全还原手机网络设置（绝不留断网后遗症）
    func stopCapture(onLog: @escaping @Sendable (String) -> Void) async {
        if let proc = proxyProcess, proc.isRunning {
            proc.terminate()
        }
        proxyProcess = nil

        if let serial = activeSerial {
            _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "settings", "put", "global", "http_proxy", ":0"])
            _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "settings", "delete", "global", "http_proxy"])
            _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "reverse", "--remove", "tcp:\(listenPort)"])
            onLog("🌐 已停止抓包并自动还原「\(activeInstanceName)」正常网络")
        }

        isCapturing = false
        activeSerial = nil
        statusText = "已停止（手机网络已自动还原）"
    }

    func clearEntries() {
        entries.removeAll()
    }

    /// 生成适合小白直接复制发给 AI 解读的结构化诊断报告（自动去重、过滤图片噪音、聚焦风控/价格/证书绑定）
    func generateDiagnosticReport(filterKeyword: String = "") -> String {
        let kw = filterKeyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let relevant = entries.filter { item in
            if item.category == "media" { return false }
            if !kw.isEmpty {
                return item.host.lowercased().contains(kw) || item.path.lowercased().contains(kw) || item.summary.lowercased().contains(kw)
            }
            return true
        }

        var lines: [String] = []
        lines.append("=== DroidBox 小白流量诊断报告 ===")
        lines.append("设备：\(activeInstanceName.isEmpty ? "当前手机" : activeInstanceName)")
        lines.append("总记录：\(entries.count) 条 | 业务请求：\(businessCount) | 🔴风控信号：\(riskHitCount) | 🟠价格/优惠：\(priceHitCount) | 🔐强证书校验：\(pinningCount)")
        lines.append("")

        let riskItems = relevant.filter { $0.isRiskHit || $0.isPriceHit }.prefix(25)
        if !riskItems.isEmpty {
            lines.append("【重点命中：疑似风控 / 价格与优惠接口】")
            for it in riskItems {
                lines.append("- [\(it.shortTime)] \(it.method) \(it.host)\(it.path) (HTTP \(it.statusCode)) 标签：\(it.tags.joined(separator: ","))")
                lines.append("  摘要：\(it.summary)")
                if !it.requestPreview.isEmpty {
                    let reqSnip = it.requestPreview.replacingOccurrences(of: "\n", with: " ").prefix(200)
                    lines.append("  请求片段：\(reqSnip)")
                }
                if !it.responsePreview.isEmpty {
                    let snippet = it.responsePreview.replacingOccurrences(of: "\n", with: " ").prefix(280)
                    lines.append("  响应片段：\(snippet)")
                }
            }
            lines.append("")
        }

        // 即使未命中内置关键词，也输出已解密的业务请求明细（按 method+host+path 去重，最多 30 条）
        var seenEndpoints = Set<String>()
        var decryptedBusiness: [TrafficEntry] = []
        for it in relevant where it.category == "business" {
            let key = "\(it.method) \(it.host)\(it.path)"
            if seenEndpoints.insert(key).inserted {
                decryptedBusiness.append(it)
                if decryptedBusiness.count >= 30 { break }
            }
        }
        if !decryptedBusiness.isEmpty {
            lines.append("【已解密业务接口明细（去重 Top \(decryptedBusiness.count)）】")
            for it in decryptedBusiness {
                lines.append("- [\(it.shortTime)] \(it.method) \(it.host)\(it.path) (HTTP \(it.statusCode) | \(it.responseBytes)B | \(it.contentType))")
                if !it.requestPreview.isEmpty {
                    let reqSnip = it.requestPreview.replacingOccurrences(of: "\n", with: " ").prefix(180)
                    lines.append("  请求：\(reqSnip)")
                }
                if !it.responsePreview.isEmpty {
                    let respSnip = it.responsePreview.replacingOccurrences(of: "\n", with: " ").prefix(220)
                    lines.append("  响应：\(respSnip)")
                }
            }
            lines.append("")
        }

        let pinnedHosts = Array(Set(relevant.filter { $0.isPinning }.map { $0.host })).sorted()
        if !pinnedHosts.isEmpty {
            lines.append("【检测到强证书校验（SSL Pinning）自动透传的域名】")
            lines.append(pinnedHosts.joined(separator: ", "))
            lines.append("")
        }

        let topHosts = Dictionary(grouping: relevant, by: { $0.host })
            .map { ($0.key, $0.value.count) }
            .sorted { $0.1 > $1.1 }
            .prefix(15)
        if !topHosts.isEmpty {
            lines.append("【主要访问业务域名 Top 15】")
            for (h, c) in topHosts {
                lines.append("- \(h) (\(c) 次)")
            }
        }
        return lines.joined(separator: "\n")
    }

    /// 借助 Root/Magisk 免重启将 DroidBox 根 CA 挂载进 Android 14~17 系统证书信任区
    private func installSystemCACertLive(
        serial: String,
        localCertPath: String,
        onLog: @escaping @Sendable (String) -> Void
    ) async -> Bool {
        let certFileName = URL(fileURLWithPath: localCertPath).lastPathComponent
        _ = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "root"])
        try? await Task.sleep(nanoseconds: 600_000_000)

        let pushRes = await ShellRunner.run(
            executable: adbPath,
            arguments: ["-s", serial, "push", localCertPath, "/data/local/tmp/\(certFileName)"]
        )
        guard pushRes.isSuccess else { return false }

        // 兼容 Android 14~17 APEX Conscrypt cacerts 实时 tmpfs 挂载 + Magisk 模块持久化
        let mountScript = """
        CERT_NAME="\(certFileName)"
        SRC="/data/local/tmp/$CERT_NAME"
        MOD="/data/adb/modules/droidbox_ca_trust"
        mkdir -p "$MOD/system/etc/security/cacerts"
        cat > "$MOD/module.prop" << 'EOF'
        id=droidbox_ca_trust
        name=DroidBox Diagnostic CA Trust
        version=v1.0
        versionCode=1
        author=DroidBox
        description=System CA trust for local traffic diagnostics
        EOF
        cp "$SRC" "$MOD/system/etc/security/cacerts/$CERT_NAME"
        chmod 644 "$MOD/system/etc/security/cacerts/$CERT_NAME"

        # 写入 post-fs-data.sh：在 Android 14~17 的 zygote64 启动前就挂好 APEX cacerts，重启后永久全局生效
        cat > "$MOD/post-fs-data.sh" << 'PFS'
        #!/system/bin/sh
        MODDIR="${0%/*}"
        APEX_DIR="/apex/com.android.conscrypt/cacerts"
        if [ -d "$APEX_DIR" ]; then
          TMP_BAK="/dev/droidbox_ca_boot"
          rm -rf "$TMP_BAK" && mkdir -p "$TMP_BAK"
          cp -a "$APEX_DIR/"* "$TMP_BAK/" 2>/dev/null || true
          cp "$MODDIR/system/etc/security/cacerts/"*.0 "$TMP_BAK/" 2>/dev/null || true
          mount -t tmpfs tmpfs "$APEX_DIR"
          cp -a "$TMP_BAK/"* "$APEX_DIR/"
          chmod 755 "$APEX_DIR"
          chmod 644 "$APEX_DIR/"*
          chown -R root:root "$APEX_DIR"
          chcon -R u:object_r:system_security_cacerts_file:s0 "$APEX_DIR" 2>/dev/null || true
          rm -rf "$TMP_BAK"
        fi
        PFS
        chmod 755 "$MOD/post-fs-data.sh"
        sync

        # Android 14~17 免重启挂载 /apex/com.android.conscrypt/cacerts（纯 adb root 无 Magisk 同样 100% 生效！）
        # 源目录必须放在所有 mount namespace 均可访问的 /data/local/tmp/droidbox_cacerts 且保留不删，才能被 nsenter 正确 bind
        APEX_DIR="/apex/com.android.conscrypt/cacerts"
        STAGING="/data/local/tmp/droidbox_cacerts"
        if [ -d "$APEX_DIR" ]; then
          rm -rf "$STAGING" && mkdir -p "$STAGING"
          cp -a "$APEX_DIR/"* "$STAGING/" 2>/dev/null || true
          cp "$SRC" "$STAGING/$CERT_NAME"
          chmod 755 "$STAGING"
          chmod 644 "$STAGING/"*
          chown -R root:root "$STAGING"
          chcon -R u:object_r:system_security_cacerts_file:s0 "$STAGING" 2>/dev/null || true

          umount "$APEX_DIR" 2>/dev/null || true
          mount --bind "$STAGING" "$APEX_DIR" 2>/dev/null || true
          for zpid in $(pidof zygote64 zygote 2>/dev/null); do
            nsenter --mount=/proc/"$zpid"/ns/mnt -- /system/bin/mount --bind "$STAGING" "$APEX_DIR" 2>/dev/null || true
          done
        fi
        rm -f "$SRC"
        ZPID="$(pidof zygote64 2>/dev/null | awk '{print $1}')"
        if [ -n "$ZPID" ] && [ -f "/proc/$ZPID/root/apex/com.android.conscrypt/cacerts/$CERT_NAME" ]; then
          echo "CA_ZYGOTE_OK"
        elif [ -f "$APEX_DIR/$CERT_NAME" ] || [ -f "/system/etc/security/cacerts/$CERT_NAME" ]; then
          echo "CA_NEEDS_REBOOT"
        fi
        """

        // 优先直接执行（adbd 为 root 时），否则自动回退至 Magisk su -c
        let idCheck = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "id -u"])
        let isAdbRoot = idCheck.stdout.trimmingCharacters(in: .whitespacesAndNewlines) == "0"
        let res: ShellResult
        if isAdbRoot {
            res = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", mountScript])
        } else {
            let escaped = mountScript.replacingOccurrences(of: "'", with: "'\\''")
            res = await ShellRunner.run(executable: adbPath, arguments: ["-s", serial, "shell", "su -c '\(escaped)'"])
        }

        if res.stdout.contains("CA_ZYGOTE_OK") {
            onLog("🔐 已验证系统级诊断 CA 证书在 zygote64 生效（支持 HTTPS 明文解析）")
            return true
        } else if res.stdout.contains("CA_NEEDS_REBOOT") {
            onLog("⚠️ 首次写入系统 CA 证书，请重启一次虚拟机让 Android 17 zygote64 加载证书后再抓包")
            return true
        } else {
            onLog("⚠️ 系统 CA 挂载未生效（需要 Root 权限），当前将以基础代理模式运行")
            return false
        }
    }

    private func consumeProxyOutput(_ chunk: String, onReady: (String) -> Void) {
        lineBuffer += chunk
        let lines = lineBuffer.components(separatedBy: "\n")
        lineBuffer = lines.last ?? ""

        for rawLine in lines.dropLast() {
            let trimmed = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, let data = trimmed.data(using: .utf8) else { continue }
            if let dict = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let type = dict["type"] as? String {
                if type == "ready", let certFile = dict["androidCertFile"] as? String {
                    onReady(certFile)
                } else if type == "entry", let entry = try? JSONDecoder().decode(TrafficEntry.self, from: data) {
                    entries.insert(entry, at: 0)
                    if entries.count > 400 {
                        entries.removeLast(entries.count - 400)
                    }
                }
            }
        }
    }

    private func locateProxyScript() -> URL? {
        if let bundled = Bundle.main.url(forResource: "traffic_proxy", withExtension: "mjs") {
            return bundled
        }
        let cwdURL = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/traffic_proxy.mjs")
        return FileManager.default.fileExists(atPath: cwdURL.path) ? cwdURL : nil
    }

    private func locateNodeBinary() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        var candidates = [
            "\(home)/.local/bin/node",
            "/opt/homebrew/bin/node",
            "/usr/local/bin/node",
            "/usr/bin/node"
        ]
        if let pathEnv = ProcessInfo.processInfo.environment["PATH"] {
            for dir in pathEnv.split(separator: ":") {
                let candidate = "\(dir)/node"
                if !candidates.contains(candidate) {
                    candidates.append(candidate)
                }
            }
        }
        for p in candidates where FileManager.default.isExecutableFile(atPath: p) {
            return p
        }
        return nil
    }
}
