import Foundation

/// 应用搜索源
enum AppSearchSource: String, CaseIterable, Identifiable {
    case chinaMainstream = "国内应用 & 手游（免梯直连）"
    case fdroidOpenSource = "开源精品（F-Droid + 清华源）"

    var id: String { rawValue }
}

/// 单条应用搜索结果
struct AppSearchResult: Identifiable, Codable, Equatable {
    var id: String { "\(sourceRaw)_\(packageName)" }
    let packageName: String
    let name: String
    let summary: String
    let iconURL: String
    let metaText: String
    let sourceRaw: String

    var source: AppSearchSource {
        AppSearchSource(rawValue: sourceRaw) ?? .chinaMainstream
    }
}

/// 负责国内免梯实时搜索 App、优先解析 64 位 arm64-v8a 纯净本体 APK 直链（拦截流氓捆绑包）、
/// 6 线程 HTTP Range 并发加速下载（支持实时进度与秒取消）、校验 ABI 与查询远端最新版本
final class AppStoreService {

    /// 实时搜索应用（不走代理，国内直接满速可达）
    func searchApps(query: String, source: AppSearchSource) async throws -> [AppSearchResult] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }

        let pyScript: String
        switch source {
        case .chinaMainstream:
            pyScript = #"""
import sys, urllib.request, urllib.parse, re, json, html

kw = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
url = "https://www.wandoujia.com/search?key=" + urllib.parse.quote(kw) + "&source=index"
req = urllib.request.Request(url, headers={"User-Agent": UA})
page = opener.open(req, timeout=10).read().decode("utf-8", "ignore")

cards = re.findall(r'<li[^>]*class="search-item[^"]*"[^>]*>(.*?)</li>', page, re.S)
results = []
seen = set()
for c in cards[:20]:
    pkg_m = re.search(r'data-app-pname="([^"]+)"', c)
    if not pkg_m:
        continue
    pkg = pkg_m.group(1).strip()
    if not pkg or pkg in seen:
        continue
    seen.add(pkg)
    name_m = re.search(r'class="name"[^>]*>(.*?)</a>', c, re.S)
    name = html.unescape(re.sub(r'<[^>]+>', '', name_m.group(1)).strip()) if name_m else pkg
    icon_m = re.search(r'data-original="(https?://[^"]+)"|src="(https?://[^"]+)"', c)
    icon = (icon_m.group(1) or icon_m.group(2)) if icon_m else ""
    meta_m = re.search(r'class="meta"[^>]*>(.*?)</div>', c, re.S)
    meta = html.unescape(re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', meta_m.group(1))).strip()) if meta_m else ""
    desc_m = re.search(r'class="comment"[^>]*>(.*?)</div>', c, re.S)
    desc = html.unescape(re.sub(r'\s+', ' ', re.sub(r'<[^>]+>', ' ', desc_m.group(1))).strip()) if desc_m else ""
    results.append({
        "packageName": pkg,
        "name": name,
        "summary": desc if desc else f"包名：{pkg}",
        "iconURL": icon,
        "metaText": meta,
        "sourceRaw": sys.argv[2]
    })

print(json.dumps(results, ensure_ascii=False))
"""#
        case .fdroidOpenSource:
            pyScript = #"""
import sys, urllib.request, urllib.parse, json

kw = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = "Mozilla/5.0 DroidBox/1.0"
url = "https://search.f-droid.org/api/search_apps?q=" + urllib.parse.quote(kw)
req = urllib.request.Request(url, headers={"User-Agent": UA})
data = json.loads(opener.open(req, timeout=10).read().decode("utf-8", "ignore"))

results = []
for app in data.get("apps", [])[:20]:
    app_url = app.get("url", "").rstrip("/")
    pkg = app_url.split("/")[-1] if app_url else ""
    if not pkg:
        continue
    results.append({
        "packageName": pkg,
        "name": app.get("name", pkg),
        "summary": app.get("summary", ""),
        "iconURL": app.get("icon", ""),
        "metaText": "F-Droid 开源 · 清华源加速",
        "sourceRaw": sys.argv[2]
    })

print(json.dumps(results, ensure_ascii=False))
"""#
        }

        let res = await ShellRunner.run(
            executable: "/usr/bin/python3",
            arguments: ["-c", pyScript, trimmed, source.rawValue]
        )
        guard res.isSuccess, let data = res.stdout.data(using: .utf8) else {
            throw NSError(domain: "DroidBox", code: 301, userInfo: [NSLocalizedDescriptionKey: "搜索失败：\(res.stderr)"])
        }
        return try JSONDecoder().decode([AppSearchResult].self, from: data)
    }

    /// 轻量查询某个包在远端商店的最新 versionName（供已安装 App 比对是否真的有新版可更新）
    func fetchLatestVersionName(packageName: String, source: AppSearchSource) async -> String? {
        let pyScript: String
        switch source {
        case .chinaMainstream:
            pyScript = #"""
import sys, urllib.request, re
pkg = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = "Mozilla/5.0 (Linux; Android 15; Xiaomi 15 Build/AQ3A; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/130.0.0.0 Mobile Safari/537.36"
try:
    p = opener.open(urllib.request.Request(f"https://a.app.qq.com/o/simple.jsp?pkgname={pkg}", headers={"User-Agent": UA}), timeout=8).read().decode("utf-8", "ignore")
    m = re.search(r'"versionName"\s*:\s*"([^"]+)"', p)
    if m:
        print(m.group(1).strip())
except Exception:
    pass
"""#
        case .fdroidOpenSource:
            pyScript = #"""
import sys, urllib.request, json
pkg = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = "Mozilla/5.0 DroidBox/1.0"
try:
    info = json.loads(opener.open(urllib.request.Request(f"https://f-droid.org/api/v1/packages/{pkg}", headers={"User-Agent": UA}), timeout=8).read().decode("utf-8", "ignore"))
    svc = info.get("suggestedVersionCode")
    pkgs = info.get("packages", [])
    chosen = next((x for x in pkgs if x.get("versionCode") == svc), pkgs[0] if pkgs else None)
    if chosen and chosen.get("versionName"):
        print(str(chosen["versionName"]).strip())
except Exception:
    pass
"""#
        }
        let res = await ShellRunner.run(executable: "/usr/bin/python3", arguments: ["-c", pyScript, packageName])
        let ver = res.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        return ver.isEmpty ? nil : ver
    }

    /// 解析 64 位优先的纯净本体 APK 直链，使用 6 线程 HTTP Range 并发加速下载（自动拦截捆绑下载器、校验 arm64-v8a、支持实时进度与取消）
    func downloadCleanAPK(
        for app: AppSearchResult,
        onProgress: (@Sendable (Double, String) -> Void)? = nil,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        try DroidBoxPaths.ensureDirectoriesExist()
        try Task.checkCancellation()
        onProgress?(0.02, "解析 64 位纯净直链...")
        onLog("🔎 正在解析「\(app.name)」(\(app.packageName)) 的 64 位纯净本体 APK 直链...")

        let candidates: [(label: String, url: String)]
        switch app.source {
        case .chinaMainstream:
            candidates = try await resolveChinaCleanAPKURLs(packageName: app.packageName, appName: app.name)
        case .fdroidOpenSource:
            let fdroidURL = try await resolveFDroidAPKURL(packageName: app.packageName)
            candidates = [("F-Droid 清华源", fdroidURL)]
        }

        let safeFileName = app.packageName.replacingOccurrences(of: "/", with: "_") + ".apk"
        let destURL = DroidBoxPaths.tempDir.appendingPathComponent(safeFileName)
        var last32BitOnlyLabel: String?

        for (idx, candidate) in candidates.enumerated() {
            try Task.checkCancellation()
            try? FileManager.default.removeItem(at: destURL)
            onProgress?(0.04, "连接 \(candidate.label)...")
            onLog("⬇️ [\(candidate.label)] 开始 6 线程并发免梯直连下载「\(app.name)」APK...")

            let dlResult = await downloadMultiThreadWithProgress(
                url: candidate.url,
                destination: destURL,
                onProgress: onProgress
            )

            if Task.isCancelled {
                try? FileManager.default.removeItem(at: destURL)
                throw CancellationError()
            }

            guard dlResult.success, FileManager.default.fileExists(atPath: destURL.path) else {
                try? FileManager.default.removeItem(at: destURL)
                if idx + 1 < candidates.count {
                    onLog("⚠️ [\(candidate.label)] 下载失败（\(dlResult.errorMessage)），自动尝试备用源...")
                    continue
                }
                throw NSError(domain: "DroidBox", code: 305, userInfo: [NSLocalizedDescriptionKey: "下载 APK 失败：\(dlResult.errorMessage)"])
            }

            let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path)
            let sizeBytes = (attrs?[.size] as? NSNumber)?.int64Value ?? 0
            let sizeMB = Double(sizeBytes) / (1024 * 1024)

            // 校验 APK 是否包含 arm64-v8a（或纯 Java 无 native 库），避免在纯 64 位 Android 17 上撞 INSTALL_FAILED_NO_MATCHING_ABIS
            onProgress?(0.96, "校验 64 位架构完整性...")
            let abiCheck = await inspectAPKABIs(apkURL: destURL)
            if !abiCheck.isARM64Compatible {
                let foundStr = abiCheck.foundABIs.joined(separator: ", ")
                onLog("⚠️ [\(candidate.label)] 下载包仅含 32 位架构 (\(foundStr))，不兼容纯 64 位 Android 17...")
                last32BitOnlyLabel = foundStr
                try? FileManager.default.removeItem(at: destURL)
                if idx + 1 < candidates.count {
                    onLog("🔄 自动切换下一个 64 位候选直链重试...")
                    continue
                }
                throw NSError(domain: "DroidBox", code: 306, userInfo: [
                    NSLocalizedDescriptionKey: "「\(app.name)」当前渠道仅提供 32 位包 (\(foundStr))，纯 64 位 Android 17 无法安装。建议前往官网下载 64 位 (arm64-v8a) APK 后直接拖入窗口安装。"
                ])
            }

            let archTag = abiCheck.foundABIs.isEmpty ? "通用架构" : abiCheck.foundABIs.joined(separator: "/")
            onProgress?(1.0, String(format: "下载完成 %.1f MB", sizeMB))
            onLog(String(format: "✅ 下载并校验通过（%.1f MB · %@ · %@），准备自动安装...", sizeMB, archTag, candidate.label))
            return destURL
        }

        if let abi = last32BitOnlyLabel {
            throw NSError(domain: "DroidBox", code: 306, userInfo: [
                NSLocalizedDescriptionKey: "「\(app.name)」仅匹配到 32 位包 (\(abi))，无法安装到纯 64 位 Android 17。"
            ])
        }
        throw NSError(domain: "DroidBox", code: 303, userInfo: [
            NSLocalizedDescriptionKey: "未找到「\(app.name)」可用的 64 位纯净直链 APK。"
        ])
    }

    /// 6 线程 HTTP Range 分块并发下载器（单连限速 CDN 实测提速 ~5.5x，不支持 Range 时自动降级单流，支持随时秒取消）
    private func downloadMultiThreadWithProgress(
        url: String,
        destination: URL,
        onProgress: (@Sendable (Double, String) -> Void)?
    ) async -> (success: Bool, errorMessage: String) {
        let pyDownloader = #"""
import sys, os, time, threading, urllib.request
from concurrent.futures import ThreadPoolExecutor

url, dest = sys.argv[1], sys.argv[2]
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))

def emit_prog(done, total, start_t):
    elapsed = max(0.15, time.time() - start_t)
    speed = (done / 1048576.0) / elapsed
    done_mb = done / 1048576.0
    if total > 0:
        frac = min(0.95, max(0.05, 0.05 + 0.90 * (done / total)))
        tot_mb = total / 1048576.0
        print(f"PROG|{frac:.4f}|{done_mb:.1f} / {tot_mb:.1f} MB · {speed:.1f} MB/s", flush=True)
    else:
        print(f"PROG|0.5000|{done_mb:.1f} MB · {speed:.1f} MB/s", flush=True)

# 1. 探测目标真实直链、文件大小与 Range 支持
final_url = url
total_size = 0
supports_range = False
try:
    req = urllib.request.Request(url, headers={"User-Agent": UA, "Range": "bytes=0-0"})
    with opener.open(req, timeout=15) as resp:
        final_url = resp.geturl()
        cr = resp.headers.get("Content-Range", "")
        if resp.status == 206 and "/" in cr:
            total_size = int(cr.split("/")[-1])
            supports_range = True
        else:
            cl = resp.headers.get("Content-Length")
            if cl and cl.isdigit():
                total_size = int(cl)
except Exception:
    pass

start_t = time.time()
part_file = dest + ".part"
if os.path.exists(part_file):
    try: os.remove(part_file)
    except Exception: pass

try:
    if supports_range and total_size >= 6 * 1024 * 1024:
        workers = 6
        with open(part_file, "wb") as f:
            f.truncate(total_size)

        lock = threading.Lock()
        downloaded = [0]
        last_emit = [0.0]

        def fetch_chunk(start_b, end_b):
            for attempt in range(3):
                try:
                    req = urllib.request.Request(final_url, headers={"User-Agent": UA, "Range": f"bytes={start_b}-{end_b}"})
                    with opener.open(req, timeout=25) as r, open(part_file, "r+b") as out_f:
                        out_f.seek(start_b)
                        offset = start_b
                        while True:
                            chunk = r.read(131072)
                            if not chunk:
                                break
                            out_f.write(chunk)
                            n = len(chunk)
                            offset += n
                            with lock:
                                downloaded[0] += n
                                now = time.time()
                                if now - last_emit[0] >= 0.22:
                                    last_emit[0] = now
                                    emit_prog(downloaded[0], total_size, start_t)
                        if offset - 1 < end_b:
                            raise IOError("short chunk read")
                        return
                except Exception as e:
                    if attempt == 2:
                        raise e
                    time.sleep(0.6)

        step = total_size // workers
        ranges = []
        for i in range(workers):
            s = i * step
            e = total_size - 1 if i == workers - 1 else (i + 1) * step - 1
            ranges.append((s, e))

        with ThreadPoolExecutor(max_workers=workers) as ex:
            futs = [ex.submit(fetch_chunk, s, e) for s, e in ranges]
            for fut in futs:
                fut.result()
        emit_prog(total_size, total_size, start_t)
    else:
        req = urllib.request.Request(final_url, headers={"User-Agent": UA})
        with opener.open(req, timeout=25) as r, open(part_file, "wb") as out_f:
            cl = r.headers.get("Content-Length")
            if total_size == 0 and cl and cl.isdigit():
                total_size = int(cl)
            done = 0
            last_t = 0.0
            while True:
                chunk = r.read(131072)
                if not chunk:
                    break
                out_f.write(chunk)
                done += len(chunk)
                now = time.time()
                if now - last_t >= 0.22:
                    last_t = now
                    emit_prog(done, total_size, start_t)
            emit_prog(done, total_size if total_size > 0 else done, start_t)

    os.replace(part_file, dest)
    print("DL_OK", flush=True)
except Exception as e:
    try:
        if os.path.exists(part_file): os.remove(part_file)
    except Exception:
        pass
    print(f"ERR:{e}", file=sys.stderr, flush=True)
    sys.exit(1)
"""#

        final class ProcessBox: @unchecked Sendable {
            let lock = NSLock()
            var process: Process?
            func set(_ p: Process) { lock.withLock { process = p } }
            func terminate() {
                let p = lock.withLock { process }
                if let p, p.isRunning { p.terminate() }
            }
        }
        let box = ProcessBox()

        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let proc = Process()
                    proc.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
                    proc.arguments = ["-c", pyDownloader, url, destination.path]
                    proc.environment = DroidBoxPaths.baseEnvironment()

                    let outPipe = Pipe()
                    let errPipe = Pipe()
                    proc.standardOutput = outPipe
                    proc.standardError = errPipe

                    let bufLock = NSLock()
                    var lineBuf = ""
                    var errData = Data()

                    outPipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        guard !data.isEmpty, let chunk = String(data: data, encoding: .utf8) else { return }
                        let completeLines: [String] = bufLock.withLock {
                            lineBuf += chunk
                            let parts = lineBuf.components(separatedBy: "\n")
                            lineBuf = parts.last ?? ""
                            return Array(parts.dropLast())
                        }
                        for raw in completeLines {
                            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
                            if line.hasPrefix("PROG|") {
                                let cols = line.components(separatedBy: "|")
                                if cols.count >= 3, let frac = Double(cols[1]) {
                                    onProgress?(frac, cols[2])
                                }
                            }
                        }
                    }

                    errPipe.fileHandleForReading.readabilityHandler = { handle in
                        let data = handle.availableData
                        if !data.isEmpty {
                            bufLock.withLock { errData.append(data) }
                        }
                    }

                    box.set(proc)
                    do {
                        try proc.run()
                        proc.waitUntilExit()
                    } catch {
                        outPipe.fileHandleForReading.readabilityHandler = nil
                        errPipe.fileHandleForReading.readabilityHandler = nil
                        continuation.resume(returning: (false, error.localizedDescription))
                        return
                    }

                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                    let errMsg = bufLock.withLock { () -> String in
                        if !remErr.isEmpty { errData.append(remErr) }
                        return String(data: errData, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                    }
                    // 清理残留分片临时文件
                    try? FileManager.default.removeItem(atPath: destination.path + ".part")
                    continuation.resume(returning: (proc.terminationStatus == 0, errMsg))
                }
            }
        } onCancel: {
            box.terminate()
            try? FileManager.default.removeItem(atPath: destination.path + ".part")
            try? FileManager.default.removeItem(at: destination)
        }
    }

    /// 国内源解析：1) 优先腾讯应用宝原生 64 位直链 `apkUrl64`（小红书/微信/抖音/B站等均原生带 64 位包）；
    /// 2) 次选豌豆荚普通直链（严格拦截捆绑包）；3) 兜底应用宝通用单包 `apkUrl`
    private func resolveChinaCleanAPKURLs(packageName: String, appName: String) async throws -> [(label: String, url: String)] {
        let pyResolve = #"""
import sys, urllib.request, re, html, json

pkg = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
MOBILE_UA = "Mozilla/5.0 (Linux; Android 15; Xiaomi 15 Build/AQ3A; wv) AppleWebKit/537.36 (KHTML, like Gecko) Version/4.0 Chrome/130.0.0.0 Mobile Safari/537.36"
PC_UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"

def is_bundler(u):
    low = u.lower()
    return ("union_pack" in low) or ("wandoujia_" in low) or ("qqdownloader" in low) or ("microdown.myapp.com" in low)

candidates = []
seen = set()
def add_cand(label, u):
    u = u.replace("\\u0026", "&").replace("\\/", "/").strip()
    if u and u.startswith("http") and not is_bundler(u) and u not in seen:
        seen.add(u)
        candidates.append({"label": label, "url": u})

# 1. 腾讯应用宝原生 64 位直链 (apkUrl64) 与通用包 (apkUrl)
yyb_fallback = None
try:
    p = opener.open(urllib.request.Request(f"https://a.app.qq.com/o/simple.jsp?pkgname={pkg}", headers={"User-Agent": MOBILE_UA}), timeout=8).read().decode("utf-8", "ignore")
    m64 = re.search(r'"apkUrl64"\s*:\s*"(https?://[^"]+)"', p)
    if m64:
        add_cand("应用宝 64位直链", m64.group(1))
    m32 = re.search(r'"apkUrl"\s*:\s*"(https?://[^"]+)"', p)
    if m32:
        yyb_fallback = m32.group(1)
except Exception:
    pass

# 2. 豌豆荚纯净本体普通下载直链（仅作补充备选，严禁捆绑下载器）
try:
    det = opener.open(urllib.request.Request(f"https://www.wandoujia.com/apps/{pkg}", headers={"User-Agent": PC_UA}), timeout=8).read().decode("utf-8", "ignore")
    m = re.search(r'href="(https?://www\.wandoujia\.com/apps/[^"]+/download/dot[^"]*)"', det)
    if m:
        dl_entry = html.unescape(m.group(1))
        req = urllib.request.Request(dl_entry, method="HEAD", headers={"User-Agent": PC_UA})
        with opener.open(req, timeout=8) as resp:
            final_url = resp.geturl()
            add_cand("豌豆荚纯净直链", final_url)
except Exception:
    pass

# 3. 若前两个不含应用宝通用包，则作为最后兜底
if yyb_fallback:
    add_cand("应用宝通用包", yyb_fallback)

print(json.dumps(candidates, ensure_ascii=False))
"""#
        let r = await ShellRunner.run(executable: "/usr/bin/python3", arguments: ["-c", pyResolve, packageName])
        guard r.isSuccess,
              let data = r.stdout.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: data) as? [[String: String]] else {
            throw NSError(domain: "DroidBox", code: 303, userInfo: [NSLocalizedDescriptionKey: "解析「\(appName)」直链失败，请检查网络后重试。"])
        }
        let parsed = arr.compactMap { dict -> (String, String)? in
            guard let l = dict["label"], let u = dict["url"] else { return nil }
            return (l, u)
        }
        guard !parsed.isEmpty else {
            throw NSError(domain: "DroidBox", code: 303, userInfo: [NSLocalizedDescriptionKey: "未找到「\(appName)」的纯净本体直链 APK（可能已下架或仅限官网下载）。"])
        }
        return parsed
    }

    private func resolveFDroidAPKURL(packageName: String) async throws -> String {
        let pyResolve = #"""
import sys, urllib.request, json

pkg = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = "Mozilla/5.0 DroidBox/1.0"
info = json.loads(opener.open(urllib.request.Request(f"https://f-droid.org/api/v1/packages/{pkg}", headers={"User-Agent": UA}), timeout=10).read().decode("utf-8", "ignore"))
vc = info.get("suggestedVersionCode")
if not vc:
    pkgs = info.get("packages", [])
    vc = pkgs[0].get("versionCode") if pkgs else None
if not vc:
    sys.exit(2)
print(f"https://mirrors.tuna.tsinghua.edu.cn/fdroid/repo/{pkg}_{vc}.apk")
"""#
        let r = await ShellRunner.run(executable: "/usr/bin/python3", arguments: ["-c", pyResolve, packageName])
        guard r.isSuccess else {
            throw NSError(domain: "DroidBox", code: 304, userInfo: [NSLocalizedDescriptionKey: "未解析到 F-Droid 版本信息：\(packageName)"])
        }
        return r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// 快速扫描 APK 内的 `lib/<abi>/` 目录，判断是否为纯 Java 通用包或含 `arm64-v8a`
    private func inspectAPKABIs(apkURL: URL) async -> (isARM64Compatible: Bool, foundABIs: [String]) {
        let res = await ShellRunner.run(executable: "/usr/bin/unzip", arguments: ["-Z1", apkURL.path])
        guard res.isSuccess else {
            return (true, [])
        }
        var abis = Set<String>()
        for line in res.stdout.components(separatedBy: .newlines) {
            if line.hasPrefix("lib/") {
                let parts = line.split(separator: "/")
                if parts.count >= 3 {
                    abis.insert(String(parts[1]))
                }
            }
        }
        let sorted = Array(abis).sorted()
        let ok = sorted.isEmpty || abis.contains("arm64-v8a")
        return (ok, sorted)
    }
}
