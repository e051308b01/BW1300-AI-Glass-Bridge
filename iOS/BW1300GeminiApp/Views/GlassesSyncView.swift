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
            ScrollView(showsIndicators: false) {
                VStack(spacing: 16) {
                    deviceHeroCard

                    if !vm.hasGeminiAPIKey {
                        geminiKeyPromptCard
                    }

                    if let err = vm.lastErrorMessage {
                        errorBanner(err)
                    }

                    bentoActionGrid

                    if !mediaStore.records.isEmpty {
                        recentCapturesSection
                    }

                    if vm.isOnGlassesWiFi || !vm.glassesItems.isEmpty {
                        glassesAlbumCard
                    }

                    Spacer(minLength: 92)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }
            .background(BWTheme.bgPrimary.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text("BW1300")
                            .font(.headline.weight(.bold))
                            .tracking(0.8)
                            .foregroundStyle(BWTheme.textPrimary)
                        Text("AI")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(BWTheme.gold, in: Capsule())
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        Task { await vm.handleAppBecameActive() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BWTheme.textSecondary)
                    }
                }
            }
            .refreshable {
                await vm.handleAppBecameActive()
            }
        }
    }

    // MARK: - 1. Flagship BW1300 Device Hero Card

    private var deviceHeroCard: some View {
        VStack(spacing: 14) {
            HStack(spacing: 14) {
                ZStack {
                    Circle()
                        .fill(statusTint.opacity(0.16))
                        .frame(width: 58, height: 58)
                    Circle()
                        .stroke(statusTint.opacity(0.38), lineWidth: 1.2)
                        .frame(width: 58, height: 58)
                    Image(systemName: vm.isOnGlassesWiFi ? "wifi" : "eyeglasses")
                        .font(.system(size: 24, weight: .semibold))
                        .foregroundStyle(statusTint)
                }

                VStack(alignment: .leading, spacing: 5) {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(statusTint)
                            .frame(width: 7, height: 7)
                        Text(statusHeadline)
                            .font(.headline.weight(.semibold))
                            .foregroundStyle(BWTheme.textPrimary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }

                    Text(statusSubline)
                        .font(.caption)
                        .foregroundStyle(BWTheme.textSecondary)
                        .lineLimit(1)

                    if let b = ble.battery {
                        HStack(spacing: 6) {
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule()
                                        .fill(Color.white.opacity(0.1))
                                    Capsule()
                                        .fill(batteryColor)
                                        .frame(width: max(8, geo.size.width * CGFloat(min(100, max(0, b.percent))) / 100.0))
                                }
                            }
                            .frame(width: 66, height: 5)

                            Text("\(b.percent)%")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(batteryColor)

                            if b.isChargingCandidate {
                                Image(systemName: "bolt.fill")
                                    .font(.system(size: 10))
                                    .foregroundStyle(BWTheme.gold)
                            }
                        }
                        .padding(.top, 1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    Task { await vm.checkBattery() }
                } label: {
                    VStack(spacing: 3) {
                        if ble.isScanning {
                            ProgressView()
                                .tint(BWTheme.gold)
                                .controlSize(.small)
                        } else {
                            Image(systemName: batterySymbol)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(ble.battery == nil ? BWTheme.gold : batteryColor)
                        }
                        Text(ble.battery == nil ? "電量" : "更新")
                            .font(.system(size: 10, weight: .medium))
                            .foregroundStyle(BWTheme.textSecondary)
                    }
                    .frame(width: 48, height: 48)
                    .background(BWTheme.surfaceElevated, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 14, style: .continuous)
                            .stroke(BWTheme.stroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
                .disabled(ble.isScanning)
            }

            Divider()
                .overlay(BWTheme.stroke)

            // Contextual Wi-Fi HD Sync Strip (compact when idle; expands cleanly only while syncing)
            syncContextualFooter
        }
        .padding(16)
        .background {
            ZStack {
                LinearGradient(
                    colors: [BWTheme.surfaceElevated.opacity(0.95), BWTheme.surface],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                RadialGradient(
                    colors: [statusTint.opacity(0.14), .clear],
                    center: .topLeading,
                    startRadius: 10,
                    endRadius: 180
                )
            }
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        }
        .overlay(
            RoundedRectangle(cornerRadius: 24, style: .continuous)
                .stroke(BWTheme.strokeHighlight, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var syncContextualFooter: some View {
        switch vm.syncStage {
        case .waitingForWiFi(let ssid):
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 10) {
                    ProgressView()
                        .tint(BWTheme.gold)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("眼鏡熱點「\(ssid)」已喚醒")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(BWTheme.textPrimary)
                        Text("在系統 Wi-Fi 連上後回到 App 即自動下載原圖")
                            .font(.caption2)
                            .foregroundStyle(BWTheme.textSecondary)
                    }
                }

                HStack(spacing: 10) {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        Button {
                            UIApplication.shared.open(url)
                        } label: {
                            Label("開啟 Wi-Fi 設定", systemImage: "wifi")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.black)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 9)
                                .background(BWTheme.gold, in: Capsule())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        vm.cancelWaitingForWiFi()
                    } label: {
                        Text("取消")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(BWTheme.textSecondary)
                            .padding(.horizontal, 16)
                            .padding(.vertical, 9)
                            .background(Color.white.opacity(0.08), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

        case .wakingWiFi:
            HStack(spacing: 10) {
                ProgressView()
                    .tint(BWTheme.gold)
                Text("正在透過藍牙喚醒眼鏡 Wi-Fi 熱點...")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BWTheme.textPrimary)
                Spacer()
            }

        case .syncing(let detail):
            HStack(spacing: 10) {
                ProgressView()
                    .tint(BWTheme.emerald)
                Text(detail)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(BWTheme.textPrimary)
                    .lineLimit(1)
                Spacer()
            }

        case .completed(let count, let latestID):
            HStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(BWTheme.emerald)
                Text(count > 0 ? "已下載 \(count) 張高清原圖" : "眼鏡照片皆已同步")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BWTheme.textPrimary)
                    .lineLimit(1)
                Spacer()
                if let id = latestID {
                    Button {
                        vm.openRecordInGemini(id)
                    } label: {
                        Text("看照片")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(BWTheme.gold, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }

        case .idle:
            HStack(spacing: 10) {
                HStack(spacing: 6) {
                    Image(systemName: vm.isOnGlassesWiFi ? "wifi" : "camera.aperture")
                        .font(.caption)
                        .foregroundStyle(vm.isOnGlassesWiFi ? BWTheme.emerald : BWTheme.textSecondary)
                    Text(
                        vm.isOnGlassesWiFi
                            ? (vm.uncachedGlassesPhotos.isEmpty ? "Wi-Fi 已連線・無未下載原圖" : "發現 \(vm.uncachedGlassesPhotos.count) 張 1300 萬高畫質原圖")
                            : "需要 1300 萬高清原圖時再同步 Wi-Fi"
                    )
                    .font(.caption)
                    .foregroundStyle(BWTheme.textSecondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                }

                Spacer(minLength: 4)

                Button {
                    Task { await vm.startSmartSync() }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: vm.isOnGlassesWiFi ? "arrow.down.circle.fill" : "wifi")
                            .font(.caption2.bold())
                        Text(vm.isOnGlassesWiFi ? "抓原圖" : "同步原圖")
                            .font(.caption2.weight(.bold))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(vm.isOnGlassesWiFi ? Color.black : BWTheme.goldSoft)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        vm.isOnGlassesWiFi ? BWTheme.emerald : BWTheme.gold.opacity(0.16),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(vm.isPipelineBusy)
            }
        }
    }

    // MARK: - 2. Flagship Bento Action Grid

    private var bentoActionGrid: some View {
        VStack(spacing: 12) {
            // Primary Hero Action: Look Through Glasses (BLE Zero-Wi-Fi Vision)
            Button {
                Task { await vm.captureThroughGlassesBLEAndAskGemini() }
            } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(BWTheme.emerald.opacity(0.18))
                            .frame(width: 52, height: 52)
                        if vm.isCapturingBLEPhoto {
                            ProgressView()
                                .tint(BWTheme.emerald)
                        } else {
                            Image(systemName: "eye.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(BWTheme.emerald)
                        }
                    }

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            Text(vm.isCapturingBLEPhoto ? "正在直傳眼前畫面..." : "眼鏡看眼前")
                                .font(.title3.weight(.bold))
                                .foregroundStyle(BWTheme.textPrimary)
                            if ble.isConnected && ble.hasPhotoChannel && !vm.isCapturingBLEPhoto {
                                Text("實體鍵待命")
                                    .font(.system(size: 10, weight: .bold))
                                    .foregroundStyle(BWTheme.emerald)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(BWTheme.emerald.opacity(0.16), in: Capsule())
                            }
                        }

                        Text(
                            ble.photoTransferProgress
                                ?? "免切 Wi-Fi・藍牙拍下眼前交給 Gemini 耳機播報"
                        )
                        .font(.caption)
                        .foregroundStyle(BWTheme.textSecondary)
                        .lineLimit(1)
                    }

                    Spacer(minLength: 4)

                    Image(systemName: "arrow.up.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(BWTheme.emerald)
                        .frame(width: 34, height: 34)
                        .background(BWTheme.emerald.opacity(0.14), in: Circle())
                }
                .padding(16)
                .background(
                    LinearGradient(
                        colors: [BWTheme.emeraldSurface, BWTheme.surface],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 22, style: .continuous)
                        .stroke(BWTheme.emerald.opacity(0.32), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .disabled(vm.isCapturingBLEPhoto)

            // Secondary Twin Square Bento Cards: Voice AI + Simultaneous Interpretation
            HStack(spacing: 12) {
                Button {
                    vm.openVoiceAssistant(startFresh: false)
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ZStack {
                                Circle()
                                    .fill(BWTheme.indigo.opacity(0.22))
                                    .frame(width: 42, height: 42)
                                Image(systemName: "waveform.and.mic")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(BWTheme.indigo)
                            }
                            Spacer()
                            Text("口袋連聊")
                                .font(.system(size: 10, weight: .semibold))
                                .foregroundStyle(BWTheme.indigo)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(BWTheme.indigo.opacity(0.16), in: Capsule())
                        }

                        Spacer(minLength: 10)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("語音問 Gemini")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(BWTheme.textPrimary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                            Text("免拍照・耳機隨時聊")
                                .font(.caption2)
                                .foregroundStyle(BWTheme.textSecondary)
                                .lineLimit(1)
                        }
                    }
                    .padding(15)
                    .frame(maxWidth: .infinity, minHeight: 142, alignment: .leading)
                    .background(
                        LinearGradient(
                            colors: [BWTheme.indigoSurface, BWTheme.surface],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(BWTheme.indigo.opacity(0.30), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                Button {
                    vm.openInterpreter()
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            ZStack {
                                Circle()
                                    .fill(BWTheme.gold.opacity(0.22))
                                    .frame(width: 42, height: 42)
                                Image(systemName: "captions.bubble.fill")
                                    .font(.system(size: 18, weight: .semibold))
                                    .foregroundStyle(BWTheme.gold)
                            }
                            Spacer()
                            Text("\(vm.interpreterSource.shortName) → \(vm.interpreterTarget.shortName)")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(BWTheme.gold, in: Capsule())
                        }

                        Spacer(minLength: 10)

                        VStack(alignment: .leading, spacing: 3) {
                            Text("同聲傳譯")
                                .font(.headline.weight(.bold))
                                .foregroundStyle(BWTheme.textPrimary)
                            Text("英韓日⇄繁中・耳機聽譯")
                                .font(.caption2)
                                .foregroundStyle(BWTheme.textSecondary)
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                    }
                    .padding(15)
                    .frame(maxWidth: .infinity, minHeight: 142, alignment: .leading)
                    .background(
                        LinearGradient(
                            colors: [BWTheme.goldSurface, BWTheme.surface],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        in: RoundedRectangle(cornerRadius: 22, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 22, style: .continuous)
                            .stroke(BWTheme.gold.opacity(0.34), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)
            }

            // Slim Utility Pill Row (Secondary actions tucked neatly without visual noise)
            HStack(spacing: 10) {
                Button {
                    vm.showQuickCamera = true
                } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "iphone.rear.camera")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(BWTheme.goldSoft)
                        Text("手機快拍問 AI")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(BWTheme.textPrimary)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .padding(.horizontal, 12)
                    .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 15, style: .continuous)
                            .stroke(BWTheme.stroke, lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                if let latestSession = mediaStore.voiceSessions.first {
                    Button {
                        vm.openVoiceSession(latestSession.id)
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: latestSession.kind.systemImage)
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(latestSession.kind == .interpreter ? BWTheme.gold : BWTheme.indigo)
                            Text("續看：\(latestSession.title)")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(BWTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .stroke(BWTheme.stroke, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                } else {
                    Button {
                        vm.selectedTab = .gallery
                    } label: {
                        HStack(spacing: 7) {
                            Image(systemName: "sparkles.rectangle.stack")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(BWTheme.textSecondary)
                            Text("瀏覽全部紀錄")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(BWTheme.textPrimary)
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .padding(.horizontal, 12)
                        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 15, style: .continuous)
                                .stroke(BWTheme.stroke, lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - 3. Recent Captures Visual Carousel

    private var recentCapturesSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("最近捕捉")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(BWTheme.textPrimary)
                Spacer()
                Button {
                    vm.selectedTab = .gallery
                } label: {
                    HStack(spacing: 3) {
                        Text("查看全部")
                        Image(systemName: "chevron.right")
                            .font(.caption2.bold())
                    }
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(BWTheme.gold)
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 2)

            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 12) {
                    ForEach(mediaStore.records.prefix(8)) { rec in
                        Button {
                            vm.openRecordInGemini(rec.id)
                        } label: {
                            ZStack(alignment: .bottomLeading) {
                                thumbnail(for: rec)
                                    .frame(width: 148, height: 158)
                                    .clipped()

                                LinearGradient(
                                    colors: [.clear, .black.opacity(0.25), .black.opacity(0.86)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                )

                                VStack(alignment: .leading, spacing: 4) {
                                    HStack(spacing: 4) {
                                        Text(rec.sourceBadge.label)
                                            .font(.system(size: 9, weight: .bold))
                                            .foregroundStyle(badgeForeground(rec.sourceBadge))
                                            .padding(.horizontal, 6)
                                            .padding(.vertical, 2)
                                            .background(badgeBackground(rec.sourceBadge), in: Capsule())
                                        Spacer()
                                        if rec.analysis != nil || !rec.chatHistory.isEmpty {
                                            Image(systemName: "sparkles")
                                                .font(.system(size: 10, weight: .bold))
                                                .foregroundStyle(BWTheme.gold)
                                        }
                                    }

                                    Spacer()

                                    Text(rec.displayTitle)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.leading)

                                    Text(rec.shortTimeDisplay)
                                        .font(.system(size: 10))
                                        .foregroundStyle(.white.opacity(0.68))
                                }
                                .padding(10)
                            }
                            .frame(width: 148, height: 158)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 18, style: .continuous)
                                    .stroke(BWTheme.stroke, lineWidth: 1)
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.top, 4)
    }

    // MARK: - 4. Missing API Key & Error Banners

    private var geminiKeyPromptCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "key.fill")
                .font(.title3)
                .foregroundStyle(BWTheme.gold)
            VStack(alignment: .leading, spacing: 2) {
                Text("尚未設定 Gemini API Key")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BWTheme.textPrimary)
                Text("貼上金鑰後即可啟用視覺分析、語音問答與同聲傳譯")
                    .font(.caption2)
                    .foregroundStyle(BWTheme.textSecondary)
            }
            Spacer()
            Button {
                vm.selectedTab = .settings
            } label: {
                Text("去設定")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 7)
                    .background(BWTheme.gold, in: Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(14)
        .background(BWTheme.goldSurface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(BWTheme.gold.opacity(0.38), lineWidth: 1)
        )
    }

    private func errorBanner(_ err: String) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .foregroundStyle(.red)
                .font(.caption)
                .padding(.top, 2)
            Text(err)
                .font(.caption)
                .foregroundStyle(Color.white.opacity(0.9))
            Spacer(minLength: 4)
            Button {
                vm.lastErrorMessage = nil
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.bold())
                    .foregroundStyle(BWTheme.textSecondary)
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(Color.red.opacity(0.18), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(Color.red.opacity(0.35), lineWidth: 1)
        )
    }

    // MARK: - 5. Glasses Wi-Fi Album Card (only when connected to glasses AP)

    private var glassesAlbumCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("眼鏡本機相簿（1300 萬原圖）")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(BWTheme.textPrimary)
                    Text("共 \(vm.glassesItems.count) 檔・未下載 \(vm.uncachedGlassesPhotos.count) 張")
                        .font(.caption2)
                        .foregroundStyle(BWTheme.textSecondary)
                }
                Spacer()
                if !vm.uncachedGlassesPhotos.isEmpty {
                    Button {
                        Task { await vm.downloadAllNewPhotos() }
                    } label: {
                        Text("全部下載")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(BWTheme.gold, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isPipelineBusy)
                } else {
                    Button {
                        Task { await vm.fetchGlassesMediaList() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                            .font(.caption.bold())
                            .foregroundStyle(BWTheme.gold)
                            .padding(8)
                            .background(BWTheme.surfaceElevated, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isPipelineBusy)
                }
            }

            Divider()
                .overlay(BWTheme.stroke)

            ForEach(vm.glassesItems.prefix(12)) { item in
                HStack(spacing: 10) {
                    Image(systemName: item.kind == .photo ? "photo.fill" : "video.fill")
                        .foregroundStyle(item.kind == .photo ? BWTheme.gold : BWTheme.textMuted)
                        .frame(width: 24)

                    VStack(alignment: .leading, spacing: 2) {
                        Text(shortDate(item.recordedTime))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(BWTheme.textPrimary)
                        Text("\(item.name) • \(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))")
                            .font(.caption2)
                            .foregroundStyle(BWTheme.textSecondary)
                            .lineLimit(1)
                    }

                    Spacer()

                    if item.kind == .photo {
                        if let cached = mediaStore.existingRecord(matching: item) {
                            Button {
                                vm.openRecordInGemini(cached.id)
                            } label: {
                                Text("看圖問 AI")
                                    .font(.caption2.weight(.bold))
                                    .foregroundStyle(.black)
                                    .padding(.horizontal, 10)
                                    .padding(.vertical, 6)
                                    .background(BWTheme.gold, in: Capsule())
                            }
                            .buttonStyle(.plain)
                        } else {
                            Button {
                                Task { await vm.downloadSingleGlassesPhoto(item) }
                            } label: {
                                Text("下載")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(BWTheme.textPrimary)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(BWTheme.surfaceElevated, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .disabled(vm.isPipelineBusy)
                        }
                    } else {
                        Text("影片")
                            .font(.caption2)
                            .foregroundStyle(BWTheme.textMuted)
                    }
                }
                .padding(.vertical, 2)
            }
        }
        .padding(16)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
    }

    // MARK: - Helpers

    private var statusTint: Color {
        if vm.isOnGlassesWiFi || ble.isConnected { return BWTheme.emerald }
        return BWTheme.gold
    }

    private var statusHeadline: String {
        if vm.isOnGlassesWiFi { return "眼鏡 Wi-Fi 已連線" }
        if ble.isConnected { return "眼鏡藍牙已連線" }
        return "正在尋找 BW1300…"
    }

    private var statusSubline: String {
        if vm.isOnGlassesWiFi { return "可抓 1300 萬高畫質原圖" }
        if ble.isConnected { return "按眼鏡右鏡腳拍照鍵可直接問 Gemini" }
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
        guard let pct = ble.battery?.percent else { return BWTheme.textSecondary }
        if pct <= 15 { return .red }
        if pct <= 30 { return BWTheme.gold }
        return BWTheme.emerald
    }

    private func badgeBackground(_ badge: MediaSourceBadge) -> Color {
        switch badge {
        case .glassesBLE: return BWTheme.emerald.opacity(0.85)
        case .glassesHD: return BWTheme.gold.opacity(0.92)
        case .phoneQuick: return BWTheme.indigo.opacity(0.88)
        case .imported: return Color.white.opacity(0.22)
        }
    }

    private func badgeForeground(_ badge: MediaSourceBadge) -> Color {
        switch badge {
        case .glassesBLE, .glassesHD: return .black
        case .phoneQuick, .imported: return .white
        }
    }

    @ViewBuilder
    private func thumbnail(for record: StoredMediaRecord) -> some View {
        if let data = mediaStore.imageData(for: record),
           let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
        } else {
            BWTheme.surfaceElevated
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(BWTheme.textMuted)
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
