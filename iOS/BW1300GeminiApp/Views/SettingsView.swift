import SwiftUI
import UIKit
import BW1300SharedCore

struct SettingsView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        SettingsContent(vm: vm, ble: vm.ble)
    }
}

private struct SettingsContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var ble: GlassesBLEManager

    @State private var geminiKeyInput = ""
    @State private var feedbackMessage = ""
    @State private var showGeminiSection = false
    @State private var showPartnerSection = false
    @State private var showGlassesSection = true
    @State private var showStyleSection = false
    @State private var showSiriSection = false

    private let presetModels = [
        "gemini-3.8-flash",
        "gemini-3.6-flash",
        "gemini-3.5-flash-lite"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    DisclosureGroup(isExpanded: $showGeminiSection) {
                    HStack {
                        Text("API Key")
                        Spacer()
                        Label(
                            vm.hasGeminiAPIKey ? "已儲存" : "未設定",
                            systemImage: vm.hasGeminiAPIKey ? "checkmark.circle.fill" : "exclamationmark.circle"
                        )
                        .foregroundStyle(vm.hasGeminiAPIKey ? .green : .orange)
                        .font(.subheadline)
                    }

                    SecureField("貼上 Gemini API Key", text: $geminiKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("儲存金鑰") {
                            do {
                                try vm.saveGeminiAPIKey(geminiKeyInput)
                                geminiKeyInput = ""
                                feedbackMessage = "已安全儲存 Gemini API Key。"
                            } catch {
                                feedbackMessage = error.localizedDescription
                            }
                        }
                        .disabled(geminiKeyInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if vm.hasGeminiAPIKey {
                            Button("清除", role: .destructive) {
                                vm.clearGeminiAPIKey()
                                feedbackMessage = "已清除 Gemini API Key。"
                            }
                        }
                    }

                    Picker("主要模型", selection: $vm.geminiModel) {
                        ForEach(presetModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                        if !presetModels.contains(vm.geminiModel) {
                            Text(vm.geminiModel).tag(vm.geminiModel)
                        }
                    }
                    Text("推薦使用 gemini-3.8-flash；同聲傳譯自動採用低延遲模型。金鑰僅保存在 iPhone 本機 Keychain。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } label: {
                        Label("Gemini AI", systemImage: "sparkles")
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showPartnerSection) {
                    HStack(spacing: 8) {
                        Text("夥伴名稱")
                        Spacer()
                        TextField("口袋夥伴", text: $vm.viveeState.editableName)
                            .multilineTextAlignment(.trailing)
                            .foregroundStyle(.primary)
                            .submitLabel(.done)
                        if !(vm.viveeState.customName ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                            Button {
                                vm.viveeState.customName = nil
                            } label: {
                                Image(systemName: "xmark.circle.fill")
                                    .foregroundStyle(.secondary)
                                    .font(.subheadline)
                            }
                            .buttonStyle(.plain)
                        }
                    }

                    Toggle("看眼前套用夥伴語氣", isOn: $vm.viveeState.usePersonaForGlassesVision)
                    Toggle("iPhone 傾斜・搖晃・撫摸體感", isOn: $vm.viveeState.isMotionInteractionEnabled)
                    Toggle("AirPods Pro 耳機陀螺儀連動", isOn: $vm.viveeState.isAirPodsMotionEnabled)
                    Text("名稱留空會恢復預設「口袋夥伴」，修改後對話與稱呼會即時生效。iPhone 傾斜與搖晃會直接帶動 3D 夥伴；若配戴 AirPods Pro 開啟耳機連動，點頭與搖頭也會同步互動（Apple 未對第三方 App 開放充電盒本身感測器）。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } label: {
                        Label("口袋夥伴", systemImage: "pawprint")
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showGlassesSection) {
                    Toggle("按眼鏡拍照鍵自動問 AI", isOn: $vm.autoAskOnGlassesButtonPhoto)
                    Toggle("回覆自動由眼鏡耳機朗讀", isOn: $vm.autoSpeakAnswers)
                    Picker("同聲傳譯耳機語速", selection: $vm.interpreterSpeechRate) {
                        ForEach(InterpreterSpeechRate.allCases) { rate in
                            Text(rate.label).tag(rate)
                        }
                    }
                    Toggle("照片自動存入 iPhone 相簿", isOn: $vm.autoSaveToPhotosLibrary)
                    Toggle("連上眼鏡 Wi-Fi 自動下載", isOn: $vm.autoDownloadOnWiFiDetected)
                    Toggle("提問時附帶本機 OCR 文字", isOn: $vm.attachOCRToGemini)
                    Toggle("Google 即時搜尋（查詢最新新聞／展覽／天氣）", isOn: $vm.enableGoogleSearch)
                    Text("按下右鏡腳拍照鍵時：連著眼鏡 Wi-Fi 會抓高清原圖；外出時免切 Wi-Fi 走藍牙直傳，鎖螢幕也能播報。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } label: {
                        Label("眼鏡與語音", systemImage: "eyeglasses")
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showStyleSection) {
                    TextEditor(text: $vm.geminiSystemPrompt)
                        .frame(minHeight: 84)
                        .font(.subheadline)

                    Button("重設為預設提示詞") {
                        vm.geminiSystemPrompt = BWGeminiConfiguration.defaultSystemInstruction
                    }
                    .font(.caption)
                    } label: {
                        Label("自訂助理風格", systemImage: "text.bubble")
                    }
                }

                Section {
                    DisclosureGroup(isExpanded: $showSiriSection) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("在「捷徑」建立 2 個純中文口令即可鎖螢幕喊 Siri：")
                            .font(.subheadline.weight(.medium))
                        Text("1. 加入「問 Gemini」→ 改名「問我的AI」")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("2. 加入「用眼鏡看眼前」→ 改名「看眼前」")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 2)
                    } label: {
                        Label("Siri 口令", systemImage: "mic")
                    }
                }

                if #available(iOS 27, *) {
                    Section {
                        NavigationLink {
                            AppleLiveTranslateView()
                        } label: {
                            Label("本機同傳（驗證）", systemImage: "captions.bubble")
                        }
                    }
                }

                Section {
                    NavigationLink {
                        DeveloperDiagnosticsView(vm: vm, ble: ble)
                    } label: {
                        Label("進階設定與連線參數", systemImage: "slider.horizontal.3")
                    }
                }

                if !feedbackMessage.isEmpty {
                    Section {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .navigationTitle("設定")
        }
    }
}

// MARK: - Dedicated Developer & Advanced Connection Subpage

private struct DeveloperDiagnosticsView: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var ble: GlassesBLEManager

    @State private var wifiPasswordInput = ""
    @State private var feedbackMessage = ""
    @State private var showBLELog = false
    @State private var showModelSection = false
    @State private var showConnectionSection = true
    @State private var showStandbySection = false

    var body: some View {
        Form {
            Section {
                DisclosureGroup(isExpanded: $showModelSection) {
                TextField("自訂模型名稱", text: $vm.geminiModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                } label: {
                    Label("自訂模型名稱", systemImage: "cpu")
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showConnectionSection) {
                Toggle("全自動 Wi-Fi 切換（需付費開發者帳號）", isOn: $vm.useHotspotAutoJoin)

                if vm.useHotspotAutoJoin {
                    HStack {
                        Text("眼鏡 Wi-Fi 密碼")
                        Spacer()
                        Label(
                            vm.hasWiFiPassword ? "已儲存" : "未設定",
                            systemImage: vm.hasWiFiPassword ? "checkmark.circle.fill" : "exclamationmark.circle"
                        )
                        .foregroundStyle(vm.hasWiFiPassword ? .green : .orange)
                        .font(.caption)
                    }

                    SecureField("輸入眼鏡 Wi-Fi 密碼", text: $wifiPasswordInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("儲存密碼") {
                            do {
                                try vm.saveWiFiPassword(wifiPasswordInput)
                                wifiPasswordInput = ""
                                feedbackMessage = "已安全儲存眼鏡 Wi-Fi 密碼。"
                            } catch {
                                feedbackMessage = error.localizedDescription
                            }
                        }
                        .disabled(wifiPasswordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)

                        Spacer()

                        if vm.hasWiFiPassword {
                            Button("清除", role: .destructive) {
                                vm.clearWiFiPassword()
                                feedbackMessage = "已清除眼鏡 Wi-Fi 密碼。"
                            }
                        }
                    }

                    Toggle("同步完自動中斷眼鏡 Wi-Fi", isOn: $vm.autoLeaveWiFiAfterSync)
                }

                TextField("BLE 裝置名稱前綴", text: $vm.bleDevicePrefix)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()

                TextField("眼鏡 Wi-Fi 名稱（SSID）", text: $vm.fallbackSSID)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Text(
                    vm.useHotspotAutoJoin
                        ? "付費開發者帳號啟用 Hotspot Configuration 後，可自動進出眼鏡 Wi-Fi。"
                        : "免費 Apple ID 請保持關閉；在 iPhone Wi-Fi 對眼鏡熱點開啟「自動加入」即可順暢同步。"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
                } label: {
                    Label("BW1300 連線參數", systemImage: "wifi")
                }
            }

            Section {
                DisclosureGroup(isExpanded: $showStandbySection) {
                Button(role: .destructive) {
                    vm.stopAllGlassesWiFi()
                    feedbackMessage = "已送出關閉眼鏡 Wi-Fi 熱點指令（BLE 0x67 00 + 0x39 00）。"
                } label: {
                    Label("關閉眼鏡 Wi-Fi 熱點（停止搜尋與降溫）", systemImage: "wifi.slash")
                }

                Button {
                    vm.disconnectGlassesCleanly()
                    feedbackMessage = "已關閉熱點並中斷藍牙控制；若要完全靜音，請長按右鏡腳電源鍵 5 秒關機。"
                } label: {
                    Label("中斷藍牙控制（準備關機或換手機）", systemImage: "bolt.horizontal.circle")
                }

                DisclosureGroup("BLE 即時封包紀錄（\(ble.eventLog.count)）", isExpanded: $showBLELog) {
                    if ble.eventLog.isEmpty {
                        Text("尚無 BLE 封包紀錄。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(ble.eventLog) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text("[\(entry.direction)] \(entry.summary)")
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(entry.timestamp, style: .time)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                Text(entry.rawHex)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(.secondary)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
                Text("BW1300 韌體在 App 藍牙控制通道被強制中斷時會進入藍燈閃爍並發出搜尋提示音。建議平時讓本 App 留在背景（勿上滑滑掉），且不要同時開啟原廠 App 避免互搶藍牙；不使用時長按眼鏡右側電源鍵 5 秒即可關機。")
                .font(.caption)
                .foregroundStyle(.secondary)
                } label: {
                    Label("眼鏡待機與除錯", systemImage: "wrench.and.screwdriver")
                }
            }

            if !feedbackMessage.isEmpty {
                Section {
                    Text(feedbackMessage)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle("進階設定")
        .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) { Color.clear.frame(height: 16) }
    }
}
