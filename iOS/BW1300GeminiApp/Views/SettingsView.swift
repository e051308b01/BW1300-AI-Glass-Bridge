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
    @State private var feedbackMessage = ""

    private let presetModels = [
        "gemini-3.8-flash",
        "gemini-3.6-flash",
        "gemini-3.5-flash-lite"
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        Label("API Key", systemImage: "key.fill")
                            .foregroundStyle(BWTheme.textPrimary)
                        Spacer()
                        Label(
                            vm.hasGeminiAPIKey ? "已安全儲存" : "未設定",
                            systemImage: vm.hasGeminiAPIKey ? "checkmark.seal.fill" : "exclamationmark.circle"
                        )
                        .foregroundStyle(vm.hasGeminiAPIKey ? BWTheme.emerald : BWTheme.gold)
                        .font(.caption.weight(.semibold))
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
                } header: {
                    Text("Gemini AI")
                } footer: {
                    Text("推薦使用 gemini-3.8-flash（視覺辨識最強，遇尖峰壅塞會自動備援）；同聲傳譯自動採用低延遲模型。金鑰僅存於本機 Keychain。")
                }
                .listRowBackground(BWTheme.surface)

                Section {
                    Toggle("按眼鏡拍照鍵自動問 Gemini", isOn: $vm.autoAskOnGlassesButtonPhoto)
                    Toggle("眼鏡看眼前套用 VIVEE 夥伴人格與音調", isOn: $vm.viveeState.usePersonaForGlassesVision)
                    Toggle("回覆自動透過眼鏡耳機朗讀", isOn: $vm.autoSpeakAnswers)
                    Picker("同聲傳譯耳機語速", selection: $vm.interpreterSpeechRate) {
                        ForEach(InterpreterSpeechRate.allCases) { rate in
                            Text(rate.label).tag(rate)
                        }
                    }
                    Toggle("照片自動存入 iPhone 相簿", isOn: $vm.autoSaveToPhotosLibrary)
                    Toggle("連上眼鏡 Wi-Fi 自動下載新照", isOn: $vm.autoDownloadOnWiFiDetected)
                    Toggle("提問時附帶本機 OCR 文字", isOn: $vm.attachOCRToGemini)
                    Toggle("啟用 Google 即時搜尋（需 AI Studio 綁卡）", isOn: $vm.enableGoogleSearch)
                } header: {
                    Text("眼鏡與語音體驗")
                } footer: {
                    Text("按下右鏡腳拍照鍵時：連著眼鏡 Wi-Fi 會直接抓 1300 萬高清原圖；平常外出則免切 Wi-Fi 走藍牙直傳，鎖螢幕也能播報。")
                }
                .listRowBackground(BWTheme.surface)

                Section("自訂助理個性（System Prompt）") {
                    TextEditor(text: $vm.geminiSystemPrompt)
                        .frame(minHeight: 86)
                        .font(.subheadline)
                        .scrollContentBackground(.hidden)

                    Button("重設為預設提示詞") {
                        vm.geminiSystemPrompt = BWGeminiConfiguration.defaultSystemInstruction
                    }
                    .font(.caption)
                }
                .listRowBackground(BWTheme.surface)

                Section {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("鎖螢幕免開 App・在「捷徑」建立 2 個純中文口令：")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BWTheme.textPrimary)
                        Label("純語音：加入「問 Gemini」→ 改名「問我的AI」", systemImage: "1.circle.fill")
                            .font(.caption)
                            .foregroundStyle(BWTheme.textSecondary)
                        Label("看眼前：加入「用眼鏡看眼前」→ 改名「看眼前」", systemImage: "2.circle.fill")
                            .font(.caption)
                            .foregroundStyle(BWTheme.textSecondary)
                        Text("完成後戴眼鏡喊「嘿 Siri，問我的AI」或「嘿 Siri，看眼前」，手機放口袋也能直接運作。")
                            .font(.caption)
                            .foregroundStyle(BWTheme.goldSoft)
                    }
                    .padding(.vertical, 4)
                } header: {
                    Text("Siri 免開畫面口令")
                }
                .listRowBackground(BWTheme.surface)

                Section {
                    NavigationLink {
                        DeveloperDiagnosticsView(vm: vm, ble: ble)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "wrench.and.screwdriver.fill")
                                .foregroundStyle(BWTheme.textSecondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("進階連線與開發者診斷")
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(BWTheme.textPrimary)
                                Text("裝置前綴、Wi-Fi 熱點設定、自訂模型與 BLE 封包紀錄")
                                    .font(.caption2)
                                    .foregroundStyle(BWTheme.textSecondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
                .listRowBackground(BWTheme.surface)

                if !feedbackMessage.isEmpty {
                    Section {
                        Text(feedbackMessage)
                            .font(.caption)
                            .foregroundStyle(BWTheme.emerald)
                    }
                    .listRowBackground(BWTheme.surface)
                }
            }
            .scrollContentBackground(.hidden)
            .background(BWTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("設定")
            .navigationBarTitleDisplayMode(.inline)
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

    var body: some View {
        Form {
            Section("自訂模型名稱") {
                TextField("自訂模型名稱", text: $vm.geminiModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            .listRowBackground(BWTheme.surface)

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
                        .foregroundStyle(vm.hasWiFiPassword ? BWTheme.emerald : BWTheme.gold)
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
                Text("BW1300 連線參數")
            } footer: {
                Text(
                    vm.useHotspotAutoJoin
                        ? "付費開發者帳號啟用 Hotspot Configuration 後，可自動進出眼鏡 Wi-Fi。"
                        : "免費 Apple ID 請保持關閉；在 iPhone Wi-Fi 對眼鏡熱點開啟「自動加入」即可順暢同步。"
                )
            }
            .listRowBackground(BWTheme.surface)

            Section("實驗性協定診斷") {
                Button {
                    Task { await vm.testLiveViewSnapshotAndRTSP() }
                } label: {
                    HStack {
                        Label("測試眼鏡即時截圖（2015+2017/2018 + RTSP）", systemImage: "bolt.circle")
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
                        .foregroundStyle(BWTheme.textSecondary)
                        .textSelection(.enabled)
                }

                DisclosureGroup("BLE 即時封包紀錄（\(ble.eventLog.count)）", isExpanded: $showBLELog) {
                    if ble.eventLog.isEmpty {
                        Text("尚無 BLE 封包紀錄。")
                            .font(.caption)
                            .foregroundStyle(BWTheme.textSecondary)
                    } else {
                        ForEach(ble.eventLog) { entry in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text("[\(entry.direction)] \(entry.summary)")
                                        .font(.caption.weight(.semibold))
                                    Spacer()
                                    Text(entry.timestamp, style: .time)
                                        .font(.caption2)
                                        .foregroundStyle(BWTheme.textMuted)
                                }
                                Text(entry.rawHex)
                                    .font(.caption2.monospaced())
                                    .foregroundStyle(BWTheme.textSecondary)
                                    .textSelection(.enabled)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            .listRowBackground(BWTheme.surface)

            if !feedbackMessage.isEmpty {
                Section {
                    Text(feedbackMessage)
                        .font(.caption)
                        .foregroundStyle(BWTheme.emerald)
                }
                .listRowBackground(BWTheme.surface)
            }
        }
        .scrollContentBackground(.hidden)
        .background(BWTheme.bgPrimary.ignoresSafeArea())
        .navigationTitle("進階與開發者診斷")
        .navigationBarTitleDisplayMode(.inline)
    }
}
