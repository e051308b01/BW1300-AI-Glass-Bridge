import SwiftUI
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
    @State private var wifiPasswordInput = ""
    @State private var feedbackMessage = ""
    @State private var showBLELog = false

    private let presetModels = [
        "gemini-3.5-flash-lite",
        "gemini-3.6-flash",
        "gemini-3.8-flash"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Text("API Key")
                        Spacer()
                        Label(
                            vm.hasGeminiAPIKey ? "已儲存" : "未設定",
                            systemImage: vm.hasGeminiAPIKey ? "checkmark.seal.fill" : "exclamationmark.circle"
                        )
                        .foregroundStyle(vm.hasGeminiAPIKey ? .green : .orange)
                        .font(.caption)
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

                    Picker("Gemini 模型", selection: $vm.geminiModel) {
                        ForEach(presetModels, id: \.self) { m in
                            Text(m).tag(m)
                        }
                        if !presetModels.contains(vm.geminiModel) {
                            Text(vm.geminiModel).tag(vm.geminiModel)
                        }
                    }

                    TextField("自訂模型名稱", text: $vm.geminiModel)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                } header: {
                    Text("Gemini AI")
                } footer: {
                    Text("金鑰僅儲存在 iPhone 本機 Keychain，透過 HTTP Header 傳送。")
                }

                Section("自訂助理風格（System Prompt）") {
                    TextEditor(text: $vm.geminiSystemPrompt)
                        .frame(minHeight: 90)
                        .font(.subheadline)

                    Button("重設為預設提示詞") {
                        vm.geminiSystemPrompt = BWGeminiConfiguration.defaultSystemInstruction
                    }
                    .font(.caption)
                }

                Section {
                    Toggle("按眼鏡按鈕拍照時自動問 Gemini 並播報", isOn: $vm.autoAskOnGlassesButtonPhoto)
                    Toggle("啟用 Google 即時搜尋（需 AI Studio 綁卡）", isOn: $vm.enableGoogleSearch)
                    Toggle("回到 App 自動下載眼鏡新照片", isOn: $vm.autoDownloadOnWiFiDetected)
                    Toggle("下載照片自動存入 iPhone 相簿", isOn: $vm.autoSaveToPhotosLibrary)
                    Toggle("Gemini 回覆自動從眼鏡朗讀", isOn: $vm.autoSpeakAnswers)
                    Toggle("提問時附帶本機 OCR 文字", isOn: $vm.attachOCRToGemini)
                } header: {
                    Text("體驗與語音")
                } footer: {
                    Text("Google 即時搜尋在免費版 API Key 上額度為 0（若開啟遇到 429，App 會自動改用一般模式回答）。若在 Google AI Studio 綁定付款方式，每月送 5,000 次免費搜尋即可即時查展覽、新聞與天氣。")
                }

                Section {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("推薦設定純中文 Siri 口令（10 秒完成，避免 Siri 誤搜網路）：")
                            .font(.subheadline.weight(.semibold))
                        Text("1. 打開 iPhone「捷徑」App → 右上角「＋」")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("2. 搜尋並加入「BW1300 Gemini」的「問 Gemini」動作")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("3. 點上方標題改成純中文「問我的AI」→ 完成！")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("之後手機鎖螢幕也能直接戴眼鏡喊：「嘿 Siri，問我的AI」")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.tint)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Siri 免開畫面語音（鎖螢幕可用）")
                }

                Section {
                    Toggle("啟用全自動 Wi-Fi 切換（需付費開發者帳號）", isOn: $vm.useHotspotAutoJoin)

                    if vm.useHotspotAutoJoin {
                        HStack {
                            Text("眼鏡 Wi-Fi 密碼")
                            Spacer()
                            Label(
                                vm.hasWiFiPassword ? "已儲存" : "未設定",
                                systemImage: vm.hasWiFiPassword ? "checkmark.seal.fill" : "exclamationmark.circle"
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
                } header: {
                    Text("BW1300 連線設定")
                } footer: {
                    Text(
                        vm.useHotspotAutoJoin
                            ? "付費開發者帳號啟用 Hotspot Configuration 後，可免進系統設定自動進出眼鏡 Wi-Fi。"
                            : "免費 Apple ID 請保持關閉；在 iPhone Wi-Fi 對眼鏡熱點開啟「自動加入」，外出時喚醒眼鏡即會自動連上並下載照片。"
                    )
                }

                Section("開發者診斷") {
                    Button {
                        Task { await vm.testLiveViewSnapshotAndRTSP() }
                    } label: {
                        HStack {
                            Label("⚡ 測試眼鏡即時截圖（2015+2017/2018 + RTSP）", systemImage: "bolt.circle.fill")
                            Spacer()
                            if vm.isLiveLooking {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(vm.isLiveLooking)

                    Button {
                        Task { await vm.runLiveCameraProbe() }
                    } label: {
                        HStack {
                            Label("偵測眼鏡即時鏡頭能力（Live View）", systemImage: "eye")
                            Spacer()
                            if vm.isLiveLooking {
                                ProgressView()
                                    .controlSize(.small)
                            }
                        }
                    }
                    .disabled(vm.isLiveLooking)

                    if let report = vm.liveCameraProbeReport {
                        Text(report)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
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
