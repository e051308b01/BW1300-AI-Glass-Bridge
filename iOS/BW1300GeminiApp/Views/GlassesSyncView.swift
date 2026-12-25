import SwiftUI
import UIKit
import BW1300SharedCore

struct GlassesSyncView: View {
    @EnvironmentObject private var vm: BridgeViewModel
    @State private var showBLELog = false

    var body: some View {
        GlassesSyncContent(
            vm: vm,
            ble: vm.ble,
            wifi: vm.wifi,
            mediaStore: vm.mediaStore,
            showBLELog: $showBLELog
        )
    }
}

private struct GlassesSyncContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var ble: GlassesBLEManager
    @ObservedObject var wifi: GlassesWiFiManager
    @ObservedObject var mediaStore: LocalMediaStore
    @Binding var showBLELog: Bool

    var body: some View {
        NavigationStack {
            List {
                // Setup readiness banner
                if !vm.hasGeminiAPIKey || !vm.hasWiFiPassword {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("尚未完成初始金鑰設定", systemImage: "exclamationmark.triangle.fill")
                                .font(.headline)
                                .foregroundStyle(.orange)
                            if !vm.hasGeminiAPIKey {
                                Text("• 尚未輸入 Gemini API Key（將安全儲存於 iOS Keychain）")
                                    .font(.caption)
                            }
                            if !vm.hasWiFiPassword {
                                Text("• 尚未輸入眼鏡 Wi-Fi 密碼（自動連眼鏡 AP 需要）")
                                    .font(.caption)
                            }
                            Button("前往設定") {
                                vm.selectedTab = .settings
                            }
                            .buttonStyle(.borderedProminent)
                            .controlSize(.small)
                        }
                        .padding(.vertical, 4)
                    }
                }

                // Primary One-Tap Action
                Section("一鍵同步並呼叫 Gemini") {
                    VStack(alignment: .leading, spacing: 12) {
                        Button {
                            Task { await vm.syncLatestPhotoAndAnalyzeWithGemini() }
                        } label: {
                            HStack {
                                Spacer()
                                if vm.isPipelineBusy {
                                    ProgressView()
                                        .tint(.white)
                                } else {
                                    Image(systemName: "sparkles")
                                }
                                Text(vm.isPipelineBusy ? "同步與分析中..." : "同步最新照片並問 Gemini")
                                    .fontWeight(.semibold)
                                Spacer()
                            }
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(vm.isPipelineBusy)

                        Text(vm.pipelineStatus)
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if let err = vm.lastErrorMessage {
                            Text(err)
                                .font(.caption)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                        }
                    }
                    .padding(.vertical, 4)
                }

                // Glasses Status & Manual Controls
                Section("BW1300 狀態與手動操作") {
                    HStack {
                        Label("眼鏡電量", systemImage: batterySymbol)
                        Spacer()
                        if let reading = ble.battery {
                            Text("\(reading.percent)%")
                                .fontWeight(.semibold)
                        } else {
                            Text("未知")
                                .foregroundStyle(.secondary)
                        }
                        Button("查詢") {
                            Task { await vm.checkBattery() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(ble.isScanning)
                    }

                    HStack {
                        Label("BLE 狀態", systemImage: "dot.radiowaves.left.and.right")
                        Spacer()
                        Text(ble.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    HStack {
                        Label("Wi-Fi 狀態", systemImage: "wifi")
                        Spacer()
                        Text(wifi.statusText)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.trailing)
                    }

                    Button {
                        Task { await vm.wakeGlassesWiFiOnly() }
                    } label: {
                        Label("只透過 BLE 喚醒眼鏡 Wi-Fi（免費帳號推薦）", systemImage: "antenna.radiowaves.left.and.right")
                    }
                    .disabled(vm.isPipelineBusy)

                    Button {
                        Task { await vm.fetchGlassesMediaList() }
                    } label: {
                        Label("直接讀取眼鏡清單（192.168.1.254）", systemImage: "photo.on.rectangle.angled")
                    }
                    .disabled(vm.isPipelineBusy)

                    Button {
                        Task { await vm.leaveActiveGlassesWiFi() }
                    } label: {
                        Label("中斷眼鏡 Wi-Fi（恢復 5G / 家中網路）", systemImage: "wifi.slash")
                    }

                    if let settingsURL = URL(string: UIApplication.openSettingsURLString) {
                        Button {
                            UIApplication.shared.open(settingsURL)
                        } label: {
                            Label("開啟 iOS 設定（手動切 Wi-Fi / 權限）", systemImage: "gear")
                        }
                    }
                }

                // Glasses Media List (read-only)
                if !vm.glassesItems.isEmpty {
                    Section("眼鏡上的媒體（唯讀，不刪原檔）") {
                        ForEach(vm.glassesItems) { item in
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(item.name)
                                        .font(.subheadline.weight(.medium))
                                    Text("\(item.recordedTime) • \(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if item.kind == .photo {
                                    if let cached = mediaStore.existingRecord(matching: item) {
                                        Button("問 Gemini") {
                                            vm.activeRecordID = cached.id
                                            vm.selectedTab = .gallery
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    } else {
                                        Button("下載") {
                                            Task { await vm.downloadSingleGlassesPhoto(item) }
                                        }
                                        .buttonStyle(.bordered)
                                        .controlSize(.small)
                                        .disabled(vm.isPipelineBusy)
                                    }
                                } else {
                                    Text(item.kind.rawValue.uppercased())
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }

                // Live BLE Packet Log (great for observing unknown button events!)
                Section {
                    DisclosureGroup("BLE 即時封包紀錄（\(ble.eventLog.count)）", isExpanded: $showBLELog) {
                        if ble.eventLog.isEmpty {
                            Text("尚未收到任何 BLE 封包。連線後按下眼鏡按鍵若有通知會顯示在這裡。")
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
            }
            .navigationTitle("BW1300 Bridge")
        }
    }

    private var batterySymbol: String {
        guard let pct = ble.battery?.percent else { return "battery.0" }
        switch pct {
        case 88...: return "battery.100"
        case 63...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default: return "battery.0"
        }
    }
}
