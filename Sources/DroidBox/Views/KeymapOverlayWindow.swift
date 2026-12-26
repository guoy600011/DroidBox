import SwiftUI
import AppKit

/// 原生透明悬浮窗口控制器：
/// - 游玩模式下完全鼠标穿透（ignoresMouseEvents = true），仅显示半透明键位提示与实时按压高亮
/// - 编辑模式下接管鼠标拖拽，支持直接在游戏画面上自由拖动 WASD 摇杆和各个技能键位置！
@MainActor
final class KeymapOverlayWindowController {
    private var panel: NSPanel?
    private weak var engine: KeymapEngine?
    private var onProfileChanged: ((KeymapProfile) -> Void)?

    func configure(engine: KeymapEngine, onProfileChanged: @escaping (KeymapProfile) -> Void) {
        self.engine = engine
        self.onProfileChanged = onProfileChanged
    }

    func updateFrame(_ frame: CGRect, isEditMode: Bool) {
        if panel == nil {
            createPanel()
        }
        guard let panel else { return }
        if panel.frame != frame {
            panel.setFrame(frame, display: true)
        }
        panel.ignoresMouseEvents = !isEditMode
        if !panel.isVisible {
            panel.orderFrontRegardless()
        }
    }

    func setEditMode(_ isEditMode: Bool) {
        panel?.ignoresMouseEvents = !isEditMode
        if isEditMode {
            panel?.orderFrontRegardless()
        }
    }

    func hide() {
        panel?.orderOut(nil)
    }

    private func createPanel() {
        guard let engine else { return }
        let p = NSPanel(
            contentRect: NSRect(x: 100, y: 100, width: 800, height: 450),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.level = .floating
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.ignoresMouseEvents = true

        let rootView = KeymapOverlayHUDView(
            engine: engine,
            onProfileUpdated: { [weak self] updated in
                self?.onProfileChanged?(updated)
            },
            onExitEditMode: { [weak self] in
                self?.setEditMode(false)
            }
        )
        p.contentView = NSHostingView(rootView: rootView)
        self.panel = p
    }
}

/// 悬浮在模拟器画面上的透明键位可视化与拖拽编辑视图
struct KeymapOverlayHUDView: View {
    @ObservedObject var engine: KeymapEngine
    let onProfileUpdated: (KeymapProfile) -> Void
    let onExitEditMode: () -> Void

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if engine.isEditMode {
                    RoundedRectangle(cornerRadius: 8)
                        .strokeBorder(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [8, 4]))
                        .background(Color.black.opacity(0.22))

                    VStack {
                        HStack(spacing: 10) {
                            Image(systemName: "hand.draw.fill")
                            Text("键位编辑模式：直接拖动下方圆圈对齐游戏按钮")
                                .font(.system(size: 12, weight: .semibold))
                            Button("完成并保存") {
                                engine.isEditMode = false
                                onExitEditMode()
                                onProfileUpdated(engine.activeProfile)
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.top, 8)
                        Spacer()
                    }
                }

                ForEach(engine.activeProfile.controls) { control in
                    overlayControlItem(control: control, containerSize: geo.size)
                }
            }
        }
    }

    @ViewBuilder
    private func overlayControlItem(control: KeymapControl, containerSize: CGSize) -> some View {
        let isPressed = engine.pressedControlIDs.contains(control.id)
        let posX = control.normalizedX * containerSize.width
        let posY = control.normalizedY * containerSize.height

        Group {
            if control.kind == .joystick {
                let diameter = max(84, min(140, containerSize.height * control.radius * 2.0))
                ZStack {
                    Circle()
                        .fill(Color.black.opacity(engine.isEditMode ? 0.50 : 0.25))
                        .overlay(
                            Circle().stroke(isPressed ? Color.cyan : Color.white.opacity(0.75), lineWidth: isPressed ? 2.5 : 1.5)
                        )
                    // 摇杆内部方向指示点
                    Circle()
                        .fill(isPressed ? Color.cyan : Color.white.opacity(0.85))
                        .frame(width: 24, height: 24)
                        .offset(
                            x: engine.joystickVector.dx * (diameter * 0.28),
                            y: engine.joystickVector.dy * (diameter * 0.28)
                        )
                    Text("W A S D")
                        .font(.system(size: 10, weight: .bold, design: .rounded))
                        .foregroundColor(.white)
                        .offset(y: diameter * 0.34)
                }
                .frame(width: diameter, height: diameter)
            } else {
                let size: CGFloat = control.kind == .rapidTap ? 46 : 40
                ZStack {
                    Circle()
                        .fill(isPressed ? Color.orange.opacity(0.85) : Color.black.opacity(engine.isEditMode ? 0.62 : 0.34))
                        .overlay(
                            Circle().stroke(
                                control.kind == .rapidTap ? Color.yellow : (isPressed ? Color.white : Color.white.opacity(0.8)),
                                lineWidth: isPressed ? 2.5 : 1.5
                            )
                        )
                    VStack(spacing: 1) {
                        Text(control.label)
                            .font(.system(size: 12, weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                        if control.kind == .rapidTap {
                            Text("连点")
                                .font(.system(size: 8, weight: .medium))
                                .foregroundColor(.yellow)
                        }
                    }
                }
                .frame(width: size, height: size)
            }
        }
        .position(x: posX, y: posY)
        .gesture(
            DragGesture()
                .onChanged { value in
                    guard engine.isEditMode else { return }
                    let nx = min(max(value.location.x / max(1, containerSize.width), 0.03), 0.97)
                    let ny = min(max(value.location.y / max(1, containerSize.height), 0.03), 0.97)
                    var updated = engine.activeProfile
                    if let idx = updated.controls.firstIndex(where: { $0.id == control.id }) {
                        updated.controls[idx].normalizedX = nx
                        updated.controls[idx].normalizedY = ny
                        engine.activeProfile = updated
                    }
                }
                .onEnded { _ in
                    guard engine.isEditMode else { return }
                    onProfileUpdated(engine.activeProfile)
                }
        )
    }
}
