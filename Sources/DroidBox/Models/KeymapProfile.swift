import Foundation

/// 键鼠映射控件类型
enum KeymapControlKind: String, Codable, CaseIterable {
    case joystick = "WASD 摇杆"
    case tapKey = "单点按键"
    case rapidTap = "连点按键"
}

/// 单个映射点位（全部采用 0.0~1.0 归一化屏幕坐标，自适应任意窗口缩放与分辨率）
struct KeymapControl: Codable, Identifiable, Equatable {
    var id: String = UUID().uuidString
    var kind: KeymapControlKind
    var label: String           // 显示文字，如 "WASD", "Q", "Space"
    var keyCode: UInt16         // macOS virtual keyCode（单点/连点生效；摇杆固定 WASD 或方向键）
    var normalizedX: Double     // 0.0 (左) ~ 1.0 (右)
    var normalizedY: Double     // 0.0 (上) ~ 1.0 (下)
    var radius: Double          // 摇杆推动半径（归一化比例，默认 0.085）
    var rapidHz: Double         // 连点频率（次/秒）

    static func makeJoystick(x: Double = 0.16, y: Double = 0.74, radius: Double = 0.085) -> KeymapControl {
        KeymapControl(
            kind: .joystick,
            label: "WASD",
            keyCode: 0,
            normalizedX: x,
            normalizedY: y,
            radius: radius,
            rapidHz: 0
        )
    }

    static func makeTap(label: String, keyCode: UInt16, x: Double, y: Double, rapid: Bool = false) -> KeymapControl {
        KeymapControl(
            kind: rapid ? .rapidTap : .tapKey,
            label: label,
            keyCode: keyCode,
            normalizedX: x,
            normalizedY: y,
            radius: 0.04,
            rapidHz: rapid ? 10.0 : 0
        )
    }
}

/// 一套完整的手游键位配置方案
struct KeymapProfile: Codable, Identifiable, Equatable {
    var id: String
    var name: String
    var description: String
    var controls: [KeymapControl]

    /// macOS 常用虚拟键码映射表（美式键盘布局标准虚拟键码）
    enum MacKeyCode {
        static let a: UInt16 = 0
        static let s: UInt16 = 1
        static let d: UInt16 = 2
        static let f: UInt16 = 3
        static let g: UInt16 = 5
        static let c: UInt16 = 8
        static let v: UInt16 = 9
        static let b: UInt16 = 11
        static let q: UInt16 = 12
        static let w: UInt16 = 13
        static let e: UInt16 = 14
        static let r: UInt16 = 15
        static let key1: UInt16 = 18
        static let key2: UInt16 = 19
        static let key3: UInt16 = 20
        static let key4: UInt16 = 21
        static let space: UInt16 = 49
        static let tab: UInt16 = 48
        static let shift: UInt16 = 56
        static let j: UInt16 = 38
        static let k: UInt16 = 40
        static let l: UInt16 = 37
        static let u: UInt16 = 32
        static let i: UInt16 = 34
    }

    static func keyName(for keyCode: UInt16) -> String {
        switch keyCode {
        case MacKeyCode.a: return "A"
        case MacKeyCode.s: return "S"
        case MacKeyCode.d: return "D"
        case MacKeyCode.f: return "F"
        case MacKeyCode.g: return "G"
        case MacKeyCode.c: return "C"
        case MacKeyCode.v: return "V"
        case MacKeyCode.b: return "B"
        case MacKeyCode.q: return "Q"
        case MacKeyCode.w: return "W"
        case MacKeyCode.e: return "E"
        case MacKeyCode.r: return "R"
        case MacKeyCode.key1: return "1"
        case MacKeyCode.key2: return "2"
        case MacKeyCode.key3: return "3"
        case MacKeyCode.key4: return "4"
        case MacKeyCode.space: return "Space"
        case MacKeyCode.tab: return "Tab"
        case MacKeyCode.j: return "J"
        case MacKeyCode.k: return "K"
        case MacKeyCode.l: return "L"
        case MacKeyCode.u: return "U"
        case MacKeyCode.i: return "I"
        default: return "Key(\(keyCode))"
        }
    }

    static let builtInPresets: [KeymapProfile] = [
        KeymapProfile(
            id: "preset_moba",
            name: "MOBA 竞技通用 (王者荣耀/LOLM)",
            description: "左手 WASD 走位摇杆，右手 J 普攻、Q/E/R 技能、F 召唤师技能、B 回城、1/2/3 加点或装备。",
            controls: [
                .makeJoystick(x: 0.16, y: 0.74, radius: 0.085),
                .makeTap(label: "J", keyCode: MacKeyCode.j, x: 0.89, y: 0.81),
                .makeTap(label: "Q", keyCode: MacKeyCode.q, x: 0.76, y: 0.85),
                .makeTap(label: "E", keyCode: MacKeyCode.e, x: 0.80, y: 0.67),
                .makeTap(label: "R", keyCode: MacKeyCode.r, x: 0.89, y: 0.56),
                .makeTap(label: "F", keyCode: MacKeyCode.f, x: 0.68, y: 0.86),
                .makeTap(label: "B", keyCode: MacKeyCode.b, x: 0.58, y: 0.87),
                .makeTap(label: "Space", keyCode: MacKeyCode.space, x: 0.89, y: 0.81, rapid: true)
            ]
        ),
        KeymapProfile(
            id: "preset_arpg",
            name: "动作 RPG 通用 (原神/鸣潮/崩铁)",
            description: "WASD 移动，Space 跳跃/闪避，J/K/L/E/Q 释放连招与大招，F 交互拾取。",
            controls: [
                .makeJoystick(x: 0.15, y: 0.73, radius: 0.085),
                .makeTap(label: "Space", keyCode: MacKeyCode.space, x: 0.89, y: 0.68),
                .makeTap(label: "J", keyCode: MacKeyCode.j, x: 0.85, y: 0.82),
                .makeTap(label: "E", keyCode: MacKeyCode.e, x: 0.76, y: 0.82),
                .makeTap(label: "Q", keyCode: MacKeyCode.q, x: 0.78, y: 0.64),
                .makeTap(label: "F", keyCode: MacKeyCode.f, x: 0.66, y: 0.52),
                .makeTap(label: "1", keyCode: MacKeyCode.key1, x: 0.92, y: 0.28),
                .makeTap(label: "2", keyCode: MacKeyCode.key2, x: 0.92, y: 0.39),
                .makeTap(label: "3", keyCode: MacKeyCode.key3, x: 0.92, y: 0.50)
            ]
        ),
        KeymapProfile(
            id: "preset_fps",
            name: "射击战术通用 (和平精英/使命召唤)",
            description: "WASD 移动，Space 跳跃，C 蹲下，R 换弹，F 拾取，J 开火，K 开镜。",
            controls: [
                .makeJoystick(x: 0.16, y: 0.73, radius: 0.09),
                .makeTap(label: "J", keyCode: MacKeyCode.j, x: 0.87, y: 0.76),
                .makeTap(label: "K", keyCode: MacKeyCode.k, x: 0.91, y: 0.52),
                .makeTap(label: "Space", keyCode: MacKeyCode.space, x: 0.92, y: 0.64),
                .makeTap(label: "C", keyCode: MacKeyCode.c, x: 0.83, y: 0.88),
                .makeTap(label: "R", keyCode: MacKeyCode.r, x: 0.74, y: 0.86),
                .makeTap(label: "F", keyCode: MacKeyCode.f, x: 0.66, y: 0.45),
                .makeTap(label: "Tab", keyCode: MacKeyCode.tab, x: 0.14, y: 0.90)
            ]
        )
    ]
}
