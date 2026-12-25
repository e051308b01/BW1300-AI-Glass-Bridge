import SwiftUI
import BW1300SharedCore

struct SettingsView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    @State private var geminiKeyInput = ""
    @State private var wifiPasswordInput = ""
    @State private var feedbackMessage = ""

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
                        Text("API Key 狀態")
                        Spacer()
                        Label(
                            vm.hasGeminiAPIKey ? "已存於 Keychain" : "未設定",
                            systemImage: vm.hasGeminiAPIKey ? "checkmark.seal.fill" : "exclamationmark.circle"
                        )
                        .foregroundStyle(vm.hasGeminiAPIKey ? .green : .orange)
                        .font(.caption)
                    }

                    SecureField("貼上新的 Gemini API Key", text: $geminiKeyInput)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Button("儲存至 Keychain") {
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

                    Picker("常用模型", selection: $vm.geminiModel) {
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
                    Text("Gemini AI 設定")
                } footer: {
                    Text("金鑰僅儲存在 iPhone 本機 Keychain，透過 HTTP Header 傳送，絕不寫入日誌或程式碼。")
                }

                Section("自訂 Gemini 系統提示詞（System Prompt）") {
                    TextEditor(text: $vm.geminiSystemPrompt)
                        .frame(minHeight: 100)
                        .font(.subheadline)

                    Button("重設為預設提示詞") {
                        vm.geminiSystemPrompt = BWGeminiConfiguration.defaultSystemInstruction
                    }
                    .font(.caption)
                }

                Section {
                    TextField("BLE 裝置名稱前綴", text: $vm.bleDevicePrefix)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    TextField("備用眼鏡 Wi-Fi SSID", text: $vm.fallbackSSID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()

                    HStack {
                        Text("眼鏡 Wi-Fi 密碼")
                        Spacer()
                        Label(
                            vm.hasWiFiPassword ? "已存於 Keychain" : "未設定",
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
                } header: {
                    Text("BW1300 眼鏡連線設定")
                }

                Section("自動化與語音偏好") {
                    Toggle("同步完照片自動中斷眼鏡 Wi-Fi", isOn: $vm.autoLeaveWiFiAfterSync)
                    Toggle("Gemini 回覆自動透過藍牙朗讀", isOn: $vm.autoSpeakAnswers)
                    Toggle("提問時附帶本機 Vision OCR 文字", isOn: $vm.attachOCRToGemini)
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
