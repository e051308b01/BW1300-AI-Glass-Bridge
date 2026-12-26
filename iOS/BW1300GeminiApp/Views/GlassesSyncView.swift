import SwiftUI
import UIKit
import BW1300SharedCore

struct GlassesSyncView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        GlassesSyncDashboard(
            vm: vm,
            ble: vm.ble,
            mediaStore: vm.mediaStore
        )
    }
}

private struct GlassesSyncDashboard: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var ble: GlassesBLEManager
    @ObservedObject var mediaStore: LocalMediaStore

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    statusHeaderCard

                    if !vm.hasGeminiAPIKey {
                        geminiKeyPromptCard
                    }

                    heroSyncCard

                    voiceAssistantCard

                    if !mediaStore.records.isEmpty {
                        recentPhotosStrip
                    }

                    if vm.isOnGlassesWiFi || !vm.glassesItems.isEmpty {
                        glassesAlbumCard
                    }

                    Spacer(minLength: 96)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("BW1300")
            .refreshable {
                await vm.handleAppBecameActive()
            }
        }
    }

    // MARK: - Compact Glasses Status Header

    private var statusHeaderCard: some View {
        HStack(spacing: 12) {
            ZStack {
                Circle()
                    .fill(statusTint.opacity(0.15))
                    .frame(width: 44, height: 44)
                Image(systemName: vm.isOnGlassesWiFi ? "wifi" : "eyeglasses")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(statusTint)
            }

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusTint)
                        .frame(width: 8, height: 8)
                    Text(statusHeadline)
                        .font(.headline)
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                Text(statusSubline)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .layoutPriority(1)

            Spacer(minLength: 8)

            Button {
                Task { await vm.checkBattery() }
            } label: {
                HStack(spacing: 4) {
                    if ble.isScanning {
                        ProgressView()
                            .controlSize(.mini)
                    } else {
                        Image(systemName: batterySymbol)
                            .foregroundStyle(batteryColor)
                    }
                    if let b = ble.battery {
                        Text("\(b.percent)%")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        if b.isChargingCandidate {
                            Image(systemName: "bolt.fill")
                                .font(.caption2)
                                .foregroundStyle(.yellow)
                        }
                    } else {
                        Text("查電量")
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(ble.isScanning)
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Setup Prompt (only when Gemini API key is missing)

    private var geminiKeyPromptCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("尚未設定 Gemini API Key")
                    .font(.subheadline.weight(.semibold))
                Text("設定完成後即可分析照片與語音問答")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("去設定") {
                vm.selectedTab = .settings
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // MARK: - Hero Context-Aware Sync Card

    private var heroSyncCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            switch vm.syncStage {
            case .waitingForWiFi(let ssid):
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("眼鏡熱點「\(ssid)」已開啟")
                            .font(.headline)
                        Text("連上後回到 App 會自動下載新照片")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                Text("小技巧：在 iPhone Wi-Fi 對「\(ssid)」開啟『自動加入』，外出時眼鏡一喚醒就會自動連上，不必每次切設定。")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.accentColor.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))

                HStack(spacing: 10) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Button {
                            UIApplication.shared.open(url)
                        } label: {
                            Label("開啟 Wi-Fi 設定", systemImage: "wifi")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button("取消") {
                        vm.cancelWaitingForWiFi()
                    }
                    .buttonStyle(.bordered)
                }

            case .wakingWiFi:
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在喚醒眼鏡 Wi-Fi...")
                            .font(.headline)
                        Text("請確保眼鏡電量 > 15% 且未插充電線")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)

            case .syncing(let detail):
                HStack(spacing: 12) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("正在自動同步照片")
                            .font(.headline)
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 8)

            case .completed(let count, let latestID):
                HStack(spacing: 10) {
                    Image(systemName: "checkmark.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.green)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(count > 0 ? "已同步 \(count) 張新照片" : "眼鏡照片皆已同步")
                            .font(.headline)
                        Text(vm.isOnGlassesWiFi ? "若無 4G/5G 網路，請先切回原本 Wi-Fi 再問 Gemini" : "已就緒，可直接提問或語音播報")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                HStack(spacing: 10) {
                    if let id = latestID {
                        Button {
                            vm.openRecordInGemini(id)
                        } label: {
                            Label("用 Gemini 看最新照片", systemImage: "sparkles")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                    }

                    Button("再同步") {
                        Task { await vm.startSmartSync() }
                    }
                    .buttonStyle(.bordered)
                }

            case .idle:
                Button {
                    Task { await vm.startSmartSync() }
                } label: {
                    HStack(spacing: 10) {
                        Image(systemName: vm.isOnGlassesWiFi ? "arrow.down.circle.fill" : "sparkles")
                            .font(.title3)
                        Text(idlePrimaryButtonTitle)
                            .font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }
                .buttonStyle(.borderedProminent)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                .disabled(vm.isPipelineBusy)

                Text(vm.pipelineStatus)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let err = vm.lastErrorMessage {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
                .padding(10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }
        }
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Permanent Pure-Voice & Quick Camera Gemini Card (Always Visible!)

    private var voiceAssistantCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                vm.openVoiceAssistant(startFresh: false)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("語音隨時問 Gemini")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text("免拍照・直接用眼鏡麥克風與耳機對話")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        colors: [Color.indigo, Color.blue],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            Button {
                Task { await vm.captureThroughGlassesBLEAndAskGemini() }
            } label: {
                HStack(spacing: 10) {
                    if vm.isCapturingBLEPhoto {
                        ProgressView()
                            .tint(.white)
                    } else {
                        Image(systemName: "eye.circle.fill")
                            .font(.title2)
                            .foregroundStyle(.white)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(vm.isCapturingBLEPhoto ? "眼鏡正在藍牙直傳眼前畫面..." : "眼鏡秒拍眼前問 Gemini")
                            .font(.headline)
                            .foregroundStyle(.white)
                        Text(
                            ble.photoTransferProgress
                                ?? (ble.isConnected && ble.hasPhotoChannel
                                    ? "藍牙待命中・按此鈕或眼鏡實體鍵皆可直傳問 Gemini"
                                    : "免切 Wi-Fi・藍牙直傳眼鏡照片並耳機播報")
                        )
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.88))
                        .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        colors: [Color.teal, Color.green],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isCapturingBLEPhoto)

            Button {
                vm.openInterpreter()
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: "captions.bubble.fill")
                        .font(.title2)
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("同聲傳譯（英／韓／日 ⇄ 繁中）")
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text("即時雙語字幕・手機收音＋眼鏡耳機聽翻譯")
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.88))
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption.bold())
                        .foregroundStyle(.white.opacity(0.8))
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .background(
                    LinearGradient(
                        colors: [Color(red: 0.88, green: 0.56, blue: 0.12), Color(red: 0.72, green: 0.44, blue: 0.08)],
                        startPoint: .leading,
                        endPoint: .trailing
                    ),
                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                )
            }
            .buttonStyle(.plain)

            Button {
                vm.showQuickCamera = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "iphone.rear.camera")
                        .font(.caption.weight(.semibold))
                    Text("改用手機相機拍眼前問 Gemini")
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Spacer()
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 10))
            }
            .buttonStyle(.plain)

            if let latestSession = mediaStore.voiceSessions.first {
                Button {
                    vm.openVoiceSession(latestSession.id)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "clock.arrow.circlepath")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("上次對話：\(latestSession.title)")
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let lastReply = latestSession.turns.last?.text {
                                Text(lastReply)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                        Text("共 \(mediaStore.voiceSessions.count) 筆")
                            .font(.caption2)
                            .foregroundStyle(.tint)
                    }
                    .padding(10)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(14)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Recent Synced Photos Horizontal Strip

    private var recentPhotosStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近照片")
                    .font(.headline)
                Spacer()
                Button("查看全部") {
                    vm.selectedTab = .gallery
                }
                .font(.caption.weight(.medium))
            }

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(mediaStore.records.prefix(8)) { rec in
                        Button {
                            vm.openRecordInGemini(rec.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 6) {
                                ZStack(alignment: .topTrailing) {
                                    thumbnail(for: rec)
                                        .frame(width: 112, height: 112)
                                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))

                                    if rec.analysis != nil {
                                        Image(systemName: "sparkles")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white)
                                            .padding(5)
                                            .background(.blue, in: Circle())
                                            .padding(6)
                                    }
                                }
                                Text(shortDate(rec.recordedTime))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                            .frame(width: 112)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Glasses Album Card (only when connected / loaded)

    private var glassesAlbumCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("眼鏡相簿（唯讀）")
                        .font(.headline)
                    Text("共 \(vm.glassesItems.count) 個檔案，未下載 \(vm.uncachedGlassesPhotos.count) 張照片")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                if !vm.uncachedGlassesPhotos.isEmpty {
                    Button("全部下載") {
                        Task { await vm.downloadAllNewPhotos() }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .disabled(vm.isPipelineBusy)
                } else {
                    Button {
                        Task { await vm.fetchGlassesMediaList() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .disabled(vm.isPipelineBusy)
                }
            }

            Divider()

            ForEach(vm.glassesItems.prefix(15)) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.kind == .photo ? "photo" : "video")
                        .foregroundStyle(item.kind == .photo ? Color.accentColor : Color.secondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.name)
                            .font(.subheadline.weight(.medium))
                        Text("\(shortDate(item.recordedTime)) • \(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if item.kind == .photo {
                        if let cached = mediaStore.existingRecord(matching: item) {
                            Button("問 Gemini") {
                                vm.openRecordInGemini(cached.id)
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
                        Text("影片")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Helpers

    private var idlePrimaryButtonTitle: String {
        if vm.isOnGlassesWiFi {
            let n = vm.uncachedGlassesPhotos.count
            return n > 0 ? "一鍵下載 \(n) 張新照片" : "重新整理眼鏡照片"
        }
        return "同步眼鏡新照片"
    }

    private var statusTint: Color {
        if vm.isOnGlassesWiFi || ble.isConnected { return .green }
        return .secondary
    }

    private var statusHeadline: String {
        if vm.isOnGlassesWiFi { return "眼鏡 Wi-Fi 已連線" }
        if ble.isConnected { return "眼鏡藍牙已連線" }
        return "正在尋找眼鏡..."
    }

    private var statusSubline: String {
        if vm.isOnGlassesWiFi { return "可立即下載照片至手機" }
        return ble.statusText
    }

    private var batterySymbol: String {
        guard let pct = ble.battery?.percent else { return "battery.50" }
        switch pct {
        case 88...: return "battery.100"
        case 63...: return "battery.75"
        case 38...: return "battery.50"
        case 13...: return "battery.25"
        default: return "battery.0"
        }
    }

    private var batteryColor: Color {
        guard let pct = ble.battery?.percent else { return .secondary }
        if pct <= 15 { return .red }
        if pct <= 30 { return .orange }
        return .green
    }

    @ViewBuilder
    private func thumbnail(for record: StoredMediaRecord) -> some View {
        if let data = mediaStore.imageData(for: record),
           let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            Color(.secondarySystemGroupedBackground)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func shortDate(_ raw: String) -> String {
        // Converts "2026/11/01 18:23:52" -> "11/01 18:23"
        let parts = raw.split(separator: " ")
        guard parts.count == 2 else { return raw }
        let datePart = parts[0].split(separator: "/")
        let timePart = parts[1].split(separator: ":")
        if datePart.count == 3, timePart.count >= 2 {
            return "\(datePart[1])/\(datePart[2]) \(timePart[0]):\(timePart[1])"
        }
        return raw
    }
}
