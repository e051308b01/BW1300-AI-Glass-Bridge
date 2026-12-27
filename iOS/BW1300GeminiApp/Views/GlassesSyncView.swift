import SwiftUI
import UIKit
import BW1300SharedCore

struct GlassesSyncView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        GlassesSyncDashboard(
            vm: vm,
            ble: vm.ble,
            mediaStore: vm.mediaStore,
            explorer: vm.explorer
        )
    }
}

private struct GlassesSyncDashboard: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var ble: GlassesBLEManager
    @ObservedObject var mediaStore: LocalMediaStore
    @ObservedObject var explorer: ExplorerLocationManager

    var body: some View {
        NavigationStack {
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    deviceStatusCard

                    if !vm.hasGeminiAPIKey {
                        geminiKeyPromptCard
                    }

                    if let err = vm.lastErrorMessage ?? vm.photoExportWarning ?? mediaStore.loadError {
                        errorBanner(err)
                    }

                    primaryActionsGrid

                    quickUtilityList

                    if !mediaStore.records.isEmpty {
                        recentCapturesSection
                    }

                    if vm.isOnGlassesWiFi || !vm.glassesItems.isEmpty {
                        glassesAlbumCard
                    }

                    Spacer(minLength: 92)
                }
                .padding(.horizontal, 16)
                .padding(.top, 6)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("視界 AI")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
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
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                                if b.isChargingCandidate {
                                    Image(systemName: "bolt.fill")
                                        .font(.caption2)
                                        .foregroundStyle(.orange)
                                }
                            }
                        }
                    }
                    .disabled(ble.isScanning)
                }
            }
            .refreshable {
                await vm.handleAppBecameActive()
            }
        }
    }

    // MARK: - 1. Clean Apple Device Card (AirPods / Find My style)

    private var deviceStatusCard: some View {
        VStack(spacing: 12) {
            HStack(spacing: 12) {
                ZStack {
                    Circle()
                        .fill(statusTint.opacity(0.12))
                        .frame(width: 44, height: 44)
                    Image(systemName: vm.isOnGlassesWiFi ? "wifi" : "sunglasses.fill")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(statusTint)
                }

                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusTint)
                            .frame(width: 7, height: 7)
                        Text(statusHeadline)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }
                    Text(statusShortSubline)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                }

                Spacer(minLength: 6)

                if case .idle = vm.syncStage {
                    Button {
                        Task { await vm.startSmartSync() }
                    } label: {
                        Label(vm.isOnGlassesWiFi ? "抓原圖" : "同步", systemImage: "arrow.down.circle")
                            .font(.footnote.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .tint(vm.isOnGlassesWiFi ? .green : .accentColor)
                    .disabled(vm.isPipelineBusy)
                }
            }

            if vm.syncStage != .idle {
                Divider()
                syncProgressBody
            }
        }
        .padding(16)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var syncProgressBody: some View {
        switch vm.syncStage {
        case .waitingForWiFi(let ssid):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("眼鏡熱點「\(ssid)」已開啟")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                }
                HStack(spacing: 10) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Button {
                            UIApplication.shared.open(url)
                        } label: {
                            Label("開啟 Wi-Fi 設定", systemImage: "wifi")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.regular)
                    }
                    Button("取消") {
                        vm.cancelWaitingForWiFi()
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.regular)
                }
            }

        case .wakingWiFi:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text("正在喚醒眼鏡 Wi-Fi...")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Spacer()
            }

        case .syncing(let detail):
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(detail)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }

        case .partial(let count, let total, let latestID):
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
                Text("已儲存 \(count)/\(total) 張，尚未全部完成")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let id = latestID {
                    Button("查看") { vm.openRecordInGemini(id) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                }
            }

        case .completed(let count, let latestID):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(count > 0 ? "已下載 \(count) 張原圖" : "照片皆已同步")
                    .font(.subheadline.weight(.medium))
                Spacer()
                if let id = latestID {
                    Button("查看") {
                        vm.openRecordInGemini(id)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                }
            }

        case .idle:
            EmptyView()
        }
    }

    // MARK: - 2. Hero Live Viewfinder + Clean 2x2 Large Feature Tiles

    private var primaryActionsGrid: some View {
        VStack(spacing: 12) {
            // Top Hero Card: Dual-Camera Live Preview (Smart Glasses + iPhone Camera)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .fill(Color.red.opacity(0.14))
                            .frame(width: 48, height: 48)
                        Image(systemName: "video.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.red)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("即時預覽")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(vm.selectedVisionMode.shortTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.red)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.red.opacity(0.12), in: Capsule())
                        }
                        Text("雙鏡頭即時畫面・5 大 AI 模式")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                    }

                    Spacer(minLength: 0)
                }

                HStack(spacing: 8) {
                    Button {
                        vm.openLivePreview(usePhoneCamera: false)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: "sunglasses.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(height: 22)
                            Text("眼鏡")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68)
                        .background(Color.red, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        vm.openLivePreview(usePhoneCamera: true)
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: "iphone")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(height: 22)
                            Text("手機")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68)
                        .background(Color.blue, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)

                    Button {
                        vm.showQuickCamera = true
                    } label: {
                        VStack(spacing: 5) {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 18, weight: .semibold))
                                .frame(height: 22)
                            Text("快拍")
                                .font(.subheadline.weight(.bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        .foregroundStyle(.primary)
                        .frame(maxWidth: .infinity, minHeight: 68, maxHeight: 68)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(16)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))

            // Row 1: BLE Look Through Glasses + Pure Voice Chat
            HStack(spacing: 12) {
                Button {
                    Task { await vm.captureThroughGlassesBLEAndAskGemini() }
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Color.blue.opacity(0.13))
                                .frame(width: 48, height: 48)
                            if vm.isCapturingBLEPhoto {
                                ProgressView()
                                    .tint(.blue)
                            } else {
                                Image(systemName: "eye.fill")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(vm.isCapturingBLEPhoto ? "讀取眼前..." : "眼鏡看眼前")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                            Text(ble.photoTransferProgress ?? "藍牙快拍")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 124, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.isCapturingBLEPhoto)

                Button {
                    vm.openVoiceAssistant(startFresh: false)
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        ZStack {
                            Circle()
                                .fill(Color.indigo.opacity(0.13))
                                .frame(width: 48, height: 48)
                            Image(systemName: "waveform")
                                .font(.title3.weight(.semibold))
                                .foregroundStyle(.indigo)
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("語音聊")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                            Text("Live 即時通話")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 124, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // Row 2: Simultaneous Interpretation + Pocket Companion
            HStack(spacing: 12) {
                Button {
                    vm.openInterpreter()
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            ZStack {
                                Circle()
                                    .fill(Color.orange.opacity(0.14))
                                    .frame(width: 48, height: 48)
                                Image(systemName: "captions.bubble.fill")
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.orange)
                            }
                            Spacer(minLength: 4)
                            Text(
                                vm.interpreterEngineMode == .geminiLiveTranslate
                                    ? "多語→\(vm.interpreterTarget.shortName)"
                                    : "\(vm.interpreterSource.shortName)→\(vm.interpreterTarget.shortName)"
                            )
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.orange)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.orange.opacity(0.12), in: Capsule())
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text("同聲傳譯")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                            Text("即時字幕播報")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 124, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    vm.selectedTab = .pet
                } label: {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            ZStack {
                                Circle()
                                    .fill(Color.purple.opacity(0.13))
                                    .frame(width: 48, height: 48)
                                Image(systemName: vm.viveeState.persona.badgeIcon)
                                    .font(.title3.weight(.semibold))
                                    .foregroundStyle(.purple)
                            }
                            Spacer(minLength: 4)
                            Text("Lv.\(vm.viveeState.level)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.purple)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.purple.opacity(0.12), in: Capsule())
                        }

                        VStack(alignment: .leading, spacing: 3) {
                            Text(vm.viveeState.displayName)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                            Text("\(vm.viveeState.persona.name) · 陪聊")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.82)
                        }
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, minHeight: 124, alignment: .leading)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                }
                .buttonStyle(.plain)
            }

            // Full-width Card: R9 MapKit Explorer (Footprint, Routes, Photo Pins & Local AI Missions)
            Button {
                vm.openExplorerMap()
            } label: {
                HStack(spacing: 12) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .fill(Color.teal.opacity(0.14))
                            .frame(width: 46, height: 46)
                        Image(systemName: "map.fill")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.teal)
                    }

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("探索地圖")
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text(explorer.trackingState == .recording ? "紀錄中" : explorer.explorerRankTitle)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(explorer.trackingState == .recording ? .white : .teal)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(
                                    explorer.trackingState == .recording ? Color.teal : Color.teal.opacity(0.13),
                                    in: Capsule()
                                )
                        }
                        Text(
                            explorer.totalExploredCells > 0
                                ? "與\(vm.viveeState.displayName)解鎖 \(explorer.totalExploredCells) 格 · \(String(format: "%.2f", explorer.combinedDistanceKm)) km"
                                : "帶\(vm.viveeState.displayName)一起探索解鎖區域"
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(16)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 3. Resume Latest Voice Session (Only shown when available)

    @ViewBuilder
    private var quickUtilityList: some View {
        if let latestSession = mediaStore.voiceSessions.first {
            Button {
                vm.openVoiceSession(latestSession.id)
            } label: {
                HStack(spacing: 12) {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.indigo)
                        .frame(width: 30)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("繼續上次對話")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(latestSession.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                    }
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 14)
                .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            }
            .buttonStyle(.plain)
        }
    }

    // MARK: - 4. Apple Photos-Style Recent Captures Strip

    private var recentCapturesSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("最近")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.primary)
                Spacer()
                Button("顯示全部") {
                    vm.selectedTab = .gallery
                }
                .font(.subheadline)
            }
            .padding(.horizontal, 4)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(mediaStore.records.prefix(8)) { rec in
                        Button {
                            vm.openRecordInGemini(rec.id)
                        } label: {
                            VStack(alignment: .leading, spacing: 0) {
                                thumbnail(for: rec)
                                    .frame(width: 146, height: 118)
                                    .clipped()

                                VStack(alignment: .leading, spacing: 3) {
                                    Text(rec.displayTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text("\(rec.sourceBadge.label) · \(rec.shortTimeDisplay)")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .padding(10)
                            }
                            .frame(width: 146)
                            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - 5. Missing API Key & Error Banners

    private var geminiKeyPromptCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.title3)
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("尚未設定 Gemini 金鑰")
                    .font(.subheadline.weight(.semibold))
                Text("設定後即可啟用所有 AI 功能")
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
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.circle.fill")
                .foregroundStyle(.red)
                .font(.subheadline)
            Text(err)
                .font(.caption)
                .foregroundStyle(.primary)
            Spacer(minLength: 4)
            Button {
                if vm.lastErrorMessage != nil {
                    vm.lastErrorMessage = nil
                } else {
                    vm.photoExportWarning = nil
                }
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.bold())
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    // MARK: - 6. Glasses Wi-Fi Album Card (only when connected to glasses AP)

    private var glassesAlbumCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("眼鏡本機相簿")
                        .font(.headline)
                    Text("共 \(vm.glassesItems.count) 檔 · 未下載 \(vm.uncachedGlassesPhotos.count) 張")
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

            ForEach(vm.glassesItems.prefix(12)) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.kind == .photo ? "photo" : "video")
                        .foregroundStyle(item.kind == .photo ? Color.accentColor : Color.secondary)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(shortDate(item.recordedTime))
                            .font(.subheadline.weight(.medium))
                        Text(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }

                    Spacer()

                    if item.kind == .photo {
                        if let cached = mediaStore.existingRecord(matching: item) {
                            Button("查看") {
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
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    // MARK: - Helpers

    private var statusTint: Color {
        if vm.isOnGlassesWiFi || ble.isConnected { return .green }
        return .secondary
    }

    private var statusHeadline: String {
        if vm.isOnGlassesWiFi { return "Wi-Fi 已連線" }
        if ble.isConnected { return "藍牙已連線" }
        return "尋找眼鏡中"
    }

    private var statusShortSubline: String {
        if vm.isOnGlassesWiFi { return "可抓高清原圖" }
        if ble.isConnected { return "實體鍵已就緒" }
        return "戴上眼鏡自動連線"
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
            Color(.tertiarySystemGroupedBackground)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
        }
    }

    private func shortDate(_ raw: String) -> String {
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
