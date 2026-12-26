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

/// 负责国内免梯实时搜索 App、解析纯净本体 APK 直链（拦截流氓捆绑包）、下载到临时目录供 ADB 一键安装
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

    /// 解析纯净本体 APK 直链并下载到本地缓存，自动拦截捆绑下载器
    func downloadCleanAPK(
        for app: AppSearchResult,
        onLog: @escaping @Sendable (String) -> Void
    ) async throws -> URL {
        try DroidBoxPaths.ensureDirectoriesExist()
        onLog("🔎 正在解析「\(app.name)」(\(app.packageName)) 的纯净本体 APK 直链...")

        let apkURLStr: String
        switch app.source {
        case .chinaMainstream:
            let pyResolve = #"""
import sys, urllib.request, re, html

pkg = sys.argv[1]
opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0 Safari/537.36"
detail_url = f"https://www.wandoujia.com/apps/{pkg}"
page = opener.open(urllib.request.Request(detail_url, headers={"User-Agent": UA}), timeout=10).read().decode("utf-8", "ignore")

# 仅提取「普通下载」直链，严禁走捆绑高速下载器
m = re.search(r'href="(https?://www\.wandoujia\.com/apps/[^"]+/download/dot[^"]*)"', page)
if not m:
    sys.exit(2)
dl_entry = html.unescape(m.group(1))

# 跟随重定向校验真实 APK 地址，确认不是捆绑壳
req = urllib.request.Request(dl_entry, method="HEAD", headers={"User-Agent": UA})
with opener.open(req, timeout=10) as resp:
    final_url = resp.geturl()
    lower = final_url.lower()
    if "union_pack" in lower or "wandoujia_" in lower:
        sys.stderr.write("BLOCKED_BUNDLER:" + final_url)
        sys.exit(3)
    print(final_url)
"""#
            let r = await ShellRunner.run(executable: "/usr/bin/python3", arguments: ["-c", pyResolve, app.packageName])
            guard r.isSuccess else {
                if r.stderr.contains("BLOCKED_BUNDLER") {
                    throw NSError(domain: "DroidBox", code: 302, userInfo: [NSLocalizedDescriptionKey: "检测到该页面返回捆绑下载器，已自动拦截。请前往官网下载 APK 后拖入安装。"])
                }
                throw NSError(domain: "DroidBox", code: 303, userInfo: [NSLocalizedDescriptionKey: "未找到「\(app.name)」的纯净直链 APK（可能已下架或仅限官网下载）。"])
            }
            apkURLStr = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)

        case .fdroidOpenSource:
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
            let r = await ShellRunner.run(executable: "/usr/bin/python3", arguments: ["-c", pyResolve, app.packageName])
            guard r.isSuccess else {
                throw NSError(domain: "DroidBox", code: 304, userInfo: [NSLocalizedDescriptionKey: "未解析到 F-Droid 版本信息：\(app.packageName)"])
            }
            apkURLStr = r.stdout.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        let safeFileName = app.packageName.replacingOccurrences(of: "/", with: "_") + ".apk"
        let destURL = DroidBoxPaths.tempDir.appendingPathComponent(safeFileName)
        try? FileManager.default.removeItem(at: destURL)

        onLog("⬇️ 开始免梯直连下载「\(app.name)」APK...")
        let dl = await ShellRunner.run(
            executable: "/usr/bin/curl",
            arguments: [
                "-fL", "--noproxy", "*", "--retry", "2", "--connect-timeout", "15",
                "-A", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7)",
                "--no-progress-meter",
                "-o", destURL.path,
                apkURLStr
            ],
            onOutput: onLog
        )
        guard dl.isSuccess, FileManager.default.fileExists(atPath: destURL.path) else {
            throw NSError(domain: "DroidBox", code: 305, userInfo: [NSLocalizedDescriptionKey: "下载 APK 失败：\(dl.stderr)"])
        }

        let attrs = try? FileManager.default.attributesOfItem(atPath: destURL.path)
        let sizeMB = Double((attrs?[.size] as? NSNumber)?.int64Value ?? 0) / (1024 * 1024)
        onLog(String(format: "✅ 下载完成（%.1f MB），准备自动安装到手机...", sizeMB))
        return destURL
    }
}
