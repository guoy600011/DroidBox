import Foundation

/// 统一管理 DroidBox 的隔离目录，不污染用户系统目录
struct DroidBoxPaths {
    static let appSupportRoot: URL = {
        let fm = FileManager.default
        let base = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        return base.appendingPathComponent("DroidBox", isDirectory: true)
    }()

    static let jdkDir = appSupportRoot.appendingPathComponent("jdk", isDirectory: true)
    static let sdkDir = appSupportRoot.appendingPathComponent("sdk", isDirectory: true)
    static let avdDir = appSupportRoot.appendingPathComponent("avd", isDirectory: true)
    static let profilesDir = appSupportRoot.appendingPathComponent("profiles", isDirectory: true)
    static let keymapsDir = appSupportRoot.appendingPathComponent("keymaps", isDirectory: true)
    static let tempDir = appSupportRoot.appendingPathComponent("tmp", isDirectory: true)

    static let cmdlineToolsBinDir = sdkDir
        .appendingPathComponent("cmdline-tools", isDirectory: true)
        .appendingPathComponent("latest", isDirectory: true)
        .appendingPathComponent("bin", isDirectory: true)

    static let platformToolsDir = sdkDir.appendingPathComponent("platform-tools", isDirectory: true)
    static let emulatorDir = sdkDir.appendingPathComponent("emulator", isDirectory: true)
    static let scrcpyDir = appSupportRoot.appendingPathComponent("scrcpy", isDirectory: true)
    static let rootKitsDir = appSupportRoot.appendingPathComponent("root_kits", isDirectory: true)

    static var sdkManagerPath: URL { cmdlineToolsBinDir.appendingPathComponent("sdkmanager") }
    static var avdManagerPath: URL { cmdlineToolsBinDir.appendingPathComponent("avdmanager") }
    static var adbPath: URL { platformToolsDir.appendingPathComponent("adb") }
    static var emulatorBinaryPath: URL { emulatorDir.appendingPathComponent("emulator") }
    static var scrcpyBinaryPath: URL { scrcpyDir.appendingPathComponent("scrcpy") }
    static var scrcpyServerPath: URL { scrcpyDir.appendingPathComponent("scrcpy-server") }
    static var scrcpyDisplayAppURL: URL { scrcpyDir.appendingPathComponent("DroidBoxDisplay.app", isDirectory: true) }
    static var scrcpyDisplayAppExecURL: URL { scrcpyDisplayAppURL.appendingPathComponent("Contents/MacOS/DroidBoxDisplay") }
    static var scrcpyDisplayAppServerURL: URL { scrcpyDisplayAppURL.appendingPathComponent("Contents/Resources/scrcpy-server") }
    static var magiskApkPath: URL { rootKitsDir.appendingPathComponent("Magisk.apk") }
    static func magiskRamdiskPath(apiVersion: String) -> URL {
        rootKitsDir.appendingPathComponent("ramdisk_magisk_\(apiVersion).img")
    }
    static var hasCleanDisplayEngine: Bool {
        let fm = FileManager.default
        let hasRaw = fm.isExecutableFile(atPath: scrcpyBinaryPath.path) &&
                     fm.fileExists(atPath: scrcpyServerPath.path)
        let hasBundled = fm.isExecutableFile(atPath: scrcpyDisplayAppExecURL.path) &&
                         fm.fileExists(atPath: scrcpyDisplayAppServerURL.path)
        return hasRaw || hasBundled
    }

    /// 将命令行版 scrcpy 自动封装为带有正规 CFBundleIdentifier (com.droidbox.display) 与代码签名的 macOS .app，
    /// 彻底解决 macOS 15+ 截屏/辅助功能工具拦截裸 CLI 窗口（报「应用身份或隐私状态变化」）的问题
    @discardableResult
    static func ensureScrcpyDisplayAppBundle() -> URL? {
        let fm = FileManager.default
        guard fm.isExecutableFile(atPath: scrcpyBinaryPath.path),
              fm.fileExists(atPath: scrcpyServerPath.path) else {
            return fm.isExecutableFile(atPath: scrcpyDisplayAppExecURL.path) ? scrcpyDisplayAppExecURL : nil
        }

        let appURL = scrcpyDisplayAppURL
        let macOSDir = appURL.appendingPathComponent("Contents/MacOS", isDirectory: true)
        let resDir = appURL.appendingPathComponent("Contents/Resources", isDirectory: true)
        let plistURL = appURL.appendingPathComponent("Contents/Info.plist")
        let execURL = scrcpyDisplayAppExecURL
        let serverURL = scrcpyDisplayAppServerURL

        // 若已封装且与源 scrcpy 二进制大小一致且存在签名目录，直接复用
        let sigDir = appURL.appendingPathComponent("Contents/_CodeSignature")
        if fm.isExecutableFile(atPath: execURL.path),
           fm.fileExists(atPath: plistURL.path),
           fm.fileExists(atPath: serverURL.path),
           fm.fileExists(atPath: sigDir.path) {
            let srcSize = (try? fm.attributesOfItem(atPath: scrcpyBinaryPath.path)[.size] as? NSNumber)?.int64Value ?? -1
            let dstSize = (try? fm.attributesOfItem(atPath: execURL.path)[.size] as? NSNumber)?.int64Value ?? -2
            if srcSize == dstSize && srcSize > 0 {
                return execURL
            }
        }

        do {
            try? fm.removeItem(at: appURL)
            try fm.createDirectory(at: macOSDir, withIntermediateDirectories: true)
            try fm.createDirectory(at: resDir, withIntermediateDirectories: true)

            try fm.copyItem(at: scrcpyBinaryPath, to: execURL)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: execURL.path)
            try fm.copyItem(at: scrcpyServerPath, to: serverURL)

            if let iconURL = Bundle.main.url(forResource: "AppIcon", withExtension: "icns") {
                try? fm.copyItem(at: iconURL, to: resDir.appendingPathComponent("AppIcon.icns"))
            }

            let plistContent = """
            <?xml version="1.0" encoding="UTF-8"?>
            <!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
            <plist version="1.0">
            <dict>
                <key>CFBundleDevelopmentRegion</key>
                <string>zh_CN</string>
                <key>CFBundleExecutable</key>
                <string>DroidBoxDisplay</string>
                <key>CFBundleIconFile</key>
                <string>AppIcon</string>
                <key>CFBundleIdentifier</key>
                <string>com.droidbox.display</string>
                <key>CFBundleInfoDictionaryVersion</key>
                <string>6.0</string>
                <key>CFBundleName</key>
                <string>DroidBox Phone</string>
                <key>CFBundleDisplayName</key>
                <string>DroidBox Phone</string>
                <key>CFBundlePackageType</key>
                <string>APPL</string>
                <key>CFBundleShortVersionString</key>
                <string>1.5.0</string>
                <key>CFBundleVersion</key>
                <string>150</string>
                <key>LSMinimumSystemVersion</key>
                <string>14.0</string>
                <key>NSHighResolutionCapable</key>
                <true/>
            </dict>
            </plist>
            """
            try plistContent.write(to: plistURL, atomically: true, encoding: .utf8)

            // 绑定 Info.plist 并进行标准本地 Ad-Hoc 代码签名
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--deep", "--sign", "-", appURL.path]
            sign.standardOutput = Pipe()
            sign.standardError = Pipe()
            try sign.run()
            sign.waitUntilExit()

            let xattr = Process()
            xattr.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
            xattr.arguments = ["-dr", "com.apple.quarantine", appURL.path]
            xattr.standardOutput = Pipe()
            xattr.standardError = Pipe()
            try? xattr.run()
            xattr.waitUntilExit()

            return fm.isExecutableFile(atPath: execURL.path) ? execURL : scrcpyBinaryPath
        } catch {
            return scrcpyBinaryPath
        }
    }

    /// 自动查找便携版 JDK 的 JAVA_HOME（优先 DroidBox 内置，其次系统已安装）
    static func resolveJavaHome() -> URL? {
        let fm = FileManager.default
        if let items = try? fm.contentsOfDirectory(at: jdkDir, includingPropertiesForKeys: nil) {
            for item in items {
                let candidate1 = item.appendingPathComponent("Contents/Home", isDirectory: true)
                if fm.isExecutableFile(atPath: candidate1.appendingPathComponent("bin/java").path) {
                    return candidate1
                }
                if fm.isExecutableFile(atPath: item.appendingPathComponent("bin/java").path) {
                    return item
                }
            }
        }
        let direct = jdkDir.appendingPathComponent("Contents/Home", isDirectory: true)
        if fm.isExecutableFile(atPath: direct.appendingPathComponent("bin/java").path) {
            return direct
        }
        return nil
    }

    static func ensureDirectoriesExist() throws {
        let fm = FileManager.default
        for dir in [appSupportRoot, jdkDir, sdkDir, avdDir, profilesDir, keymapsDir, tempDir, rootKitsDir] {
            if !fm.fileExists(atPath: dir.path) {
                try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            }
        }
    }

    static func baseEnvironment() -> [String: String] {
        var env = ProcessInfo.processInfo.environment
        env["ANDROID_HOME"] = sdkDir.path
        env["ANDROID_SDK_ROOT"] = sdkDir.path
        env["ANDROID_AVD_HOME"] = avdDir.path
        env["ANDROID_USER_HOME"] = appSupportRoot.appendingPathComponent("android_user").path

        var pathParts: [String] = [
            cmdlineToolsBinDir.path,
            platformToolsDir.path,
            emulatorDir.path
        ]
        if let javaHome = resolveJavaHome() {
            env["JAVA_HOME"] = javaHome.path
            pathParts.insert(javaHome.appendingPathComponent("bin").path, at: 0)
        }
        let existingPath = env["PATH"] ?? "/usr/bin:/bin:/usr/sbin:/sbin"
        env["PATH"] = (pathParts + [existingPath]).joined(separator: ":")
        return env
    }
}

struct ShellResult: Sendable {
    let exitCode: Int32
    let stdout: String
    let stderr: String

    var isSuccess: Bool { exitCode == 0 }
    var combinedOutput: String {
        [stdout, stderr].filter { !$0.isEmpty }.joined(separator: "\n")
    }
}

/// 异步命令行执行工具，支持流式日志与自定义环境变量
enum ShellRunner {
    static func run(
        executable: String,
        arguments: [String] = [],
        environment: [String: String]? = nil,
        currentDirectory: URL? = nil,
        stdinInput: String? = nil,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async -> ShellResult {
        await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: executable)
                process.arguments = arguments
                process.environment = environment ?? DroidBoxPaths.baseEnvironment()
                if let currentDirectory {
                    process.currentDirectoryURL = currentDirectory
                }

                let outPipe = Pipe()
                let errPipe = Pipe()
                process.standardOutput = outPipe
                process.standardError = errPipe

                let inPipe = Pipe()
                if stdinInput != nil {
                    process.standardInput = inPipe
                }

                let lock = NSLock()
                var outData = Data()
                var errData = Data()

                outPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty { return }
                    lock.lock()
                    outData.append(chunk)
                    lock.unlock()
                    if let onOutput, let text = String(data: chunk, encoding: .utf8) {
                        onOutput(text)
                    }
                }

                errPipe.fileHandleForReading.readabilityHandler = { handle in
                    let chunk = handle.availableData
                    if chunk.isEmpty { return }
                    lock.lock()
                    errData.append(chunk)
                    lock.unlock()
                    if let onOutput, let text = String(data: chunk, encoding: .utf8) {
                        onOutput(text)
                    }
                }

                do {
                    try process.run()
                    if let stdinInput, let data = stdinInput.data(using: .utf8) {
                        inPipe.fileHandleForWriting.write(data)
                        try? inPipe.fileHandleForWriting.close()
                    }
                    process.waitUntilExit()
                } catch {
                    outPipe.fileHandleForReading.readabilityHandler = nil
                    errPipe.fileHandleForReading.readabilityHandler = nil
                    continuation.resume(returning: ShellResult(
                        exitCode: -1,
                        stdout: "",
                        stderr: "无法启动进程 \(executable): \(error.localizedDescription)"
                    ))
                    return
                }

                outPipe.fileHandleForReading.readabilityHandler = nil
                errPipe.fileHandleForReading.readabilityHandler = nil

                let remOut = outPipe.fileHandleForReading.readDataToEndOfFile()
                let remErr = errPipe.fileHandleForReading.readDataToEndOfFile()
                lock.lock()
                if !remOut.isEmpty { outData.append(remOut) }
                if !remErr.isEmpty { errData.append(remErr) }
                let finalOut = String(data: outData, encoding: .utf8) ?? ""
                let finalErr = String(data: errData, encoding: .utf8) ?? ""
                lock.unlock()

                continuation.resume(returning: ShellResult(
                    exitCode: process.terminationStatus,
                    stdout: finalOut,
                    stderr: finalErr
                ))
            }
        }
    }

    static func runShell(
        _ command: String,
        environment: [String: String]? = nil,
        stdinInput: String? = nil,
        onOutput: (@Sendable (String) -> Void)? = nil
    ) async -> ShellResult {
        await run(
            executable: "/bin/zsh",
            arguments: ["-c", command],
            environment: environment,
            stdinInput: stdinInput,
            onOutput: onOutput
        )
    }
}
