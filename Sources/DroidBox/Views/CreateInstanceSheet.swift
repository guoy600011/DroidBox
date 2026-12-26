import SwiftUI

final class CreateInstanceUIState: ObservableObject {
    @Published var name = "我的安卓手机"
    @Published var selectedImageId: String = AndroidSystemImageItem.catalog[0].id
    @Published var selectedPreset: DeviceScreenPreset = .flagshipPhone
    @Published var selectedPhoneModelId: String = PhoneModelPreset.all[0].id
    @Published var selectedCarrier: CarrierPreset = .chinaUnicom
    @Published var cpuCores = 4
    @Published var ramMB = 4096
    @Published var enableChinaOpt = true
    @Published var isCreating = false
}

struct CreateInstanceSheet: View {
    @EnvironmentObject var store: AppStore
    @Environment(\.dismiss) var dismiss
    @StateObject private var ui = CreateInstanceUIState()

    private var installedCatalogImages: [AndroidSystemImageItem] {
        AndroidSystemImageItem.catalog.filter { store.toolchainStatus.installedImages.contains($0.sdkPackage) }
    }

    private var selectedImage: AndroidSystemImageItem? {
        installedCatalogImages.first(where: { $0.id == ui.selectedImageId }) ?? installedCatalogImages.first
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack {
                VStack(alignment: .leading, spacing: 3) {
                    Text("新建真机安卓手机虚拟机")
                        .font(.title3.bold())
                    Text("原生 ARM64 硬件虚拟化 · 严格遵循真机手机 DPI 规范防平板误判")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            if installedCatalogImages.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.largeTitle)
                        .foregroundColor(.orange)
                    Text("尚未下载任何 Android ARM64 系统镜像")
                        .font(.headline)
                    Text("请先前往左侧「系统镜像中心」下载一个镜像（推荐最新 Android 17 纯净无谷歌版），下载完即可秒建多台手机。")
                        .font(.caption)
                        .foregroundColor(.secondary)
                        .multilineTextAlignment(.center)
                    Button("前往系统镜像中心") {
                        store.selectedTab = .images
                        dismiss()
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity)
                .padding(24)
            } else {
                Form {
                    TextField("实例名称", text: $ui.name)

                    Picker("Android 系统版本", selection: $ui.selectedImageId) {
                        ForEach(installedCatalogImages) { img in
                            Text("\(img.shortLabel) [\(img.apiLabel)]").tag(img.id)
                        }
                    }

                    Picker("真机屏幕规格", selection: $ui.selectedPreset) {
                        ForEach(DeviceScreenPreset.allCases) { preset in
                            Text(preset.rawValue).tag(preset)
                        }
                    }

                    Picker("伪装真机机型", selection: $ui.selectedPhoneModelId) {
                        ForEach(PhoneModelPreset.all) { m in
                            Text(m.displayName).tag(m.id)
                        }
                    }

                    Picker("虚拟 SIM 卡运营商", selection: $ui.selectedCarrier) {
                        ForEach(CarrierPreset.allCases) { carrier in
                            Text(carrier.rawValue).tag(carrier)
                        }
                    }

                    Stepper("CPU 核心：\(ui.cpuCores) 核", value: $ui.cpuCores, in: 2...8)
                    Stepper("分配内存：\(ui.ramMB / 1024) GB (\(ui.ramMB) MB)", value: $ui.ramMB, in: 2048...8192, step: 1024)
                    Toggle("开机自动应用国内优化（简体中文、北京时间、消除 Wi-Fi 感叹号）", isOn: $ui.enableChinaOpt)
                }
                .formStyle(.grouped)
            }

            HStack {
                Spacer()
                Button("取消") { dismiss() }
                if let img = selectedImage {
                    Button(ui.isCreating ? "正在创建..." : "立即创建") {
                        ui.isCreating = true
                        let phone = PhoneModelPreset.all.first(where: { $0.id == ui.selectedPhoneModelId }) ?? PhoneModelPreset.all[0]
                        var cfg = VMInstanceConfig.makeDefault(
                            displayName: ui.name.trimmingCharacters(in: .whitespaces).isEmpty ? "安卓真机" : ui.name,
                            image: img,
                            preset: ui.selectedPreset,
                            phoneModel: phone,
                            cpuCores: ui.cpuCores,
                            ramMB: ui.ramMB
                        )
                        cfg.enableChinaLocalization = ui.enableChinaOpt
                        cfg.carrierPreset = ui.selectedCarrier
                        Task {
                            let ok = await store.createInstance(cfg)
                            ui.isCreating = false
                            if ok { dismiss() }
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(ui.isCreating)
                }
            }
        }
        .padding(20)
        .frame(width: 540)
        .onAppear {
            if let first = installedCatalogImages.first {
                ui.selectedImageId = first.id
            }
        }
    }
}
