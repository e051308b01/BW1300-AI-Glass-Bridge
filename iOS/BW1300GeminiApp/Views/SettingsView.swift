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
                } header: {
                    Text("Gemini AI")
                } footer: {
                    Text("推薦使用 gemini-3.8-flash；同聲傳譯自動採用低延遲模型。金鑰僅保存在 iPhone 本機 Keychain。")
                }

                Section {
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
                } header: {
                    Text("口袋夥伴")
                } footer: {
                    Text("名稱留空會恢復預設「口袋夥伴」，修改後對話與稱呼會即時生效。iPhone 傾斜與搖晃會直接帶動 3D 夥伴；若配戴 AirPods Pro 開啟耳機連動，點頭與搖頭也會同步互動（Apple 未對第三方 App 開放充電盒本身感測器）。")
                }

                Section {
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
                    Toggle("Google 即時搜尋（需 AI Studio 綁卡）", isOn: $vm.enableGoogleSearch)
                } header: {
                    Text("眼鏡與語音")
                } footer: {
                    Text("按下右鏡腳拍照鍵時：連著眼鏡 Wi-Fi 會抓高清原圖；外出時免切 Wi-Fi 走藍牙直傳，鎖螢幕也能播報。")
                }

                Section("自訂助理風格") {
                    TextEditor(text: $vm.geminiSystemPrompt)
                        .frame(minHeight: 84)
                        .font(.subheadline)

                    Button("重設為預設提示詞") {
                        vm.geminiSystemPrompt = BWGeminiConfiguration.defaultSystemInstruction
                    }
                    .font(.caption)
                }

                Section {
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
                } header: {
                    Text("Siri 口令")
                }

                Section {
                    NavigationLink {
                        DeveloperDiagnosticsView(vm: vm, ble: ble)
                    } label: {
                        Label("進階連線與開發者診斷", systemImage: "wrench.and.screwdriver")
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
    @State private var copiedProbeReport = false

    var body: some View {
        Form {
            Section {
                Button {
                    copiedProbeReport = false
                    Task { await vm.wakeLivePreviewWiFi0x67() }
                } label: {
                    HStack {
                        Label("步驟 1：喚醒直播 Wi-Fi（BLE 0x67）", systemImage: "dot.radiowaves.left.and.right")
                        Spacer()
                        if vm.isLiveLooking {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(vm.isLiveLooking)

                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label("開啟 iOS 設定（確認連上眼鏡 Wi-Fi）", systemImage: "wifi")
                }

                Button {
                    copiedProbeReport = false
                    Task { await vm.runFullRTSPSDPProbe() }
                } label: {
                    HStack {
                        Label("步驟 2：掃描 RTSP SDP（554 / 8554 / 2019）", systemImage: "video.badge.waveform")
                        Spacer()
                        if vm.isLiveLooking {
                            ProgressView()
                                .controlSize(.small)
                        }
                    }
                }
                .disabled(vm.isLiveLooking)

                Button(role: .destructive) {
                    vm.stopLivePreviewWiFi0x67()
                } label: {
                    Label("停止直播 Wi-Fi（BLE 0x67 00・省電降溫）", systemImage: "stop.circle")
                }

                if let report = vm.liveCameraProbeReport {
                    Button {
                        UIPasteboard.general.string = report
                        copiedProbeReport = true
                    } label: {
                        Label(
                            copiedProbeReport ? "已複製報告 ✅（可直接貼回聊天）" : "一鍵複製探測報告",
                            systemImage: copiedProbeReport ? "checkmark.circle.fill" : "doc.on.doc"
                        )
                    }
                    .foregroundStyle(copiedProbeReport ? .green : .accentColor)

                    Text(report)
                        .font(.caption2.monospaced())
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
            } header: {
                Text("RTSP 即時預覽實測（階段一）")
            } footer: {
                Text("先點步驟 1 喚醒眼鏡直播熱點 → 確認 iPhone 右上角已連上眼鏡 Wi-Fi（非 4G/5G）→ 點步驟 2 掃描各埠 SDP，完成後按「一鍵複製探測報告」即可；測完請點「停止直播 Wi-Fi」避免鏡腳發熱。")
            }

            Section("自訂模型名稱") {
                TextField("自訂模型名稱", text: $vm.geminiModel)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }

            Section {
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
            } header: {
                Text("BW1300 連線參數")
            } footer: {
                Text(
                    vm.useHotspotAutoJoin
                        ? "付費開發者帳號啟用 Hotspot Configuration 後，可自動進出眼鏡 Wi-Fi。"
                        : "免費 Apple ID 請保持關閉；在 iPhone Wi-Fi 對眼鏡熱點開啟「自動加入」即可順暢同步。"
                )
            }

            Section("協定診斷") {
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
                        Label("偵測眼鏡即時鏡頭能力", systemImage: "eye")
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
        .navigationTitle("進階與開發者診斷")
        .navigationBarTitleDisplayMode(.inline)
    }
}
