import SwiftUI

final class KeymapConfigUIState: ObservableObject {
    @Published var newKeyCode: UInt16 = KeymapProfile.MacKeyCode.g
    @Published var isRapidMode = false
}

struct KeymapConfigView: View {
    @EnvironmentObject var store: AppStore
    @StateObject private var ui = KeymapConfigUIState()

    private let selectableKeys: [(String, UInt16)] = [
        ("Q", KeymapProfile.MacKeyCode.q),
        ("E", KeymapProfile.MacKeyCode.e),
        ("R", KeymapProfile.MacKeyCode.r),
        ("F", KeymapProfile.MacKeyCode.f),
        ("G", KeymapProfile.MacKeyCode.g),
        ("C", KeymapProfile.MacKeyCode.c),
        ("V", KeymapProfile.MacKeyCode.v),
        ("B", KeymapProfile.MacKeyCode.b),
        ("J", KeymapProfile.MacKeyCode.j),
        ("K", KeymapProfile.MacKeyCode.k),
        ("L", KeymapProfile.MacKeyCode.l),
        ("U", KeymapProfile.MacKeyCode.u),
        ("I", KeymapProfile.MacKeyCode.i),
        ("1", KeymapProfile.MacKeyCode.key1),
        ("2", KeymapProfile.MacKeyCode.key2),
        ("3", KeymapProfile.MacKeyCode.key3),
        ("4", KeymapProfile.MacKeyCode.key4),
        ("Space", KeymapProfile.MacKeyCode.space),
        ("Tab", KeymapProfile.MacKeyCode.tab)
    ]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("低延迟手游键鼠映射中心")
                            .font(.title2.bold())
                        Text("直连虚拟机多点触控协议（~2ms 延迟），支持边按 WASD 走位边并发释放多个技能，并附带透明可视化摆键悬浮层。")
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    Spacer()

                    if !store.keymapEngine.hasAccessibilityPermission {
                        Button("授权 macOS 辅助功能") {
                            store.keymapEngine.checkAccessibilityPermission(prompt: true)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.orange)
                    } else {
                        Label("辅助功能已授权", systemImage: "checkmark.seal.fill")
                            .font(.caption.bold())
                            .foregroundColor(.green)
                    }
                }

                // 实时开关与悬浮层控制
                GroupBox("当前映射状态") {
                    HStack(spacing: 12) {
                        Circle()
                            .fill(store.keymapEngine.isActive ? Color.green : Color.gray)
                            .frame(width: 10, height: 10)
                        Text(store.keymapEngine.statusMessage)
                            .font(.subheadline)
                        Spacer()

                        Toggle("多开键鼠同步器（同步操作全部运行中分身）", isOn: $store.syncKeymapToAllRunning)
                            .toggleStyle(.switch)

                        Toggle("显示透明按键提示", isOn: $store.showOverlayHUD)
                            .toggleStyle(.switch)

                        if store.keymapEngine.isActive {
                            Button(store.keymapEngine.isEditMode ? "保存拖拽位置" : "拖拽摆键") {
                                store.toggleKeymapEditMode()
                            }
                            .buttonStyle(.bordered)

                            Button("关闭映射", role: .destructive) {
                                store.stopKeymap()
                            }
                        } else if let runningInst = store.instances.first(where: { store.runtimeStates[$0.id]?.isRunning == true }) {
                            Button("在「\(runningInst.displayName)」上启动映射") {
                                var bound = runningInst
                                bound.keymapProfileId = store.selectedKeymapProfileId
                                store.toggleKeymap(for: bound)
                            }
                            .buttonStyle(.borderedProminent)
                        } else {
                            Text("请先启动任意一台虚拟机")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // 方案选择
                GroupBox("键位预设方案") {
                    VStack(alignment: .leading, spacing: 10) {
                        Picker("当前编辑方案", selection: $store.selectedKeymapProfileId) {
                            ForEach(store.keymapProfiles) { p in
                                Text(p.name).tag(p.id)
                            }
                        }
                        .onChange(of: store.selectedKeymapProfileId) { _, _ in
                            if store.keymapEngine.isActive {
                                store.keymapEngine.updateProfile(store.selectedKeymapProfile)
                            }
                        }

                        Text(store.selectedKeymapProfile.description)
                            .font(.caption)
                            .foregroundColor(.secondary)
                    }
                    .padding(.top, 4)
                }

                // 当前方案包含的所有按键
                GroupBox("按键明细（开启映射后可直接在模拟器画面上拖动微调坐标）") {
                    VStack(alignment: .leading, spacing: 10) {
                        let profile = store.selectedKeymapProfile
                        ForEach(profile.controls) { ctrl in
                            HStack {
                                Image(systemName: ctrl.kind == .joystick ? "dpad.fill" : (ctrl.kind == .rapidTap ? "bolt.circle.fill" : "circle.circle"))
                                    .foregroundColor(ctrl.kind == .joystick ? .cyan : (ctrl.kind == .rapidTap ? .orange : .accentColor))
                                Text(ctrl.kind.rawValue)
                                    .font(.caption.bold())
                                    .frame(width: 74, alignment: .leading)
                                Text("按键：\(ctrl.label)")
                                    .font(.system(size: 13, weight: .semibold, design: .monospaced))
                                    .frame(width: 90, alignment: .leading)
                                Text(String(format: "屏幕位置 (%.0f%%, %.0f%%)", ctrl.normalizedX * 100, ctrl.normalizedY * 100))
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                                Spacer()
                                if ctrl.kind != .joystick {
                                    Button("移除", role: .destructive) {
                                        var updated = profile
                                        updated.controls.removeAll { $0.id == ctrl.id }
                                        store.saveKeymapProfile(updated)
                                    }
                                    .controlSize(.small)
                                }
                            }
                            Divider()
                        }

                        // 添加新技能按键
                        HStack(spacing: 10) {
                            Picker("添加按键", selection: $ui.newKeyCode) {
                                ForEach(selectableKeys, id: \.1) { item in
                                    Text(item.0).tag(item.1)
                                }
                            }
                            .frame(width: 150)

                            Toggle("设为连点键 (10次/秒)", isOn: $ui.isRapidMode)

                            Spacer()

                            Button("添加到当前方案") {
                                var updated = store.selectedKeymapProfile
                                let label = KeymapProfile.keyName(for: ui.newKeyCode)
                                updated.controls.append(.makeTap(
                                    label: label,
                                    keyCode: ui.newKeyCode,
                                    x: 0.5,
                                    y: 0.5,
                                    rapid: ui.isRapidMode
                                ))
                                store.saveKeymapProfile(updated)
                                store.showToast("已添加按键 \(label)（点击「拖拽摆键」拖到游戏对应技能图标上即可）")
                            }
                            .buttonStyle(.borderedProminent)
                        }
                        .padding(.top, 4)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(20)
        }
    }
}
