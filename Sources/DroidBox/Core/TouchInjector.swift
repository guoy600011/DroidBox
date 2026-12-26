import Foundation
import Network

/// 毫秒级低延迟多点触控注入引擎：
/// 直连 Android Emulator Console TCP 端口（127.0.0.1:<port>），读取本地 ~/.emulator_console_auth_token 鉴权后，
/// 直接通过 Linux MT-B 多指触控协议（EV_ABS:ABS_MT_SLOT / ABS_MT_TRACKING_ID / ABS_MT_POSITION_X/Y）注入原生多点触控。
/// 相比传统 `adb shell input tap` 延迟从 ~300ms 降至 ~2ms，并真正支持“WASD 持续走位 + 同时多指释放技能”！
final class TouchInjector {
    private var connection: NWConnection?
    private let queue = DispatchQueue(label: "com.droidbox.touchinjector", qos: .userInteractive)
    private var isConnected = false
    private var isAuthenticated = false

    private var maxX: Int = 32767
    private var maxY: Int = 32767
    private var screenRotation: Int = 0 // 0=竖屏, 1=左横90°, 2=倒置180°, 3=右横270°
    private var nextTrackingId: Int = 100
    private var activeSlots: [Int: Int] = [:] // slot -> trackingId
    private var currentPort: Int = 0

    func updateGeometry(maxX: Int, maxY: Int, rotation: Int) {
        queue.async {
            self.maxX = max(1, maxX)
            self.maxY = max(1, maxY)
            self.screenRotation = rotation
        }
    }

    func connect(port: Int, onStatus: (@Sendable (Bool, String) -> Void)? = nil) {
        disconnect()
        currentPort = port

        let token = readAuthToken()
        guard let nwPort = NWEndpoint.Port(rawValue: UInt16(port)) else {
            onStatus?(false, "无效控制台端口：\(port)")
            return
        }

        let conn = NWConnection(host: "127.0.0.1", port: nwPort, using: .tcp)
        self.connection = conn

        conn.stateUpdateHandler = { [weak self] state in
            guard let self else { return }
            switch state {
            case .ready:
                self.isConnected = true
                // 启动读循环消费模拟器响应，防止 TCP 缓冲区塞满
                self.startDrainLoop(conn)
                if let token, !token.isEmpty {
                    self.sendRawLine("auth \(token)\n")
                    self.isAuthenticated = true
                    onStatus?(true, "已连接低延迟多点触控通道 (127.0.0.1:\(port))")
                } else {
                    self.isAuthenticated = true
                    onStatus?(true, "已连接触控通道 (免令牌模式，端口 \(port))")
                }
            case .failed(let err):
                self.isConnected = false
                onStatus?(false, "触控通道连接失败：\(err.localizedDescription)")
            case .cancelled:
                self.isConnected = false
            default:
                break
            }
        }
        conn.start(queue: queue)
    }

    func disconnect() {
        queue.async {
            self.releaseAllTouchesLocked()
            self.connection?.cancel()
            self.connection = nil
            self.isConnected = false
            self.isAuthenticated = false
            self.activeSlots.removeAll()
        }
    }

    /// 按下指定手指槽位（slot 0 专用于 WASD 摇杆，slot 1~9 用于技能与连点按键）
    func touchDown(slot: Int, normalizedX: Double, normalizedY: Double) {
        queue.async {
            guard self.isConnected else { return }
            let (rawX, rawY) = self.mapNormalizedToRaw(nx: normalizedX, ny: normalizedY)
            let trackId = self.nextTrackingId
            self.nextTrackingId += 1
            if self.nextTrackingId > 60000 { self.nextTrackingId = 100 }
            self.activeSlots[slot] = trackId

            let payload = """
            event send EV_ABS:ABS_MT_SLOT:\(slot)
            event send EV_ABS:ABS_MT_TRACKING_ID:\(trackId)
            event send EV_ABS:ABS_MT_POSITION_X:\(rawX)
            event send EV_ABS:ABS_MT_POSITION_Y:\(rawY)
            event send EV_ABS:ABS_MT_PRESSURE:128
            event send EV_KEY:BTN_TOUCH:1
            event send EV_SYN:0:0

            """
            self.sendRawLine(payload)
        }
    }

    /// 移动指定手指槽位（用于 WASD 摇杆顺滑拖动）
    func touchMove(slot: Int, normalizedX: Double, normalizedY: Double) {
        queue.async {
            guard self.isConnected, self.activeSlots[slot] != nil else { return }
            let (rawX, rawY) = self.mapNormalizedToRaw(nx: normalizedX, ny: normalizedY)
            let payload = """
            event send EV_ABS:ABS_MT_SLOT:\(slot)
            event send EV_ABS:ABS_MT_POSITION_X:\(rawX)
            event send EV_ABS:ABS_MT_POSITION_Y:\(rawY)
            event send EV_SYN:0:0

            """
            self.sendRawLine(payload)
        }
    }

    /// 抬起指定手指槽位（不影响其他正在按住的手指！）
    func touchUp(slot: Int) {
        queue.async {
            guard self.isConnected, self.activeSlots.removeValue(forKey: slot) != nil else { return }
            var payload = """
            event send EV_ABS:ABS_MT_SLOT:\(slot)
            event send EV_ABS:ABS_MT_TRACKING_ID:-1
            """
            if self.activeSlots.isEmpty {
                payload += "\nevent send EV_KEY:BTN_TOUCH:0"
            }
            payload += "\nevent send EV_SYN:0:0\n"
            self.sendRawLine(payload)
        }
    }

    private func releaseAllTouchesLocked() {
        guard isConnected else { return }
        for slot in activeSlots.keys {
            let payload = """
            event send EV_ABS:ABS_MT_SLOT:\(slot)
            event send EV_ABS:ABS_MT_TRACKING_ID:-1
            event send EV_SYN:0:0

            """
            sendRawLine(payload)
        }
        sendRawLine("event send EV_KEY:BTN_TOUCH:0\nevent send EV_SYN:0:0\n")
        activeSlots.removeAll()
    }

    /// 将当前视觉窗口上的归一化坐标 (0..1, 0..1) 依据 Android 当前旋转角精准映射为物理触控屏原始坐标
    private func mapNormalizedToRaw(nx: Double, ny: Double) -> (Int, Int) {
        let clampedX = min(max(nx, 0.0), 1.0)
        let clampedY = min(max(ny, 0.0), 1.0)

        let physX: Double
        let physY: Double
        switch screenRotation {
        case 1: // 横屏左转 90°（最常见手游横屏方向）
            physX = 1.0 - clampedY
            physY = clampedX
        case 2: // 倒置 180°
            physX = 1.0 - clampedX
            physY = 1.0 - clampedY
        case 3: // 横屏右转 270°
            physX = clampedY
            physY = 1.0 - clampedX
        default: // 竖屏 0°
            physX = clampedX
            physY = clampedY
        }

        return (
            Int((physX * Double(maxX)).rounded()),
            Int((physY * Double(maxY)).rounded())
        )
    }

    private func sendRawLine(_ text: String) {
        guard let conn = connection, let data = text.data(using: .utf8) else { return }
        conn.send(content: data, completion: .contentProcessed { _ in })
    }

    private func startDrainLoop(_ conn: NWConnection) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [weak self] _, _, isComplete, error in
            if !isComplete && error == nil {
                self?.startDrainLoop(conn)
            }
        }
    }

    private func readAuthToken() -> String? {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            home.appendingPathComponent(".emulator_console_auth_token"),
            DroidBoxPaths.appSupportRoot.appendingPathComponent("android_user/.emulator_console_auth_token")
        ]
        for url in candidates {
            if let content = try? String(contentsOf: url, encoding: .utf8) {
                let trimmed = content.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { return trimmed }
            }
        }
        return nil
    }
}
