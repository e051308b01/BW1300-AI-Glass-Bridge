import SwiftUI
import UIKit
import SceneKit
import CoreMotion
import CoreLocation
import MapKit
import AVFoundation
import AVKit
import BW1300SharedCore

// MARK: - 1. Photo Gemini Chat View (Apple Native Style)

struct PhotoGeminiChatView: View {
    @EnvironmentObject private var vm: BridgeViewModel
    let recordID: UUID

    var body: some View {
        PhotoGeminiChatContent(
            vm: vm,
            mediaStore: vm.mediaStore,
            voice: vm.voice,
            recordID: recordID
        )
    }
}

private struct PhotoGeminiChatContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var mediaStore: LocalMediaStore
    @ObservedObject var voice: VoiceAssistantService
    let recordID: UUID

    @State private var inputQuestion = ""
    @State private var collapsePhoto = false

    private var record: StoredMediaRecord? {
        mediaStore.records.first(where: { $0.id == recordID })
    }

    private var quickPrompts: [String] {
        vm.selectedVisionMode.quickPrompts
    }

    var body: some View {
        Group {
            if let rec = record {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                photoPreviewCard(rec)
                                visionModePickerRow
                                quickActionRow(rec)

                                if let err = vm.lastErrorMessage {
                                    HStack(alignment: .top, spacing: 8) {
                                        Image(systemName: "exclamationmark.triangle.fill")
                                            .foregroundStyle(.red)
                                        Text(err)
                                            .font(.caption)
                                            .foregroundStyle(.red)
                                    }
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
                                }

                                if let savedMsg = vm.photoSaveFeedback {
                                    HStack(spacing: 8) {
                                        Image(systemName: "checkmark.circle.fill")
                                            .foregroundStyle(.green)
                                        Text(savedMsg)
                                            .font(.caption.weight(.medium))
                                            .foregroundStyle(.green)
                                    }
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.green.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                                }

                                if let analysis = rec.analysis {
                                    analysisCard(analysis)
                                }

                                if !rec.ocrLines.isEmpty {
                                    ocrCard(rec.ocrLines)
                                }

                                chatSection(rec)

                                Color.clear
                                    .frame(height: 12)
                                    .id("chat-bottom")
                            }
                            .padding(16)
                        }
                        .onChange(of: rec.chatHistory.count) { _, _ in
                            withAnimation {
                                proxy.scrollTo("chat-bottom", anchor: .bottom)
                            }
                        }
                    }

                    inputBar(rec)
                }
                .background(Color(.systemGroupedBackground))
                .navigationTitle(rec.displayTitle)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar(.hidden, for: .tabBar)
                .onAppear {
                    vm.photoSaveFeedback = nil
                }
                .onDisappear {
                    voice.resetAudioRoute()
                }
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        HStack(spacing: 12) {
                            if voice.isSpeaking {
                                Button {
                                    voice.stopSpeaking()
                                } label: {
                                    Image(systemName: "speaker.slash.fill")
                                        .foregroundStyle(.red)
                                }
                            }
                            Menu {
                                Button {
                                    Task { await vm.saveRecordToPhotosLibrary(rec.id) }
                                } label: {
                                    Label(
                                        rec.isSavedToPhotos ? "再次存入 iPhone 相簿" : "存入 iPhone 相簿",
                                        systemImage: "square.and.arrow.down"
                                    )
                                }
                                Button {
                                    withAnimation { collapsePhoto.toggle() }
                                } label: {
                                    Label(collapsePhoto ? "展開照片" : "收合照片", systemImage: "photo")
                                }
                                if !rec.chatHistory.isEmpty {
                                    Button(role: .destructive) {
                                        mediaStore.clearChat(for: rec.id)
                                    } label: {
                                        Label("清除對話紀錄", systemImage: "trash")
                                    }
                                }
                            } label: {
                                Image(systemName: "ellipsis.circle")
                            }
                        }
                    }
                }
            } else {
                ContentUnavailableView("找不到這張照片", systemImage: "photo")
            }
        }
    }

    @ViewBuilder
    private func photoPreviewCard(_ rec: StoredMediaRecord) -> some View {
        if let data = mediaStore.imageData(for: rec),
           let image = UIImage(data: data) {
            ZStack {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: collapsePhoto ? 116 : 264)
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))

                VStack {
                    HStack {
                        HStack(spacing: 4) {
                            Image(systemName: rec.sourceBadge.systemImage)
                                .font(.caption2.bold())
                            Text("\(rec.sourceBadge.label) · \(rec.shortTimeDisplay)")
                                .font(.caption2.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.58), in: Capsule())
                        Spacer()
                    }
                    Spacer()
                    HStack {
                        Spacer()
                        Button {
                            withAnimation(.spring(duration: 0.25)) {
                                collapsePhoto.toggle()
                            }
                        } label: {
                            Image(systemName: collapsePhoto ? "arrow.down.right.and.arrow.up.left" : "chevron.up")
                                .font(.caption.bold())
                                .foregroundStyle(.white)
                                .padding(8)
                                .background(.black.opacity(0.55), in: Circle())
                        }
                    }
                }
                .padding(10)
            }
        }
    }

    private var visionModePickerRow: some View {
        VStack(alignment: .leading, spacing: 6) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(BWGeminiVisionMode.allCases) { mode in
                        let selected = vm.selectedVisionMode == mode
                        Button {
                            withAnimation(.easeInOut(duration: 0.18)) {
                                vm.selectedVisionMode = mode
                            }
                        } label: {
                            HStack(spacing: 5) {
                                Image(systemName: mode.systemImage)
                                    .font(.footnote.weight(.semibold))
                                Text(mode.shortTitle)
                                    .font(.footnote.weight(.semibold))
                            }
                            .foregroundStyle(selected ? Color.white : Color.primary)
                            .padding(.horizontal, 13)
                            .padding(.vertical, 9)
                            .background(
                                selected ? Color.accentColor : Color(.secondarySystemGroupedBackground),
                                in: Capsule()
                            )
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if vm.selectedVisionMode != .standard {
                HStack(spacing: 5) {
                    Image(systemName: vm.selectedVisionMode.systemImage)
                        .font(.caption2)
                        .foregroundStyle(Color.accentColor)
                    Text("\(vm.selectedVisionMode.shortTitle)：\(vm.selectedVisionMode.subtitle)")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 4)
            }
        }
    }

    @ViewBuilder
    private func quickActionRow(_ rec: StoredMediaRecord) -> some View {
        HStack(spacing: 8) {
            Button {
                Task { await vm.analyzeRecordWithGemini(rec.id, speakResult: vm.autoSpeakAnswers) }
            } label: {
                HStack(spacing: 5) {
                    if vm.isAnalyzing {
                        ProgressView()
                            .tint(.white)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.footnote)
                    }
                    Text(vm.isAnalyzing ? "分析中..." : "Gemini 分析")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.regular)
            .disabled(vm.isAnalyzing || vm.isAsking)

            Button {
                Task { await vm.runOCR(for: rec.id) }
            } label: {
                HStack(spacing: 4) {
                    if vm.isRunningOCR {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "text.viewfinder")
                            .font(.footnote)
                    }
                    Text("OCR")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(vm.isRunningOCR)

            Button {
                Task { await vm.saveRecordToPhotosLibrary(rec.id) }
            } label: {
                HStack(spacing: 4) {
                    if vm.isSavingToPhotos {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: rec.isSavedToPhotos ? "checkmark" : "square.and.arrow.down")
                            .font(.footnote)
                    }
                    Text(rec.isSavedToPhotos ? "已存" : "存相簿")
                        .font(.footnote.weight(.medium))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .padding(.vertical, 6)
            }
            .buttonStyle(.bordered)
            .controlSize(.regular)
            .tint(rec.isSavedToPhotos ? .green : .accentColor)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(vm.isSavingToPhotos)
        }
    }

    @ViewBuilder
    private func analysisCard(_ analysis: BWAIAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Gemini 場景分析", systemImage: "sparkles")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.blue)
                Spacer()
                Button {
                    if voice.isSpeaking {
                        voice.stopSpeaking()
                    } else {
                        voice.speak(analysis.observedDescription)
                    }
                } label: {
                    Label(voice.isSpeaking ? "停止" : "朗讀", systemImage: voice.isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .controlSize(.mini)
            }

            Text(analysis.observedDescription)
                .font(.subheadline)
                .lineSpacing(3)
                .textSelection(.enabled)

            if !analysis.recognizedText.isEmpty {
                Text("畫面文字：" + analysis.recognizedText.joined(separator: " / "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if !analysis.unverifiedClaims.isEmpty {
                Text("不確定細節：" + analysis.unverifiedClaims.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    @ViewBuilder
    private func ocrCard(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("本機 OCR 文字（\(lines.count) 行）", systemImage: "text.viewfinder")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(lines.joined(separator: "\n"))
                .font(.caption)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ViewBuilder
    private func chatSection(_ rec: StoredMediaRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(quickPrompts, id: \.self) { prompt in
                        Button(prompt) {
                            Task { await vm.askGemini(for: rec.id, question: prompt) }
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color(.secondarySystemGroupedBackground), in: Capsule())
                        .buttonStyle(.plain)
                        .disabled(vm.isAsking)
                    }
                }
            }

            ForEach(rec.chatHistory) { turn in
                HStack {
                    if turn.role == .user { Spacer(minLength: 40) }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(turn.text)
                            .font(.subheadline)
                            .foregroundStyle(turn.role == .user ? Color.white : Color.primary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                        if turn.role == .model {
                            Button {
                                voice.speak(turn.text)
                            } label: {
                                Label("耳機朗讀", systemImage: "speaker.wave.2")
                                    .font(.caption2.weight(.medium))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        turn.role == .user
                            ? Color.accentColor
                            : Color(.secondarySystemGroupedBackground),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous)
                    )
                    if turn.role == .model { Spacer(minLength: 40) }
                }
            }

            if vm.isAsking {
                HStack(spacing: 8) {
                    ProgressView()
                        .controlSize(.small)
                    Text("Gemini 正在回答...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }
        }
    }

    @ViewBuilder
    private func inputBar(_ rec: StoredMediaRecord) -> some View {
        VStack(spacing: 8) {
            if voice.isListening {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                    Text(voice.liveTranscript.isEmpty ? "正在聆聽..." : voice.liveTranscript)
                        .font(.caption)
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                    Spacer()
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
            }

            HStack(spacing: 10) {
                Button {
                    toggleVoice(for: rec.id)
                } label: {
                    Image(systemName: voice.isListening ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.system(size: 32))
                        .foregroundStyle(voice.isListening ? Color.red : Color.accentColor)
                }
                .disabled(vm.isAsking)

                TextField("說或輸入問題問 Gemini...", text: $inputQuestion)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendQuestion(rec.id) }
                    .disabled(vm.isAsking)

                Button {
                    sendQuestion(rec.id)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                }
                .disabled(vm.isAsking || inputQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(.ultraThinMaterial)
    }

    private func toggleVoice(for id: UUID) {
        if voice.isListening {
            let spoken = voice.stopListening()
            if !spoken.isEmpty {
                Task { await vm.askGemini(for: id, question: spoken) }
            }
        } else {
            Task {
                do {
                    try await voice.startListening()
                } catch {
                    vm.lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func sendQuestion(_ id: UUID) {
        let q = inputQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputQuestion = ""
        Task { await vm.askGemini(for: id, question: q) }
    }
}

// MARK: - 2. Pure Voice / Text Gemini Assistant Sheet (Apple Native Style)

struct VoiceGeminiSheetView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        VoiceGeminiSheetContent(
            vm: vm,
            voice: vm.voice,
            liveVoice: vm.liveVoice,
            phoneCamera: vm.phoneCamera
        )
    }
}

private struct VoiceGeminiSheetContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var voice: VoiceAssistantService
    @ObservedObject var liveVoice: GeminiLiveVoiceEngine
    @ObservedObject var phoneCamera: PhoneLiveCameraEngine
    @Environment(\.dismiss) private var dismiss

    @State private var useLiveMode = true
    @State private var inputText = ""
    @State private var continuousPocketMode = false
    @State private var isLiveCameraOn = false
    @StateObject private var routeMonitor = AudioOutputRouteMonitor()

    private let starterPrompts = [
        "今天台灣天氣或穿搭建議？",
        "幫我把下一句翻譯成英文",
        "用三句話介紹量子電腦",
        "幫我整理待辦提醒清單"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {

                ZStack(alignment: .topTrailing) {
                    subtitleArea
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                    if isLiveCameraOn {
                        liveCameraCard
                            .padding(.top, 8)
                            .padding(.trailing, 14)
                            .transition(.scale.combined(with: .opacity))
                    }
                }
                .frame(maxHeight: .infinity)

                if liveVoice.isConnected || liveVoice.isConnecting {
                    compactLiveBar
                } else {
                    startBar
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .onAppear {
                wireVoiceCallbacks()
            }
            .onChange(of: useLiveMode) { _, isLive in
                if isLive {
                    continuousPocketMode = false
                    voice.onAutoCommitTranscript = nil
                    voice.onFinishSpeaking = nil
                    voice.resetAudioRoute()
                } else {
                    turnOffLiveCamera()
                    vm.stopGeminiLiveVoice()
                    wireVoiceCallbacks()
                }
            }
            .onChange(of: liveVoice.isConnected) { _, connected in
                if !connected && isLiveCameraOn {
                    // Keep preview visible if user turned it on pre-call, or stop frame handler cleanly
                    phoneCamera.setLiveFrameHandler(nil)
                } else if connected && isLiveCameraOn {
                    attachLiveCameraVideoFeed()
                }
            }
            .onDisappear {
                continuousPocketMode = false
                voice.onAutoCommitTranscript = nil
                voice.onFinishSpeaking = nil
                voice.resetAudioRoute()
                turnOffLiveCamera()
                vm.stopGeminiLiveVoice()
            }
        }
    }

    private func toggleLiveCamera() {
        withAnimation(.spring(duration: 0.24)) {
            isLiveCameraOn.toggle()
        }
        if isLiveCameraOn {
            phoneCamera.start()
            if liveVoice.isConnected {
                attachLiveCameraVideoFeed()
            }
        } else {
            phoneCamera.stop()
        }
    }

    private func turnOffLiveCamera() {
        isLiveCameraOn = false
        phoneCamera.stop()
    }

    private func attachLiveCameraVideoFeed() {
        let engine = liveVoice
        phoneCamera.setLiveFrameHandler { jpeg in
            Task { @MainActor in
                engine.sendVideoFrameJPEG(jpeg)
            }
        }
    }

    private var liveCameraCard: some View {
        ZStack {
            PhoneCameraPreviewLayerView(session: phoneCamera.session, fillScreen: true)
                .frame(width: 118, height: 158)
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))

            VStack {
                HStack(spacing: 8) {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(liveVoice.isConnected ? Color.red : Color.orange)
                            .frame(width: 7, height: 7)
                        Text(liveVoice.isConnected ? "LIVE 視訊中・1 FPS" : "鏡頭已預覽（連線後自動傳送畫面）")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.60), in: Capsule())

                    Spacer()

                    Button {
                        phoneCamera.flipCamera()
                    } label: {
                        Image(systemName: "camera.rotate.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.black.opacity(0.58), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Button {
                        toggleLiveCamera()
                    } label: {
                        Image(systemName: "video.slash.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(Color.red.opacity(0.75), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
                .padding(10)
                Spacer()
            }

            if let camErr = phoneCamera.errorMessage {
                Text(camErr)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(10)
                    .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 12))
                    .padding(12)
            }
        }
        .frame(width: 118, height: 158)
        .shadow(color: Color.black.opacity(0.14), radius: 10, x: 0, y: 4)
    }

    private var activeErrorMessage: String? {
        useLiveMode ? (liveVoice.lastErrorMessage ?? vm.lastErrorMessage) : vm.lastErrorMessage
    }

    private var modeSwitchStrip: some View {
        Picker("語音模式", selection: $useLiveMode) {
            Text("⚡ 即時通話 (Live)").tag(true)
            Text("💬 傳統問答").tag(false)
        }
        .pickerStyle(.segmented)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground).opacity(0.6))
    }

    private var liveEmptyStateHeader: some View {
        VStack(spacing: 16) {
            Button {
                Task { await vm.toggleGeminiLiveVoice() }
            } label: {
                liveOrbView(diameter: isLiveCameraOn ? 72 : 64)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(liveVoice.isConnected ? "結束語音聊" : "開始語音聊")
                .padding(.top, isLiveCameraOn ? 8 : 20)



        }
    }

    private var liveStatusOrbStrip: some View {
        HStack(spacing: 12) {
            Button {
                Task { await vm.toggleGeminiLiveVoice() }
            } label: {
                liveOrbView(diameter: 44)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("結束語音聊")
            VStack(alignment: .leading, spacing: 2) {
                Text(liveVoice.isModelSpeaking ? "Gemini 回覆中（開口即可打斷）" : (liveVoice.isMicMuted ? "麥克風已靜音" : "聆聽中・直接說話即可"))
                    .font(.subheadline.weight(.semibold))
                Text("模型 \(GeminiLiveVoiceEngine.defaultModel) · 聲音 \(liveVoice.selectedVoice.shortName)\(isLiveCameraOn ? " · 視訊中" : "")")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            Spacer()
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func liveOrbView(diameter: CGFloat) -> some View {
        let pulseScale: CGFloat = {
            if liveVoice.isModelSpeaking { return 1.16 }
            if liveVoice.isConnected && !liveVoice.isMicMuted {
                return 1.0 + CGFloat(min(0.28, liveVoice.micLevel * 0.35))
            }
            return 1.0
        }()
        let orbColors: [Color] = {
            if liveVoice.isConnecting { return [.orange, .yellow] }
            if liveVoice.isModelSpeaking { return [.teal, .blue] }
            if liveVoice.isConnected { return [.indigo, .cyan] }
            return [.indigo.opacity(0.65), .purple.opacity(0.55)]
        }()

        return ZStack {
            Circle()
                .fill(
                    RadialGradient(
                        colors: [orbColors[0].opacity(0.28), orbColors[1].opacity(0.05)],
                        center: .center,
                        startRadius: diameter * 0.2,
                        endRadius: diameter * 0.72
                    )
                )
                .frame(width: diameter * 1.25, height: diameter * 1.25)
                .scaleEffect(pulseScale)
                .animation(.easeOut(duration: 0.14), value: pulseScale)

            Circle()
                .fill(LinearGradient(colors: orbColors, startPoint: .topLeading, endPoint: .bottomTrailing))
                .frame(width: diameter * 0.78, height: diameter * 0.78)
                .shadow(color: orbColors[0].opacity(0.35), radius: 10, x: 0, y: 4)

            if liveVoice.isConnecting {
                ProgressView()
                    .tint(.white)
            } else {
                Image(systemName: liveVoice.isModelSpeaking ? "speaker.wave.3.fill" : (liveVoice.isMicMuted ? "mic.slash.fill" : "waveform"))
                    .font(.system(size: diameter * 0.30, weight: .semibold))
                    .foregroundStyle(.white)
            }
        }
    }

    private var subtitleArea: some View {
        VStack(spacing: 10) {
            Spacer()
            if !liveVoice.liveUserTranscript.isEmpty {
                Text(liveVoice.liveUserTranscript)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
            if !liveVoice.liveModelTranscript.isEmpty {
                Text(liveVoice.liveModelTranscript)
                    .font(.title3.weight(.medium))
                    .multilineTextAlignment(.center)
                    .lineSpacing(4)
            } else if liveVoice.isConnected || liveVoice.isConnecting {
                Text(liveVoice.isConnecting ? "連線中…" : "我在聽，直接說話")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else if let last = vm.voiceChatHistory.last {
                Text(last.text)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(3)
            }
            if let err = liveVoice.lastErrorMessage ?? vm.lastErrorMessage {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red.opacity(0.85))
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 8)
            }
            Spacer()
        }
        .padding(.horizontal, 24)
        .animation(.easeOut(duration: 0.2), value: liveVoice.liveModelTranscript)
    }

    private var startBar: some View {
            if !ProcessInfo.processInfo.isiOSAppOnMac {
            Button {
                toggleLiveCamera()
            } label: {
                Image(systemName: isLiveCameraOn ? "video.fill" : "video")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isLiveCameraOn ? Color.white : Color.primary)
                    .frame(width: 44, height: 44)
                    .background(isLiveCameraOn ? Color.green : Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("視訊")
            }
        HStack(spacing: 14) {
            Button {
                Task { await vm.toggleGeminiLiveVoice() }
            } label: {
                Label("開始對話", systemImage: "waveform")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .frame(height: 50)
                    .background(Color.indigo, in: Capsule())
            }
            .buttonStyle(.plain)

            Menu {
                Button {
                    vm.cycleVIVEEShellTheme()
                } label: {
                    Label("換殼主題", systemImage: "paintpalette")
                }
                Toggle(isOn: $liveVoice.liveGoogleSearchEnabled) {
                    Label("Google 搜尋", systemImage: "globe")
                }
                Label("聲音：\(liveVoice.selectedVoice.shortName)", systemImage: "person.wave.2")
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Color.primary)
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .accessibilityLabel("設定")
        }
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    private var compactLiveBar: some View {
            if !ProcessInfo.processInfo.isiOSAppOnMac {
            Button {
                toggleLiveCamera()
            } label: {
                Image(systemName: isLiveCameraOn ? "video.fill" : "video")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(isLiveCameraOn ? Color.white : Color.primary)
                    .frame(width: 44, height: 44)
                    .background(isLiveCameraOn ? Color.green : Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("視訊")
            }
        HStack(spacing: 18) {
            Button {
                liveVoice.toggleMute()
            } label: {
                Image(systemName: liveVoice.isMicMuted ? "mic.slash.fill" : "mic.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(liveVoice.isMicMuted ? Color.red : Color.primary)
                    .frame(width: 44, height: 44)
                    .background(Color(.secondarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(liveVoice.isMicMuted ? "取消靜音" : "靜音")

            HStack(spacing: 6) {
                Circle()
                    .fill(liveVoice.isConnecting ? Color.orange : Color.green)
                    .frame(width: 7, height: 7)
                Text(liveVoice.isConnecting ? "連線中" : (liveVoice.isModelSpeaking ? "Javis 說話中" : "聆聽中"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }

            Button {
                Task { await vm.toggleGeminiLiveVoice() }
            } label: {
                Image(systemName: "phone.down.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(Color.red, in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("結束對話")
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity)
        .background(.ultraThinMaterial)
    }

    private var liveControlDeck: some View {
        VStack(spacing: 10) {
            // Row 1: Full-width status line (never truncates under Large Dynamic Type)
            HStack(spacing: 6) {
                Circle()
                    .fill(liveVoice.isConnecting ? Color.orange : (liveVoice.isConnected ? Color.green : Color.gray.opacity(0.5)))
                    .frame(width: 8, height: 8)
                Text(liveVoice.statusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            // Row 2: 3 spacious single-line option pills (Camera, Search, Voice)
            HStack(spacing: 8) {
            if !ProcessInfo.processInfo.isiOSAppOnMac {
                Button {
                    toggleLiveCamera()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: isLiveCameraOn ? "video.fill" : "video")
                            .font(.caption2.weight(.semibold))
                        Text("鏡頭")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(isLiveCameraOn ? Color.white : Color.primary)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        isLiveCameraOn ? Color.green : Color(.tertiarySystemFill),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                Button {
                    liveVoice.liveGoogleSearchEnabled.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: liveVoice.liveGoogleSearchEnabled ? "globe.asia.australia.fill" : "globe")
                            .font(.caption2.weight(.semibold))
                        Text("搜尋")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(
                        liveVoice.liveGoogleSearchEnabled
                            ? (liveVoice.isConnected ? Color.secondary : Color.blue)
                            : Color.secondary
                    )
            }
                Button {
                    liveVoice.liveGoogleSearchEnabled.toggle()
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: liveVoice.liveGoogleSearchEnabled ? "globe.asia.australia.fill" : "globe")
                            .font(.caption2.weight(.semibold))
                        Text("搜尋")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(
                        liveVoice.liveGoogleSearchEnabled
                            ? (liveVoice.isConnected ? Color.secondary : Color.blue)
                            : Color.secondary
                    )
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(
                        liveVoice.liveGoogleSearchEnabled ? Color.blue.opacity(0.14) : Color(.tertiarySystemFill),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)
                .disabled(liveVoice.isConnected || liveVoice.isConnecting)

                Menu {
                    ForEach(GeminiLiveVoicePreset.allCases) { preset in
                        Button {
                            liveVoice.selectedVoice = preset
                        } label: {
                            if liveVoice.selectedVoice == preset {
                                Label(preset.displayName, systemImage: "checkmark")
                            } else {
                                Text(preset.displayName)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "person.wave.2")
                            .font(.caption2.weight(.semibold))
                        Text(liveVoice.selectedVoice.shortName)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                    }
                    .foregroundStyle(liveVoice.isConnected ? Color.secondary : Color.accentColor)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemFill), in: Capsule())
                }
                .disabled(liveVoice.isConnected || liveVoice.isConnecting)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)

            HStack(spacing: 28) {
                Button {
                    liveVoice.toggleMute()
                } label: {
                    Image(systemName: liveVoice.isMicMuted ? "mic.slash.fill" : "mic.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(liveVoice.isMicMuted ? Color.red : (liveVoice.isConnected ? Color.primary : Color.secondary))
                        .frame(width: 56, height: 56)
                        .background(Color(.secondarySystemGroupedBackground), in: Circle())
                        .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .disabled(!liveVoice.isConnected)
                .opacity(liveVoice.isConnected ? 1 : 0.45)

                Color.clear.frame(width: 74, height: 74)

                Button {
                    liveVoice.interruptModelPlayback()
                } label: {
                    Image(systemName: "hand.raised.fill")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(liveVoice.isModelSpeaking ? Color.orange : Color.secondary)
                        .frame(width: 56, height: 56)
                        .background(Color(.secondarySystemGroupedBackground), in: Circle())
                        .shadow(color: Color.black.opacity(0.08), radius: 6, x: 0, y: 2)
                }
                .buttonStyle(.plain)
                .disabled(!liveVoice.isModelSpeaking)
                .opacity(liveVoice.isModelSpeaking ? 1 : 0.45)
            }

            if liveVoice.isConnected {
                HStack(spacing: 8) {
                    TextField("通話中也可以打字插話...", text: $inputText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                        .submitLabel(.send)
                        .onSubmit { sendLiveText() }

                    Button {
                        sendLiveText()
                    } label: {
                        Image(systemName: "arrow.up.circle.fill")
                            .font(.system(size: 30))
                    }
                    .disabled(inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.bottom, 14)
        .background(.ultraThinMaterial)
    }

    private var emptyStateHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(Color.indigo.opacity(0.12))
                    .frame(width: 68, height: 68)
                Image(systemName: "waveform")
                    .font(.system(size: 28, weight: .semibold))
                    .foregroundStyle(.indigo)
            }
            .padding(.top, 12)

            Text("免拍照，直接用語音問 Gemini")
                .font(.headline)

            Text("開啟「口袋連聊」後，說完停頓 2 秒會自動送出並從耳機回覆（上方可切換 AirPods／眼鏡）。")
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 16)

            VStack(spacing: 8) {
                ForEach(starterPrompts, id: \.self) { prompt in
                    Button {
                        Task { await vm.askGeminiVoiceOnly(prompt) }
                    } label: {
                        HStack {
                            Text(prompt)
                                .font(.subheadline)
                                .foregroundStyle(.primary)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isVoiceAsking)
                }
            }
            .padding(.top, 4)
        }
    }

    private var voiceControlDeck: some View {
        VStack(spacing: 10) {
            Toggle(isOn: $continuousPocketMode) {
                HStack(spacing: 6) {
                    Image(systemName: "infinity")
                        .foregroundStyle(continuousPocketMode ? Color.green : Color.secondary)
                    Text("口袋連聊（說完自動送出）")
                        .font(.footnote.weight(.medium))
                }
            }
            .tint(.green)
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .onChange(of: continuousPocketMode) { _, enabled in
                if enabled {
                    wireVoiceCallbacks()
                    if !voice.isListening && !voice.isSpeaking && !vm.isVoiceAsking {
                        Task {
                            do {
                                try await voice.startListening(autoSendOnSilence: true)
                            } catch {
                                continuousPocketMode = false
                                vm.lastErrorMessage = error.localizedDescription
                            }
                        }
                    }
                } else {
                    voice.stopListening()
                }
            }

            if voice.isListening {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 8, height: 8)
                    Text(voice.liveTranscript.isEmpty ? voice.statusText : voice.liveTranscript)
                        .font(.subheadline)
                        .lineLimit(3)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }

            HStack(spacing: 12) {
                if voice.isSpeaking {
                    Button {
                        voice.stopSpeaking()
                    } label: {
                        Label("停止", systemImage: "speaker.slash.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }

                Button {
                    toggleVoiceAsk()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                            .font(.headline)
                        Text(voice.isListening ? "說完了，送出" : "按一下開始說話")
                            .font(.headline)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 13)
                    .background(
                        voice.isListening ? Color.red : Color.accentColor,
                        in: Capsule()
                    )
                }
                .disabled(vm.isVoiceAsking)
            }
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                TextField("也可以直接打字...", text: $inputText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendTypedQuestion() }
                    .disabled(vm.isVoiceAsking)

                Button {
                    sendTypedQuestion()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                }
                .disabled(vm.isVoiceAsking || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .background(.ultraThinMaterial)
    }

    private func wireVoiceCallbacks() {
        voice.onAutoCommitTranscript = { spoken in
            Task {
                await vm.askGeminiVoiceOnly(spoken)
            }
        }
        voice.onFinishSpeaking = {
            guard continuousPocketMode, !vm.isVoiceAsking else { return }
            Task {
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled, continuousPocketMode, !voice.isListening, !voice.isSpeaking, !vm.isVoiceAsking else { return }
                try? await voice.startListening(autoSendOnSilence: true)
            }
        }
    }

    private func toggleVoiceAsk() {
        if voice.isListening {
            let spoken = voice.stopListening()
            if !spoken.isEmpty {
                Task { await vm.askGeminiVoiceOnly(spoken) }
            }
        } else {
            wireVoiceCallbacks()
            Task {
                do {
                    try await voice.startListening(autoSendOnSilence: continuousPocketMode)
                } catch {
                    vm.lastErrorMessage = error.localizedDescription
                }
            }
        }
    }

    private func sendTypedQuestion() {
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputText = ""
        Task { await vm.askGeminiVoiceOnly(q) }
    }

    private func sendLiveText() {
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputText = ""
        liveVoice.sendText(q)
    }
}

// MARK: - 3. Native iPhone Camera Capture Sheet

struct QuickCameraPicker: UIViewControllerRepresentable {
    let onCapture: (Data) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(.camera) ? .camera : .photoLibrary
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    final class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: QuickCameraPicker

        init(parent: QuickCameraPicker) {
            self.parent = parent
        }

        func imagePickerController(
            _ picker: UIImagePickerController,
            didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]
        ) {
            if let image = info[.originalImage] as? UIImage,
               let jpeg = image.jpegData(compressionQuality: 0.85) {
                parent.onCapture(jpeg)
            }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

// MARK: - Audio Output Route (AirPods / BW1300 glasses / iPhone) Picker

/// Observes the current iOS audio output route so the UI can show "AirPods Pro" / "BW1300" / "iPhone 喇叭".
@MainActor
final class AudioOutputRouteMonitor: ObservableObject {
    @Published private(set) var outputName: String = "iPhone"
    @Published private(set) var symbol: String = "iphone"
    @Published private(set) var isAirPods = false
    @Published private(set) var isBuiltInSpeaker = false

    private var observer: NSObjectProtocol?

    init() {
        refresh()
        observer = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        if let observer {
            NotificationCenter.default.removeObserver(observer)
        }
    }

    func refresh() {
        guard let port = AVAudioSession.sharedInstance().currentRoute.outputs.first else {
            outputName = "iPhone"
            symbol = "iphone"
            isAirPods = false
            isBuiltInSpeaker = true
            return
        }
        let name = port.portName
        let lower = name.lowercased()
        switch port.portType {
        case .bluetoothA2DP, .bluetoothHFP, .bluetoothLE:
            isBuiltInSpeaker = false
            if lower.contains("airpods") {
                outputName = name
                symbol = lower.contains("max") ? "airpodsmax" : (lower.contains("pro") ? "airpodspro" : "airpods")
                isAirPods = true
            } else if lower.contains("bw") || lower.contains("glass") || name.contains("眼鏡") {
                outputName = name
                symbol = "sunglasses.fill"
                isAirPods = false
            } else {
                outputName = name
                symbol = "headphones"
                isAirPods = false
            }
        case .builtInSpeaker:
            outputName = ProcessInfo.processInfo.isiOSAppOnMac ? "Mac 內建喇叭" : "iPhone 喇叭"
            symbol = "speaker.wave.2.fill"
            isAirPods = false
            isBuiltInSpeaker = true
        case .builtInReceiver:
            outputName = ProcessInfo.processInfo.isiOSAppOnMac ? "Mac 內建喇叭" : "iPhone 聽筒"
            symbol = "iphone"
            isAirPods = false
            isBuiltInSpeaker = true
        case .headphones, .usbAudio:
            outputName = name
            symbol = "headphones"
            isAirPods = false
            isBuiltInSpeaker = false
        case .airPlay:
            outputName = name
            symbol = "airplayaudio"
            isAirPods = false
            isBuiltInSpeaker = false
        default:
            outputName = name
            symbol = "speaker.wave.2.fill"
            isAirPods = false
            isBuiltInSpeaker = false
        }
    }
}

/// Hidden system `AVRoutePickerView`; bumping `trigger` programmatically opens the iOS output chooser sheet.
private struct AudioRoutePickerHost: UIViewRepresentable {
    let trigger: Int

    final class Coordinator {
        var lastTrigger = 0
    }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView(frame: CGRect(x: 0, y: 0, width: 30, height: 30))
        picker.prioritizesVideoDevices = false
        picker.tintColor = .clear
        picker.activeTintColor = .clear
        picker.backgroundColor = .clear
        picker.isUserInteractionEnabled = false
        return picker
    }

    func updateUIView(_ picker: AVRoutePickerView, context: Context) {
        guard trigger != context.coordinator.lastTrigger else { return }
        context.coordinator.lastTrigger = trigger
        DispatchQueue.main.async {
            Self.findButton(in: picker)?.sendActions(for: .touchUpInside)
        }
    }

    private static func findButton(in view: UIView) -> UIButton? {
        for sub in view.subviews {
            if let button = sub as? UIButton { return button }
            if let nested = findButton(in: sub) { return nested }
        }
        return nil
    }
}

/// Tappable capsule "🎧 AirPods Pro ▾" that opens the iOS audio output chooser (AirPods / glasses / iPhone).
struct AudioOutputRouteButton: View {
    @ObservedObject var monitor: AudioOutputRouteMonitor
    var tint: Color = .accentColor
    var background: Color = Color(.secondarySystemFill)
    var maxNameWidth: CGFloat = 120

    @State private var pickerTrigger = 0

    var body: some View {
        Button {
            monitor.refresh()
            pickerTrigger += 1
        } label: {
            HStack(spacing: 5) {
                Image(systemName: monitor.symbol)
                    .font(.system(size: 14, weight: .semibold))
                Text(monitor.outputName)
                    .font(.caption.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .frame(maxWidth: maxNameWidth)
                    .layoutPriority(1)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.system(size: 9, weight: .bold))
                    .opacity(0.7)
            }
            .foregroundStyle(tint)
            .padding(.horizontal, 11)
            .frame(minHeight: 36)
            .background(background, in: Capsule())
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .background(
            AudioRoutePickerHost(trigger: pickerTrigger)
                .frame(width: 1, height: 1)
                .allowsHitTesting(false)
        )
        .accessibilityLabel("聲音輸出：\(monitor.outputName)，點兩下切換")
        .onAppear { monitor.refresh() }
    }
}

// MARK: - 4. Split-Screen Simultaneous Interpretation View (Light Default + 1-Tap Cinema Dark Mode)

struct SimultaneousInterpreterSheetView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        SimultaneousInterpreterContent(
            vm: vm,
            interpreter: vm.interpreter,
            liveTranslate: vm.liveTranslate,
            appleLocal: vm.appleLocal
        )
    }
}

private struct SimultaneousInterpreterContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var interpreter: LiveInterpreterEngine
    @ObservedObject var liveTranslate: GeminiLiveTranslateEngine
    @ObservedObject var appleLocal: AppleLocalInterpreter
    @AppStorage("bw1300.ios.interpreterDarkMode") private var darkMode = false
    @StateObject private var routeMonitor = AudioOutputRouteMonitor()

    private var isLiveMode: Bool {
        vm.interpreterEngineMode == .geminiLiveTranslate
    }

    private var isRunning: Bool {
        switch vm.interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.isRunning
        case .legacySpeech: return interpreter.isRunning
        case .appleLocal: return appleLocal.isRunning
        }
    }

    private var isStarting: Bool {
        switch vm.interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.isConnecting
        case .legacySpeech: return interpreter.isStarting
        case .appleLocal: return false
        }
    }

    private var isSpeaking: Bool {
        switch vm.interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.isModelSpeaking
        case .legacySpeech: return interpreter.isSpeaking
        case .appleLocal: return false
        }
    }

    private var activeStatusText: String {
        switch vm.interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.statusText
        case .legacySpeech: return interpreter.statusText
        case .appleLocal: return appleLocal.statusText
        }
    }

    private var activeLiveInput: String {
        switch vm.interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.liveInputTranscript
        case .legacySpeech: return interpreter.livePartialText
        case .appleLocal: return appleLocal.livePartialText
        }
    }

    private var activeLiveOutput: String {
        switch vm.interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.liveOutputTranscript
        case .legacySpeech: return ""
        case .appleLocal: return appleLocal.liveOutputText
        }
    }

    private var topBackground: Color {
        darkMode ? Color(red: 0.075, green: 0.08, blue: 0.095) : Color(.systemBackground)
    }

    private var bottomBackground: Color {
        darkMode ? Color(red: 0.19, green: 0.165, blue: 0.075) : Color(red: 0.975, green: 0.96, blue: 0.925)
    }

    private var primaryInk: Color {
        darkMode ? .white : Color(.label)
    }

    private var secondaryInk: Color {
        darkMode ? Color.white.opacity(0.68) : Color(.secondaryLabel)
    }

    private var mutedInk: Color {
        darkMode ? Color.white.opacity(0.42) : Color(.tertiaryLabel)
    }

    private var chipBackground: Color {
        darkMode ? Color.white.opacity(0.11) : Color(.secondarySystemFill)
    }

    private var accentColor: Color {
        darkMode ? Color(red: 0.89, green: 0.67, blue: 0.17) : Color.orange
    }

    private let quickPresets: [(label: String, source: InterpreterLanguage, target: InterpreterLanguage)] = [
        ("英 → 繁中", .english, .traditionalChinese),
        ("韓 → 繁中", .korean, .traditionalChinese),
        ("日 → 繁中", .japanese, .traditionalChinese),
        ("繁中 → 英", .traditionalChinese, .english)
    ]

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            audioControlStrip
            if !isLiveMode {
                quickPresetStrip
            }

            sourcePane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(topBackground)

            Rectangle()
                .fill(darkMode ? accentColor.opacity(0.65) : Color(.separator).opacity(0.45))
                .frame(height: darkMode ? 2 : 1)

            ZStack(alignment: .bottom) {
                translationPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(bottomBackground)

                floatingControlDeck
                    .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(topBackground.ignoresSafeArea())
        .preferredColorScheme(darkMode ? .dark : .light)
        .onAppear {
            routeMonitor.refresh()
            syncHeadsetModeFromRoute(restartIfChanged: false)
        }
        .onChange(of: isRunning) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
        }
        .onChange(of: routeMonitor.outputName) { _, _ in
            syncHeadsetModeFromRoute(restartIfChanged: true)
            vm.restartInterpreterAfterOutputRouteChange()
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            liveTranslate.stop(deactivateAudioSession: true, userInitiated: true)
            interpreter.stop(deactivateAudioSession: true)
        }
    }

    private func syncHeadsetModeFromRoute(restartIfChanged: Bool) {
        let inferred: InterpreterHeadsetMode
        if routeMonitor.isBuiltInSpeaker {
            // AirPods connected != current output. Before start (or while idle)
            // the route sits on the speaker; do not overwrite the saved mode.
            // Only follow a speaker route while actually running (manual pick
            // in the route picker, or headset disconnected mid-session).
            guard restartIfChanged, isRunning else { return }
            inferred = .speaker
        } else if routeMonitor.isAirPods {
            inferred = .airPods
        } else {
            inferred = .glasses
        }
        guard inferred != vm.interpreterHeadsetMode else { return }
        if restartIfChanged {
            vm.setInterpreterHeadsetMode(inferred)
        } else {
            vm.interpreterHeadsetMode = inferred
        }
    }

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            Button {
                vm.closeInterpreter()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .frame(width: 34, height: 34)
                    .background(chipBackground, in: Circle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            if isLiveMode {
                HStack(spacing: 6) {
                    HStack(spacing: 4) {
                        Image(systemName: "waveform")
                            .font(.caption2.bold())
                            .foregroundStyle(accentColor)
                        Text("自動")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(primaryInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(chipBackground, in: Capsule())

                    Image(systemName: "arrow.right")
                        .font(.caption2.weight(.bold))
                        .foregroundStyle(accentColor)

                    Menu {
                        ForEach(InterpreterLanguage.allCases) { lang in
                            Button {
                                vm.setInterpreterTarget(lang)
                            } label: {
                                if vm.interpreterTarget == lang {
                                    Label(lang.displayName, systemImage: "checkmark")
                                } else {
                                    Text(lang.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Text(vm.interpreterTarget.shortName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.bold())
                                .foregroundStyle(secondaryInk)
                        }
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(chipBackground, in: Capsule())
                    }
                }
            } else {
                HStack(spacing: 5) {
                    Menu {
                        ForEach(InterpreterLanguage.allCases) { lang in
                            Button {
                                vm.setInterpreterSource(lang)
                            } label: {
                                if vm.interpreterSource == lang {
                                    Label(lang.displayName, systemImage: "checkmark")
                                } else {
                                    Text(lang.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(vm.interpreterSource.shortName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.bold())
                                .foregroundStyle(secondaryInk)
                        }
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(chipBackground, in: Capsule())
                    }

                    Button {
                        vm.swapInterpreterLanguages()
                    } label: {
                        Image(systemName: "arrow.left.arrow.right")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(accentColor)
                            .frame(width: 30, height: 30)
                            .background(accentColor.opacity(0.14), in: Circle())
                    }
                    .buttonStyle(.plain)

                    Menu {
                        ForEach(InterpreterLanguage.allCases) { lang in
                            Button {
                                vm.setInterpreterTarget(lang)
                            } label: {
                                if vm.interpreterTarget == lang {
                                    Label(lang.displayName, systemImage: "checkmark")
                                } else {
                                    Text(lang.displayName)
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 3) {
                            Text(vm.interpreterTarget.shortName)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Image(systemName: "chevron.down")
                                .font(.caption2.bold())
                                .foregroundStyle(secondaryInk)
                        }
                        .foregroundStyle(primaryInk)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(chipBackground, in: Capsule())
                    }
                }
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    darkMode.toggle()
                }
            } label: {
                Image(systemName: darkMode ? "sun.max.fill" : "moon.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(accentColor)
                    .frame(width: 34, height: 34)
                    .background(chipBackground, in: Circle())
            }
            .buttonStyle(.plain)

            Menu {
                Section("翻譯引擎") {
                    ForEach(InterpreterEngineMode.allCases) { mode in
                        Button {
                            vm.setInterpreterEngineMode(mode)
                        } label: {
                            if vm.interpreterEngineMode == mode {
                                Label(mode.label, systemImage: "checkmark")
                            } else {
                                Text(mode.label)
                            }
                        }
                    }
                }

                if !isLiveMode {
                    Menu {
                        ForEach(InterpreterSpeechRate.allCases) { rate in
                            Button {
                                vm.interpreterSpeechRate = rate
                            } label: {
                                if vm.interpreterSpeechRate == rate {
                                    Label("語速：\(rate.label)", systemImage: "checkmark")
                                } else {
                                    Text(rate.label)
                                }
                            }
                        }
                    } label: {
                        Label("耳機語速（\(vm.interpreterSpeechRate.label)）", systemImage: "speedometer")
                    }

                    Button {
                        vm.toggleInterpreterMicMode()
                    } label: {
                        Label(
                            interpreter.usePhoneMicWithGlassesA2DP
                                ? "改用藍牙麥克風收音"
                                : "改用手機遠距收音＋耳機聽（推薦）",
                            systemImage: interpreter.usePhoneMicWithGlassesA2DP ? "mic" : "iphone.gen3"
                        )
                    }
                }

                Divider()

                Button {
                    Task { await vm.summarizeInterpreterWithGemini() }
                } label: {
                    Label("AI 整理這段重點", systemImage: "sparkles")
                }
                .disabled(vm.interpreterSegments.isEmpty || vm.isSummarizingInterpreter)

                Button {
                    vm.saveInterpreterToVoiceHistory()
                } label: {
                    Label("存入紀錄", systemImage: "tray.and.arrow.down")
                }
                .disabled(vm.interpreterSegments.isEmpty)

                Button(role: .destructive) {
                    vm.clearInterpreterSegments()
                } label: {
                    Label("清除目前字幕", systemImage: "trash")
                }
                .disabled(vm.interpreterSegments.isEmpty)
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .frame(width: 34, height: 34)
                    .background(chipBackground, in: Circle())
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 8)
        .background(topBackground)
    }

    /// Clean, non-redundant single-row bar: Playback Output Picker (AirPods / Glasses / iPhone) + Single Voice Picker.
    private var audioControlStrip: some View {
        HStack(spacing: 10) {
            AudioOutputRouteButton(
                monitor: routeMonitor,
                tint: accentColor,
                background: chipBackground,
                maxNameWidth: 150
            )

            Spacer(minLength: 6)

            if isLiveMode {
                Menu {
                    ForEach(InterpreterVoiceStyle.allCases) { style in
                        Button {
                            vm.setInterpreterVoiceStyle(style)
                        } label: {
                            if vm.interpreterVoiceStyle == style {
                                Label(style.label, systemImage: "checkmark")
                            } else {
                                Text(style.label)
                            }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "person.wave.2.fill")
                            .font(.system(size: 12, weight: .semibold))
                        Text(vm.interpreterVoiceStyle.shortLabel)
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.down")
                            .font(.system(size: 9, weight: .bold))
                            .opacity(0.7)
                    }
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 12)
                    .frame(minHeight: 36)
                    .background(accentColor.opacity(0.14), in: Capsule())
                }
            }
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(topBackground)
    }

    private var quickPresetStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(quickPresets, id: \.label) { preset in
                    let isSelected = vm.interpreterSource == preset.source && vm.interpreterTarget == preset.target
                    Button {
                        vm.applyInterpreterPair(source: preset.source, target: preset.target)
                    } label: {
                        Text(preset.label)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isSelected ? Color.white : secondaryInk)
                            .lineLimit(1)
                            .padding(.horizontal, 11)
                            .padding(.vertical, 5)
                            .background(
                                isSelected ? accentColor : chipBackground,
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    vm.setInterpreterEngineMode(.geminiLiveTranslate)
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "bolt.fill")
                            .font(.system(size: 10))
                        Text("切回 Live 直譯")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(accentColor.opacity(0.14), in: Capsule())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 8)
        }
        .frame(maxWidth: .infinity)
        .background(topBackground)
    }

    private var sourcePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(isStarting ? Color.orange : (isRunning ? Color.green : Color.gray.opacity(0.45)))
                    .frame(width: 8, height: 8)
                Text(activeStatusText)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                Text(vm.interpreterEngineMode.shortLabel)
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(isLiveMode ? Color.green : accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background((isLiveMode ? Color.green : accentColor).opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if vm.interpreterSegments.isEmpty && activeLiveInput.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text(isLiveMode ? "原文（自動偵測英／日／韓等 70+ 語言）" : "原文（\(vm.interpreterSource.displayName)）")
                                    .font(.headline)
                                    .foregroundStyle(secondaryInk)
                                Text(
                                    isLiveMode
                                        ? "免連眼鏡也能用！點下方 ▶ 開始，手機朝向電視或說話者，Gemini Live 會即時直譯並透過上方選定的耳機（預設 AirPods）自然唸出中文。"
                                        : "點下方 ▶ 開始備援同聲傳譯。預設為手機遠距收音，翻譯從上方選定的耳機播放。"
                                )
                                .font(.subheadline)
                                .foregroundStyle(mutedInk)
                                .lineSpacing(4)
                            }
                            .padding(.top, 10)
                        } else {
                            ForEach(Array(vm.interpreterSegments.enumerated()), id: \.element.id) { idx, seg in
                                VStack(alignment: .leading, spacing: 8) {
                                    if idx > 0 {
                                        Divider().opacity(0.45)
                                    }
                                    Text(seg.sourceText)
                                        .font(.system(size: 16.5, weight: .regular))
                                        .foregroundStyle(primaryInk.opacity(0.85))
                                        .lineSpacing(4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .textSelection(.enabled)
                                }
                            }

                            if !activeLiveInput.isEmpty {
                                HStack(alignment: .top, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(accentColor)
                                        .frame(width: 3)
                                    Text(activeLiveInput)
                                        .font(.system(size: 17, weight: .medium))
                                        .foregroundStyle(accentColor)
                                        .lineSpacing(4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    accentColor.opacity(darkMode ? 0.14 : 0.08),
                                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                                )
                            }
                        }

                        Color.clear
                            .frame(height: 8)
                            .id("source-bottom")
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, 12)
                }
                .onChange(of: vm.interpreterSegments.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("source-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: activeLiveInput) { _, _ in
                    proxy.scrollTo("source-bottom", anchor: .bottom)
                }
            }
        }
    }

    private var translationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(vm.interpreterTarget.displayName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accentColor)
                    .lineLimit(1)

                if !isLiveMode {
                    Button {
                        vm.cycleInterpreterSpeechRate()
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "speedometer")
                                .font(.system(size: 10))
                            Text(vm.interpreterSpeechRate.label)
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(primaryInk.opacity(0.85))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(chipBackground, in: Capsule())
                    }
                    .buttonStyle(.plain)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: vm.interpreterMuted ? "speaker.slash.fill" : routeMonitor.symbol)
                            .font(.caption2)
                        Text(
                            vm.interpreterMuted
                                ? "已靜音"
                                : (isSpeaking ? "自然人聲播報中" : "\(routeMonitor.outputName) 待命")
                        )
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .minimumScaleFactor(0.85)
                    }
                    .foregroundStyle(vm.interpreterMuted ? mutedInk : accentColor)
                }

                Spacer(minLength: 6)

                if vm.interpreterSegments.contains(where: { !($0.translatedText?.isEmpty ?? true) }) {
                    Button {
                        Task { await vm.summarizeInterpreterWithGemini() }
                    } label: {
                        HStack(spacing: 4) {
                            if vm.isSummarizingInterpreter {
                                ProgressView()
                                    .tint(.white)
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text(vm.isSummarizingInterpreter ? "整理中..." : "AI 重點")
                                .font(.system(size: 11, weight: .bold))
                                .lineLimit(1)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(accentColor, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isSummarizingInterpreter)
                } else if !isLiveMode {
                    HStack(spacing: 4) {
                        Image(systemName: vm.interpreterMuted ? "speaker.slash.fill" : "headphones")
                            .font(.caption2)
                        Text(
                            vm.interpreterMuted
                                ? "已靜音"
                                : (isSpeaking ? "播報中..." : "耳機待命")
                        )
                        .font(.caption2.weight(.medium))
                        .lineLimit(1)
                    }
                    .foregroundStyle(vm.interpreterMuted ? mutedInk : accentColor)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)
            .padding(.bottom, 8)

            if let err = vm.interpreterError {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(.red)
                            .font(.caption)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(primaryInk)
                        Spacer(minLength: 0)
                    }
                    if vm.suggestLegacyInterpreterFallback && isLiveMode {
                        Button {
                            vm.setInterpreterEngineMode(.legacySpeech)
                            Task { await vm.startInterpreter() }
                        } label: {
                            Label("立即改用系統備援模式", systemImage: "arrow.triangle.2.circlepath")
                                .font(.caption.weight(.bold))
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .tint(accentColor)
                    }
                }
                .padding(10)
                .background(Color.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            if let notice = vm.interpreterSaveNotice {
                HStack(spacing: 6) {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                        .font(.caption)
                    Text(notice)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(primaryInk)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.14), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let summary = vm.interpreterSummary {
                            VStack(alignment: .leading, spacing: 8) {
                                Color.clear.frame(height: 1).id("summary-top")
                                    .onAppear { withAnimation { proxy.scrollTo("summary-top", anchor: .top) } }
                                HStack {
                                    Label("Gemini 重點摘要", systemImage: "sparkles")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(accentColor)
                                    Spacer()
                                    Button {
                                        vm.speakInterpreterSummary()
                                    } label: {
                                        Label("耳機朗讀", systemImage: "speaker.wave.2.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.white)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(accentColor, in: Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        vm.interpreterSummary = nil
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2.bold())
                                            .foregroundStyle(secondaryInk)
                                            .padding(6)
                                            .background(chipBackground, in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                }

                                Text(summary)
                                    .font(.subheadline)
                                    .foregroundStyle(primaryInk)
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                darkMode ? Color.black.opacity(0.32) : Color.white,
                                in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                            )
                        }

                        if vm.interpreterSegments.isEmpty && activeLiveOutput.isEmpty {
                            Text("譯文（\(vm.interpreterTarget.displayName)）會即時顯示在這裡並直接以自然語音播報；點任一句可單獨重播。")
                                .font(.subheadline)
                                .foregroundStyle(mutedInk)
                                .lineSpacing(4)
                                .padding(.top, 10)
                        } else {
                            ForEach(Array(vm.interpreterSegments.enumerated()), id: \.element.id) { idx, seg in
                                VStack(alignment: .leading, spacing: 10) {
                                    if idx > 0 {
                                        Divider().opacity(0.45)
                                    }
                                    if seg.isTranslating {
                                        HStack(spacing: 8) {
                                            ProgressView()
                                                .tint(accentColor)
                                                .controlSize(.small)
                                            Text("翻譯中...")
                                                .font(.subheadline)
                                                .foregroundStyle(accentColor)
                                        }
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                    } else if let translated = seg.translatedText {
                                        Button {
                                            vm.replayInterpreterSegment(seg)
                                        } label: {
                                            Text(translated)
                                                .font(.system(size: 19, weight: .medium))
                                                .foregroundStyle(primaryInk)
                                                .lineSpacing(5)
                                                .multilineTextAlignment(.leading)
                                                .frame(maxWidth: .infinity, alignment: .leading)
                                        }
                                        .buttonStyle(.plain)
                                    }
                                }
                            }

                            if !activeLiveOutput.isEmpty {
                                HStack(alignment: .top, spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2)
                                        .fill(accentColor)
                                        .frame(width: 3)
                                    Text(activeLiveOutput)
                                        .font(.system(size: 19.5, weight: .semibold))
                                        .foregroundStyle(darkMode ? accentColor : Color(red: 0.78, green: 0.36, blue: 0.02))
                                        .lineSpacing(5)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .background(
                                    darkMode ? Color.black.opacity(0.28) : Color.white.opacity(0.85),
                                    in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                                )
                                .overlay(
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .stroke(accentColor.opacity(0.28), lineWidth: 1)
                                )
                            }
                        }

                        Color.clear
                            .frame(height: 104)
                            .id("target-bottom")
                    }
                    .padding(.horizontal, 16)
                }
                .onChange(of: vm.interpreterSegments.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("target-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: vm.interpreterSegments.last?.translatedText) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("target-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: activeLiveOutput) { _, _ in
                    proxy.scrollTo("target-bottom", anchor: .bottom)
                }
            }
        }
    }

    private var floatingControlDeck: some View {
        HStack(spacing: 30) {
            Button {
                vm.toggleInterpreterMute()
            } label: {
                Image(systemName: vm.interpreterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(vm.interpreterMuted ? Color.red : primaryInk)
                    .frame(width: 52, height: 52)
                    .background(darkMode ? Color.black.opacity(0.45) : Color.white, in: Circle())
                    .shadow(color: Color.black.opacity(darkMode ? 0.25 : 0.10), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(.plain)

            Button {
                Task { await vm.toggleInterpreter() }
            } label: {
                ZStack {
                    if isRunning && isLiveMode {
                        Circle()
                            .stroke(accentColor.opacity(0.35), lineWidth: 4)
                            .frame(
                                width: 78 + CGFloat(min(1, liveTranslate.micLevel)) * 18,
                                height: 78 + CGFloat(min(1, liveTranslate.micLevel)) * 18
                            )
                            .animation(.easeOut(duration: 0.12), value: liveTranslate.micLevel)
                    }
                    Circle()
                        .fill(isStarting ? accentColor.opacity(0.6) : accentColor)
                        .frame(width: 74, height: 74)
                        .shadow(color: accentColor.opacity(0.35), radius: 10, x: 0, y: 4)
                    if isStarting {
                        ProgressView()
                            .tint(.white)
                            .scaleEffect(1.2)
                    } else {
                        Image(systemName: isRunning ? "pause.fill" : "play.fill")
                            .font(.system(size: 28, weight: .bold))
                            .foregroundStyle(.white)
                            .offset(x: isRunning ? 0 : 2)
                    }
                }
            }
            .buttonStyle(.plain)
            .disabled(isStarting)

            Button {
                vm.saveInterpreterToVoiceHistory()
            } label: {
                Image(systemName: vm.interpreterSaveNotice != nil ? "checkmark" : "tray.and.arrow.down.fill")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(
                        vm.interpreterSegments.isEmpty
                            ? mutedInk
                            : (vm.interpreterSaveNotice != nil ? Color.green : primaryInk)
                    )
                    .frame(width: 52, height: 52)
                    .background(darkMode ? Color.black.opacity(0.45) : Color.white, in: Circle())
                    .shadow(color: Color.black.opacity(darkMode ? 0.25 : 0.10), radius: 8, x: 0, y: 3)
            }
            .buttonStyle(.plain)
            .disabled(vm.interpreterSegments.isEmpty)
        }
        .padding(.horizontal, 24)
    }
}

// MARK: - 5. VIVEE Pocket AI Companion Tab (Seasonal Scenic 3D EVE + Headwear + Edge-Peek + Proactive Chat)

struct VIVEEPetTabView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        VIVEEPetTabContent(vm: vm, voice: vm.voice, liveVoice: vm.liveVoice, ble: vm.ble, explorer: vm.explorer)
    }
}

private struct VIVEEPetTabContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var voice: VoiceAssistantService
    @ObservedObject var liveVoice: GeminiLiveVoiceEngine
    @ObservedObject var ble: GlassesBLEManager
    @ObservedObject var explorer: ExplorerLocationManager

    @State private var inputText = ""
    @State private var continuousCallLoop = false
    @State private var showMemorySheet = false
    @State private var showVIVEEPhoneCamera = false
    @State private var heartFloatActive = false
    @State private var interactionToken = 0
    @State private var showStageHint = true
    @State private var roamOffset: CGSize = .zero
    @State private var roamBubble: String? = nil
    @State private var javisBreathe = false

    private var auraColor: Color {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return Color(red: 0.95, green: 0.62, blue: 0.14)
        case .auroraCyan: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .nebulaViolet: return Color(red: 0.54, green: 0.42, blue: 0.98)
        case .sakuraPink: return Color(red: 0.96, green: 0.44, blue: 0.68)
        case .javisBlue: return Color(red: 0.16, green: 0.42, blue: 0.96)
        }
    }

    private var auraUIColor: UIColor {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return UIColor(red: 0.96, green: 0.64, blue: 0.15, alpha: 1.0)
        case .auroraCyan: return UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        case .nebulaViolet: return UIColor(red: 0.54, green: 0.42, blue: 0.98, alpha: 1.0)
        case .sakuraPink: return UIColor(red: 0.96, green: 0.44, blue: 0.68, alpha: 1.0)
        case .javisBlue: return UIColor(red: 0.16, green: 0.42, blue: 0.96, alpha: 1.0)
        }
    }

    private var effectiveMood: VIVEEMood {
        if liveVoice.isModelSpeaking { return .speak }
        if liveVoice.isConnecting { return .think }
        if liveVoice.isConnected { return .listen }
        if vm.isVIVEELiveActive {
            if liveVoice.isConnecting { return .think }
            if liveVoice.isModelSpeaking { return .speak }
            if liveVoice.isConnected { return .listen }
        }
        if voice.isListening { return .listen }
        if vm.isVIVEETalking && vm.viveeMood == .think { return .think }
        if voice.isSpeaking { return .speak }
        return vm.viveeMood
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                if !liveVoice.isConnected && !liveVoice.isConnecting {
                    companionModeBar
                        .frame(maxWidth: 680)
                        .padding(.horizontal, 16)
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                }

                if vm.petSubMode == .explorer {
                    ExplorerMapContent(vm: vm, explorer: explorer, voice: voice, isEmbedded: true)
                } else {
                    VStack(spacing: 10) {
                            pet3DStageCard
                            VoiceGeminiSheetView()
                                .environmentObject(vm)
                                .frame(maxHeight: .infinity)
                                .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))

                            if let err = vm.viveeError {
                                HStack(alignment: .top, spacing: 8) {
                                    Image(systemName: "exclamationmark.circle.fill")
                                        .foregroundStyle(.red)
                                        .font(.caption)
                                    Text(err)
                                        .font(.caption)
                                        .foregroundStyle(.red)
                                    Spacer(minLength: 0)
                                }
                                .padding(10)
                                .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            }

                    }
                    .frame(maxWidth: 680)
                    .frame(maxWidth: .infinity)
                    .padding(.horizontal, 16)
                    .padding(.top, 2)
                    .padding(.bottom, 12)

                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showMemorySheet) {
                VIVEEMemorySheet(vm: vm, auraColor: auraColor)
            }
            .fullScreenCover(isPresented: $showVIVEEPhoneCamera) {
                QuickCameraPicker { jpegData in
                    Task { await vm.lookThroughPhoneCameraWithVIVEE(jpegData) }
                }
                .ignoresSafeArea()
            }
            .onAppear {
                wireVIVEEVoiceCallbacks()
                interactionToken += 1
            }
            .task {
                guard showStageHint else { return }
                try? await Task.sleep(nanoseconds: 3_200_000_000)
                guard !Task.isCancelled else { return }
                withAnimation(.easeOut(duration: 0.45)) {
                    showStageHint = false
                }
            }
            .onDisappear {
                continuousCallLoop = false
                voice.onAutoCommitTranscript = nil
                voice.onFinishSpeaking = nil
                voice.resetAudioRoute()
                if vm.isVIVEELiveActive {
                    vm.stopVIVEELiveVoice()
                }
            }
            .onChange(of: vm.viveeHeartBurstID) { _, _ in
                triggerHeartBurst()
            }
            .onChange(of: liveVoice.liveModelTranscript) { _, text in
                guard vm.isVIVEELiveActive, !text.isEmpty else { return }
                vm.viveeBubble = text
            }
            .onChange(of: liveVoice.isConnected) { _, connected in
                if vm.isVIVEELiveActive && connected && vm.viveeBubble.hasPrefix("連線中") {
                    vm.viveeBubble = "我在聽，直接說話就可以，說到一半也可以插話打斷我。"
                }
            }
            .onChange(of: liveVoice.lastErrorMessage) { _, err in
                if vm.isVIVEELiveActive, let err {
                    vm.viveeError = err
                }
            }
            // Proactive companion loop: when idle on the Pet tab, VIVEE naturally comes up with fresh topics!
            .task(id: interactionToken) {
                try? await Task.sleep(nanoseconds: 28_000_000_000)
                guard !Task.isCancelled,
                      vm.selectedTab == .pet,
                      vm.petSubMode == .companion,
                      !vm.isVIVEETalking,
                      !voice.isListening,
                      !voice.isSpeaking else { return }
                await vm.generateProactiveVIVEETopic(speakResult: false)
            }
        }
    }

    // Top Dual-Mode Pill Switcher: Companion ⇄ Explorer Map
    private var companionModeBar: some View {
        HStack(spacing: 4) {
            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    vm.petSubMode = .companion
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: "face.smiling.inverse")
                        .font(.caption.weight(.semibold))
                    Text("陪伴")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(vm.petSubMode == .companion ? Color.primary : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    vm.petSubMode == .companion ? Color(.secondarySystemGroupedBackground) : Color.clear,
                    in: Capsule()
                )
                .shadow(color: vm.petSubMode == .companion ? Color.black.opacity(0.06) : .clear, radius: 4, y: 1)
            }
            .buttonStyle(.plain)

            Button {
                withAnimation(.easeInOut(duration: 0.2)) {
                    vm.petSubMode = .explorer
                }
                explorer.requestLocationAccess()
            } label: {
                HStack(spacing: 5) {
                    if explorer.trackingState == .recording {
                        Circle()
                            .fill(Color.orange)
                            .frame(width: 7, height: 7)
                    } else {
                        Image(systemName: "map.fill")
                            .font(.caption.weight(.semibold))
                    }
                    Text("探索地圖")
                        .font(.subheadline.weight(.bold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(vm.petSubMode == .explorer ? Color.teal : Color.secondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .background(
                    vm.petSubMode == .explorer ? Color(.secondarySystemGroupedBackground) : Color.clear,
                    in: Capsule()
                )
                .shadow(color: vm.petSubMode == .explorer ? Color.black.opacity(0.06) : .clear, radius: 4, y: 1)
            }
            .buttonStyle(.plain)
        }
        .padding(3)
        .background(Color(.tertiarySystemFill), in: Capsule())
    }

    // Compact single-row persona + blind box + continuous call toggle (zero wrapping at Large Dynamic Type)
    private var personaHeaderRow: some View {
        HStack(spacing: 8) {
            Menu {
                ForEach(VIVEEPersona.allCases) { persona in
                    Button {
                        interactionToken += 1
                        vm.selectVIVEEPersona(persona, announceAsBlindBox: false, speakGreeting: false)
                    } label: {
                        if vm.viveeState.persona == persona {
                            Label(persona.name, systemImage: "checkmark")
                        } else {
                            Label(persona.name, systemImage: persona.badgeIcon)
                        }
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Image(systemName: vm.viveeState.persona.badgeIcon)
                        .font(.caption.bold())
                        .foregroundStyle(auraColor)
                    Text(vm.viveeState.persona.name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                    Image(systemName: "chevron.down")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 6)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            }

            Spacer(minLength: 4)

            .buttonStyle(.plain)

        }
    }

    private func toggleContinuousCallLoop() {
        interactionToken += 1
        continuousCallLoop = false
        Task { await vm.toggleVIVEELiveVoice() }
    }

    // Rich Seasonal Scenic 3D Stage Card (deep contrast so pearl-white 3D EVE pops!)
    private var pet3DStageCard: some View {
        ZStack {
            // Animated Seasonal Scenic Backdrop (Christmas tree + falling snow in Dec, Sakura in Spring, etc.)
            VIVEESeasonalBackdropView(season: vm.viveeState.activeSeason)


            // True 3D SceneKit EVE with seasonal 3D headwear + 360° rotation + edge-peek + CoreMotion gyro/shake/pet
            VIVEESceneKit3DView(
                mood: effectiveMood,
                accentUIColor: auraUIColor,
                accessory: vm.viveeState.activeAccessory,
                isBusy: vm.isVIVEETalking || voice.isListening || voice.isSpeaking || vm.isVIVEELiveActive,
                motionEnabled: vm.viveeState.isMotionInteractionEnabled,
                airPodsMotionEnabled: vm.viveeState.isAirPodsMotionEnabled,
                onTapPet: {
                    interactionToken += 1
                    if showStageHint {
                        withAnimation(.easeOut(duration: 0.25)) { showStageHint = false }
                    }
                    Task { await vm.toggleGeminiLiveVoice() }
                },
                onGentlePet: {
                    interactionToken += 1
                    if showStageHint {
                        withAnimation(.easeOut(duration: 0.25)) { showStageHint = false }
                    }
                    vm.gentlePetVIVEE()
                },
                onSpinDizzy: {
                    interactionToken += 1
                    if showStageHint {
                        withAnimation(.easeOut(duration: 0.25)) { showStageHint = false }
                    }
                    vm.makeVIVEEDizzy()
                },
                onShakeDevice: { fromAirPods in
                    interactionToken += 1
                    if showStageHint {
                        withAnimation(.easeOut(duration: 0.25)) { showStageHint = false }
                    }
                    vm.shakeVIVEEBox(fromAirPods: fromAirPods)
                },
                onPeekOut: {
                    vm.handleVIVEEPeekOut()
                }
            )
            .frame(width: 560, height: 560)
            .offset(roamOffset)

            if let roamBubble {
                Text(roamBubble)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(.ultraThinMaterial, in: Capsule())
                    .offset(x: roamOffset.width, y: roamOffset.height - 150)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                    .allowsHitTesting(false)
            }

            // Top overlay: Affinity pill (left) + Season & 3D Headwear Wardrobe menu (right)
            VStack {
                HStack(spacing: 8) {
                    HStack(spacing: 6) {
                        Text("Lv.\(vm.viveeState.level)")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.white)
                            .fixedSize(horizontal: true, vertical: false)
                        GeometryReader { geo in
                            ZStack(alignment: .leading) {
                                Capsule().fill(Color.white.opacity(0.24))
                                Capsule()
                                    .fill(auraColor)
                                    .frame(width: max(5, geo.size.width * CGFloat(vm.viveeState.levelProgress)))
                            }
                        }
                        .frame(width: 40, height: 5)
                        Text("\(vm.viveeState.affinity)")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Color.black.opacity(0.32), in: Capsule())

                    Button {
                        showMemorySheet = true
                    } label: {
                        HStack(spacing: 3) {
                            Image(systemName: "brain.head.profile")
                                .font(.caption.weight(.semibold))
                            if !vm.viveeState.memories.isEmpty {
                                Text("\(vm.viveeState.memories.count)")
                                    .font(.caption2.weight(.bold))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.32), in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("記憶")

                    Spacer()

                    Menu {
                        Section("季節場景") {
                            ForEach(VIVEESeason.allCases) { s in
                                Button {
                                    vm.viveeState.seasonSetting = s
                                } label: {
                                    if vm.viveeState.seasonSetting == s {
                                        Label(s.label, systemImage: "checkmark")
                                    } else {
                                        Label(s.label, systemImage: s.systemImage)
                                    }
                                }
                            }
                        }
                        Section("頭飾裝扮") {
                            ForEach(VIVEEAccessory.allCases) { acc in
                                Button {
                                    vm.viveeState.accessorySetting = acc
                                } label: {
                                    if vm.viveeState.accessorySetting == acc {
                                        Label(acc.label, systemImage: "checkmark")
                                    } else {
                                        Text(acc.label)
                                    }
                                }
                            }
                        }
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: vm.viveeState.activeSeason.systemImage)
                                .font(.caption2.bold())
                            Text("裝扮")
                                .font(.caption2.weight(.semibold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.black.opacity(0.34), in: Capsule())
                    }
                }
                .padding(.horizontal, 12)
                .padding(.top, 10)

                Spacer()

                HStack {
                    if showStageHint {
                        Text("拖曳旋轉 · 輕點互動")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(.white.opacity(0.84))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(Color.black.opacity(0.28), in: Capsule())
                            .transition(.opacity)
                            .allowsHitTesting(false)
                    }

                    Spacer()

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            vm.petSubMode = .explorer
                        }
                        explorer.requestLocationAccess()
                    } label: {
                        HStack(spacing: 5) {
                            if explorer.trackingState == .recording {
                                Circle().fill(Color.orange).frame(width: 7, height: 7)
                                Text(String(format: "探索中 %.2f km", explorer.activeDistanceMeters / 1000.0))
                                    .font(.caption2.weight(.bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                            } else {
                                Image(systemName: "map.fill")
                                    .font(.caption2.weight(.bold))
                                Text("帶我探索")
                                    .font(.caption2.weight(.bold))
                                    .lineLimit(1)
                                    .fixedSize(horizontal: true, vertical: false)
                                Image(systemName: "arrow.right")
                                    .font(.system(size: 9, weight: .bold))
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(
                            explorer.trackingState == .recording ? Color.orange.opacity(0.85) : Color.black.opacity(0.38),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)
                }
                .padding(.horizontal, 12)
                .padding(.bottom, 10)
            }

            if heartFloatActive {
                HStack(spacing: 18) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(.pink)
                        .offset(y: -70)
                    Image(systemName: "heart.fill")
                        .font(.system(size: 14))
                        .foregroundStyle(auraColor)
                        .offset(y: -66)
                }
                .transition(.asymmetric(
                    insertion: .scale(scale: 0.6).combined(with: .opacity),
                    removal: .offset(y: -24).combined(with: .opacity)
                ))
                .allowsHitTesting(false)
            }
        }
        .frame(maxWidth: .infinity)
        .frame(height: (liveVoice.isConnected || liveVoice.isConnecting) ? 560 : 960)
        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
        .shadow(color: Color.black.opacity(0.10), radius: 10, x: 0, y: 5)
        .task { await roamLoop() }
    }

    // EVE 漂移: 大部分慢慢飄, 偶爾衝刺, 偶爾冒一句泡泡; 對話時回中央
    private func roamLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: UInt64.random(in: 4_000_000_000...7_000_000_000))
            if Task.isCancelled { return }
            if liveVoice.isConnected || liveVoice.isConnecting {
                withAnimation(.easeInOut(duration: 1.2)) { roamOffset = .zero; roamBubble = nil }
                continue
            }
            let dash = Int.random(in: 1...4) == 1
            let target = CGSize(width: CGFloat.random(in: -170...170),
                                height: CGFloat.random(in: -190...190))
            withAnimation(dash ? .spring(response: 0.75, dampingFraction: 0.62)
                               : .easeInOut(duration: Double.random(in: 3.5...5.5))) {
                roamOffset = target
            }
            if Int.random(in: 1...3) == 1, let line = vm.viveeState.persona.idleLines.randomElement() {
                try? await Task.sleep(nanoseconds: 900_000_000)
                withAnimation(.easeOut(duration: 0.35)) { roamBubble = line }
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                withAnimation(.easeIn(duration: 0.4)) { roamBubble = nil }
            }
        }
    }

    private var speechBubbleCard: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .top, spacing: 10) {
                Text(vm.isVIVEELiveActive && !liveVoice.liveModelTranscript.isEmpty
                     ? liveVoice.liveModelTranscript
                     : vm.viveeBubble)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
                    .lineSpacing(2.5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .textSelection(.enabled)

                Button {
                    if voice.isSpeaking {
                        voice.stopSpeaking()
                    } else {
                        vm.speakVIVEEBubble()
                    }
                } label: {
                    Image(systemName: voice.isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.caption.bold())
                        .foregroundStyle(voice.isSpeaking ? Color.red : auraColor)
                        .frame(width: 30, height: 30)
                        .background(auraColor.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }

            HStack(spacing: 8) {
                if vm.isVIVEELiveActive {
                    Circle().fill(liveVoice.isModelSpeaking ? auraColor : Color.green).frame(width: 7, height: 7)
                    Text(liveVoice.isConnecting ? "連線中..."
                         : (liveVoice.liveUserTranscript.isEmpty ? "先生，請說。" : liveVoice.liveUserTranscript))
                        .font(.caption)
                        .foregroundStyle(auraColor)
                        .lineLimit(1)
                } else if voice.isListening {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(voice.liveTranscript.isEmpty ? "正在聆聽..." : voice.liveTranscript)
                        .font(.caption)
                        .foregroundStyle(auraColor)
                        .lineLimit(1)
                } else {
                    Text(continuousCallLoop ? "口袋連聊進行中" : "主動陪聊中")
                        .font(.caption2)
                        .foregroundStyle(continuousCallLoop ? Color.green : Color(.tertiaryLabel))
                }

                Spacer()

                Button {
                    interactionToken += 1
                    Task { await vm.generateProactiveVIVEETopic(speakResult: true) }
                } label: {
                    HStack(spacing: 4) {
                        if vm.isVIVEETalking {
                            ProgressView()
                                .controlSize(.mini)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.caption2.bold())
                        }
                        Text("想個話題")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .foregroundStyle(auraColor)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 4)
                    .background(auraColor.opacity(0.12), in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(vm.isVIVEETalking || voice.isListening)
            }
        }
        .padding(12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var visionLinkageStrip: some View {
        Toggle(isOn: $vm.viveeState.usePersonaForGlassesVision) {
            VStack(alignment: .leading, spacing: 2) {
                Text("眼鏡拍照套用夥伴語氣")
                    .font(.subheadline.weight(.medium))
                Text("按右鏡腳時用「\(vm.viveeState.persona.name)」回應")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var recentVIVEEHistoryStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本次對話")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button("清除") {
                    vm.clearVIVEEChat()
                }
                .font(.caption)
            }

            ForEach(Array(vm.viveeChatHistory.suffix(4))) { turn in
                HStack {
                    if turn.role == .user { Spacer(minLength: 32) }
                    Text(turn.text)
                        .font(.caption)
                        .foregroundStyle(turn.role == .user ? Color.white : Color.primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            turn.role == .user ? auraColor : Color(.tertiarySystemGroupedBackground),
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
                        )
                    if turn.role == .model { Spacer(minLength: 32) }
                }
            }
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    // Airy single-row composer dock (Glasses cam + Phone cam + TextField + Voice/Send — frees ~60pt!)
    private var viveeControlDock: some View {
        let hasTypedText = !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty

        return HStack(spacing: 8) {
            if !ProcessInfo.processInfo.isiOSAppOnMac {
            Button {
                interactionToken += 1
                Task { await vm.lookThroughGlassesWithVIVEE() }
            } label: {
                Group {
                    if vm.isCapturingBLEPhoto {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Image(systemName: "eyeglasses")
                            .font(.subheadline.weight(.semibold))
                    }
                }
                .foregroundStyle(.primary)
                .frame(width: 38, height: 38)
                .background(Color(.tertiarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("眼鏡拍照")
            .disabled(vm.isVIVEETalking || vm.isCapturingBLEPhoto)

            Button {
                interactionToken += 1
                showVIVEEPhoneCamera = true
            } label: {
                Image(systemName: "camera.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .frame(width: 38, height: 38)
                    .background(Color(.tertiarySystemGroupedBackground), in: Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("手機拍照")
            .disabled(vm.isVIVEETalking || vm.isCapturingBLEPhoto)
            }
            Text(vm.isVIVEELiveActive
                 ? (liveVoice.isConnecting ? "連線中..." : "語音聊進行中，先生請說。")
                 : "按右邊麥克風開始語音聊")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .padding(.horizontal, 13)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.tertiarySystemGroupedBackground), in: Capsule())

            Button {
                interactionToken += 1
                toggleVIVEEVoice()
            } label: {
                Image(systemName: vm.isVIVEELiveActive ? "stop.fill" : "mic.fill")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.white)
                    .frame(minWidth: 52, minHeight: 38)
                    .background(vm.isVIVEELiveActive ? Color.red : auraColor, in: Capsule())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(vm.isVIVEELiveActive ? "結束語音聊" : "開始語音聊")
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
    }

    private func triggerHeartBurst() {
        withAnimation(.spring(duration: 0.3)) {
            heartFloatActive = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 900_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.35)) {
                heartFloatActive = false
            }
        }
    }

    private func wireVIVEEVoiceCallbacks() {
        voice.onAutoCommitTranscript = { spoken in
            interactionToken += 1
            Task {
                await vm.askVIVEE(spoken)
            }
        }
        voice.onFinishSpeaking = {
            if vm.viveeMood == .speak {
                vm.viveeMood = .normal
            }
            interactionToken += 1
            guard continuousCallLoop, !vm.isVIVEETalking else { return }
            Task {
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled, continuousCallLoop, !voice.isListening, !voice.isSpeaking, !vm.isVIVEETalking else { return }
                try? await voice.startListening(autoSendOnSilence: true)
            }
        }
    }

    private func toggleVIVEEVoice() {
        // Javis merged: mic button toggles in-place Live voice (Charon),
        // no more STT -> text -> TTS round trip.
        if vm.isVIVEELiveActive {
            vm.stopVIVEELiveVoice()
        } else {
            Task { await vm.startVIVEELiveVoice() }
        }
    }

    private func sendTypedToVIVEE() {
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputText = ""
        interactionToken += 1
        if vm.isVIVEELiveActive {
            liveVoice.sendText(q)
        } else {
            Task { await vm.askVIVEE(q) }
        }
    }
}

// MARK: - Animated Seasonal Scenic Backdrop (Christmas Tree & Snow, Sakura, Summer Stars, Autumn Maple, Winter Aurora)

private struct VIVEESeasonalBackdropView: View {
    let season: VIVEESeason

    private var skyColors: [Color] {
        switch season.resolved() {
        case .christmas:
            return [
                Color(red: 0.06, green: 0.12, blue: 0.22),
                Color(red: 0.11, green: 0.21, blue: 0.33),
                Color(red: 0.15, green: 0.27, blue: 0.34)
            ]
        case .spring:
            return [
                Color(red: 0.19, green: 0.15, blue: 0.27),
                Color(red: 0.33, green: 0.22, blue: 0.37),
                Color(red: 0.48, green: 0.31, blue: 0.43)
            ]
        case .summer:
            return [
                Color(red: 0.05, green: 0.13, blue: 0.26),
                Color(red: 0.09, green: 0.25, blue: 0.41),
                Color(red: 0.12, green: 0.37, blue: 0.49)
            ]
        case .autumn:
            return [
                Color(red: 0.18, green: 0.11, blue: 0.10),
                Color(red: 0.34, green: 0.18, blue: 0.14),
                Color(red: 0.50, green: 0.28, blue: 0.18)
            ]
        case .winter, .auto:
            return [
                Color(red: 0.07, green: 0.14, blue: 0.25),
                Color(red: 0.12, green: 0.24, blue: 0.39),
                Color(red: 0.18, green: 0.34, blue: 0.48)
            ]
        }
    }

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 24.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            ZStack {
                LinearGradient(colors: skyColors, startPoint: .top, endPoint: .bottom)

                Canvas { context, size in
                    drawSeasonalScene(context: &context, size: size, t: t)
                    drawDataStreams(context: &context, size: size, t: t)
                }
            }
        }
    }

    private func drawDataStreams(context: inout GraphicsContext, size: CGSize, t: Double) {
        let columns = 18
        for i in 0..<columns {
            // 每條流固定位置與速度，用序號推導，不用亂數才不會閃爍
            let seed = Double(i) * 37.7
            let x = size.width * (Double(i) + 0.5) / Double(columns)
                + sin(seed) * 6
            let speed = 40 + (seed.truncatingRemainder(dividingBy: 50))
            let spacing = 90 + (seed.truncatingRemainder(dividingBy: 70))
            let offset = (t * speed + seed * 13).truncatingRemainder(dividingBy: spacing)
            var y = -spacing + offset
            while y < size.height + spacing {
                let fade = 0.25 + 0.55 * (0.5 + 0.5 * sin(t * 1.6 + seed + y * 0.01))
                // 尾跡
                var trail = Path()
                trail.move(to: CGPoint(x: x, y: y - 46))
                trail.addLine(to: CGPoint(x: x, y: y))
                context.stroke(trail, with: .color(Color.cyan.opacity(fade * 0.35)), lineWidth: 1)
                // 光點
                let r: CGFloat = 1.6
                context.fill(
                    Path(ellipseIn: CGRect(x: x - r, y: y - r, width: r * 2, height: r * 2)),
                    with: .color(Color.cyan.opacity(fade))
                )
                y += spacing
            }
        }
    }

    private func drawSeasonalScene(context: inout GraphicsContext, size: CGSize, t: Double) {
        let resolved = season.resolved()

        // Soft glowing bokeh orbs for depth behind EVE
        for i in 0..<7 {
            let fx = CGFloat((i * 37 + 13) % 100) / 100.0
            let fy = CGFloat((i * 29 + 17) % 68) / 100.0
            let radius = CGFloat(14 + (i % 3) * 10)
            let pulse = 0.06 + 0.04 * sin(t * 1.4 + Double(i))
            let color: Color = resolved == .christmas
                ? (i % 2 == 0 ? Color.yellow : Color.orange)
                : (resolved == .spring ? Color.pink : Color.cyan)
            let rect = CGRect(x: size.width * fx - radius, y: size.height * fy - radius, width: radius * 2, height: radius * 2)
            context.fill(Path(ellipseIn: rect), with: .color(color.opacity(pulse)))
        }

        // Christmas-specific decorative trees, glowing star, ornaments & snowy hills
        if resolved == .christmas {
            // Soft snowy ground hills
            var hill = Path()
            hill.move(to: CGPoint(x: 0, y: size.height))
            hill.addLine(to: CGPoint(x: 0, y: size.height * 0.86))
            hill.addQuadCurve(
                to: CGPoint(x: size.width, y: size.height * 0.84),
                control: CGPoint(x: size.width * 0.45, y: size.height * 0.76)
            )
            hill.addLine(to: CGPoint(x: size.width, y: size.height))
            hill.closeSubpath()
            context.fill(hill, with: .color(Color.white.opacity(0.14)))

            // Right-side decorated Christmas tree
            drawChristmasTree(context: &context, baseX: size.width * 0.84, baseY: size.height * 0.88, scale: 1.0, t: t)
            // Smaller background pine tree on the left
            drawChristmasTree(context: &context, baseX: size.width * 0.14, baseY: size.height * 0.87, scale: 0.68, t: t + 1.2)
        } else if resolved == .winter {
            // Soft aurora ribbon wave
            var wave = Path()
            wave.move(to: CGPoint(x: 0, y: size.height * 0.28))
            wave.addCurve(
                to: CGPoint(x: size.width, y: size.height * 0.22),
                control1: CGPoint(x: size.width * 0.35, y: size.height * (0.14 + 0.05 * sin(t * 0.8))),
                control2: CGPoint(x: size.width * 0.68, y: size.height * (0.36 + 0.05 * cos(t * 0.8)))
            )
            context.stroke(wave, with: .color(Color.teal.opacity(0.22)), style: StrokeStyle(lineWidth: 28, lineCap: .round))
        }

        // Seasonal falling / floating particles
        let count = 26
        for i in 0..<count {
            let seed = Double(i)
            let speed = 14.0 + Double(i % 5) * 6.0
            let startX = Double((i * 53 + 11) % 100) / 100.0 * Double(size.width)
            let startY = Double((i * 41 + 7) % 100) / 100.0 * Double(size.height)

            switch resolved {
            case .christmas, .winter, .auto:
                let y = (startY + t * speed).truncatingRemainder(dividingBy: Double(size.height + 16)) - 8
                let x = startX + sin(t * 1.3 + seed) * 14.0
                let r = CGFloat(1.8 + Double(i % 4) * 0.9)
                let alpha = 0.45 + 0.40 * sin(t * 2.0 + seed)
                context.fill(
                    Path(ellipseIn: CGRect(x: x - Double(r), y: y - Double(r), width: Double(r * 2), height: Double(r * 2))),
                    with: .color(Color.white.opacity(alpha))
                )

            case .spring:
                let y = (startY + t * (speed * 0.85)).truncatingRemainder(dividingBy: Double(size.height + 18)) - 9
                let x = (startX + t * 10.0 + sin(t * 1.8 + seed) * 18.0).truncatingRemainder(dividingBy: Double(size.width + 20)) - 10
                let w: CGFloat = CGFloat(6 + (i % 3) * 2)
                let h: CGFloat = w * 0.58
                context.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: Double(w), height: Double(h))),
                    with: .color(Color(red: 1.0, green: 0.72, blue: 0.82).opacity(0.68))
                )

            case .summer:
                let twinkle = 0.25 + 0.70 * abs(sin(t * (1.2 + Double(i % 3) * 0.5) + seed))
                let x = startX + sin(t * 0.6 + seed) * 6.0
                let y = startY * 0.78 + cos(t * 0.7 + seed) * 6.0
                let r = CGFloat(1.4 + Double(i % 3) * 0.9)
                let col: Color = i % 3 == 0 ? Color.yellow : Color.white
                context.fill(
                    Path(ellipseIn: CGRect(x: x, y: y, width: Double(r * 2), height: Double(r * 2))),
                    with: .color(col.opacity(twinkle))
                )

            case .autumn:
                let y = (startY + t * (speed * 0.9)).truncatingRemainder(dividingBy: Double(size.height + 20)) - 10
                let x = startX + sin(t * 1.5 + seed) * 22.0
                let w: CGFloat = CGFloat(7 + (i % 3) * 2)
                let col: Color = i % 2 == 0
                    ? Color(red: 0.96, green: 0.58, blue: 0.20)
                    : Color(red: 0.86, green: 0.32, blue: 0.18)
                context.fill(
                    Path(roundedRect: CGRect(x: x, y: y, width: Double(w), height: Double(w * 0.65)), cornerRadius: 3),
                    with: .color(col.opacity(0.70))
                )
            }
        }
    }

    private func drawChristmasTree(context: inout GraphicsContext, baseX: CGFloat, baseY: CGFloat, scale: CGFloat, t: Double) {
        let trunkW = 10 * scale
        let trunkH = 16 * scale
        context.fill(
            Path(roundedRect: CGRect(x: baseX - trunkW * 0.5, y: baseY - trunkH, width: trunkW, height: trunkH), cornerRadius: 2),
            with: .color(Color(red: 0.36, green: 0.22, blue: 0.14).opacity(0.75))
        )

        let treeGreen = Color(red: 0.10, green: 0.36, blue: 0.25).opacity(0.78)
        let tiers: [(yOffset: CGFloat, halfW: CGFloat, h: CGFloat)] = [
            (14, 42, 46),
            (46, 33, 42),
            (74, 24, 38)
        ]
        for tier in tiers {
            var tri = Path()
            let bottomY = baseY - tier.yOffset * scale
            let topY = bottomY - tier.h * scale
            tri.move(to: CGPoint(x: baseX, y: topY))
            tri.addLine(to: CGPoint(x: baseX - tier.halfW * scale, y: bottomY))
            tri.addLine(to: CGPoint(x: baseX + tier.halfW * scale, y: bottomY))
            tri.closeSubpath()
            context.fill(tri, with: .color(treeGreen))
        }

        // Glowing golden star on top of tree
        let starY = baseY - 114 * scale
        let starPulse = 0.72 + 0.28 * sin(t * 3.0)
        context.fill(
            Path(ellipseIn: CGRect(x: baseX - 11 * scale, y: starY - 11 * scale, width: 22 * scale, height: 22 * scale)),
            with: .color(Color.yellow.opacity(0.24 * starPulse))
        )
        context.fill(
            Path(ellipseIn: CGRect(x: baseX - 4.5 * scale, y: starY - 4.5 * scale, width: 9 * scale, height: 9 * scale)),
            with: .color(Color(red: 1.0, green: 0.88, blue: 0.35).opacity(starPulse))
        )

        // Twinkling ornaments / fairy lights
        let lights: [(dx: CGFloat, dy: CGFloat, color: Color)] = [
            (-16, 26, .red), (14, 30, .yellow), (0, 48, .white),
            (-12, 60, .yellow), (11, 66, .red), (-4, 86, .yellow)
        ]
        for (idx, l) in lights.enumerated() {
            let blink = 0.45 + 0.55 * abs(sin(t * 2.4 + Double(idx) * 1.1))
            let lx = baseX + l.dx * scale
            let ly = baseY - l.dy * scale
            let r = 2.8 * scale
            context.fill(
                Path(ellipseIn: CGRect(x: lx - r, y: ly - r, width: r * 2, height: r * 2)),
                with: .color(l.color.opacity(blink))
            )
        }
    }
}

// MARK: - True 3D SceneKit EVE-Style VIVEE Companion (3D Headwear + 360° Rotation + Edge-Hide & Peek-Out)

private struct VIVEESceneKit3DView: UIViewRepresentable {
    let mood: VIVEEMood
    let accentUIColor: UIColor
    let accessory: VIVEEAccessory
    let isBusy: Bool
    let motionEnabled: Bool
    let airPodsMotionEnabled: Bool
    var compactCompanionMode: Bool = false
    var isSceneActive: Bool = true
    let onTapPet: () -> Void
    let onGentlePet: () -> Void
    let onSpinDizzy: () -> Void
    let onShakeDevice: (Bool) -> Void
    let onPeekOut: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(
            onTapPet: onTapPet,
            onGentlePet: onGentlePet,
            onSpinDizzy: onSpinDizzy,
            onShakeDevice: onShakeDevice,
            onPeekOut: onPeekOut
        )
    }

    func makeUIView(context: Context) -> SCNView {
        let scnView = SCNView(frame: .zero)
        scnView.backgroundColor = .clear
        scnView.isOpaque = false
        scnView.antialiasingMode = .multisampling4X
        scnView.autoenablesDefaultLighting = false
        scnView.isPlaying = true
        scnView.rendersContinuously = true

        let coordinator = context.coordinator
        coordinator.isCompactCompanion = compactCompanionMode
        coordinator.setupScene(
            in: scnView,
            accentColor: accentUIColor,
            accessory: accessory,
            compactMode: compactCompanionMode
        )
        coordinator.mood = mood
        coordinator.accentColor = accentUIColor
        coordinator.isBusy = isBusy
        coordinator.updateMotionSettings(phoneMotion: motionEnabled, airPodsMotion: airPodsMotionEnabled)
        coordinator.startLoop()

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        scnView.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
        scnView.addGestureRecognizer(tap)

        return scnView
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        let c = context.coordinator
        c.mood = mood
        c.isBusy = isBusy
        c.isCompactCompanion = compactCompanionMode
        c.updateAccentColor(accentUIColor)
        c.updateAccessory(accessory)
        c.updateMotionSettings(phoneMotion: motionEnabled, airPodsMotion: airPodsMotionEnabled)
        c.onTapPet = onTapPet
        c.onGentlePet = onGentlePet
        c.onSpinDizzy = onSpinDizzy
        c.onShakeDevice = onShakeDevice
        c.onPeekOut = onPeekOut
        if isBusy || compactCompanionMode {
            c.recallToCenter()
        }
        let isLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
        if !isSceneActive {
            c.stopMotion()
            c.stopLoop()
            uiView.isPlaying = false
            uiView.rendersContinuously = false
            uiView.scene?.isPaused = true
        } else {
            uiView.scene?.isPaused = false
            uiView.rendersContinuously = true
            uiView.isPlaying = true
            uiView.antialiasingMode = (compactCompanionMode || isLowPower) ? .multisampling2X : .multisampling4X
            uiView.preferredFramesPerSecond = (compactCompanionMode || isLowPower) ? 30 : 60
            c.updateMotionSettings(phoneMotion: motionEnabled, airPodsMotion: airPodsMotionEnabled)
            c.startLoop()
        }
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.stopMotion()
        coordinator.stopLoop()
            uiView.isPlaying = false
            uiView.scene?.isPaused = true
    }

    final class Coordinator: NSObject {
        private enum IdlePeekPhase {
            case center
            case hidingToEdge
            case peekingFromEdge
        }

        var mood: VIVEEMood = .normal
        var accentColor: UIColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        var isBusy: Bool = false
        var isCompactCompanion: Bool = false
        var onTapPet: () -> Void
        var onGentlePet: () -> Void
        var onSpinDizzy: () -> Void
        var onShakeDevice: (Bool) -> Void
        var onPeekOut: () -> Void

        private let petNode = SCNNode()
        private let accessoryContainer = SCNNode()
        private let shadowNode = SCNNode()
        private let rimLightNode = SCNNode()
        private let faceMaterial = SCNMaterial()
        private var currentAccessory: VIVEEAccessory = .none
        private var displayLink: CADisplayLink?

        // CoreMotion: iPhone pocket-box gyro/accelerometer + optional AirPods Pro headset gyro
        private let phoneMotionManager = CMMotionManager()
        private let headphoneMotionManager = CMHeadphoneMotionManager()
        private var isPhoneMotionEnabled = false
        private var isAirPodsMotionEnabled = false
        private var motionTargetRotX: Float = 0
        private var motionTargetRotY: Float = 0
        private var motionTargetRotZ: Float = 0
        private var motionTargetPosX: Float = 0
        private var curMotionRotX: Float = 0
        private var curMotionRotY: Float = 0
        private var curMotionRotZ: Float = 0
        private var curMotionPosX: Float = 0
        private var headphoneBasePitch: Double?
        private var headphoneBaseRoll: Double?
        private var headphoneBaseYaw: Double?
        private var lastShakeTriggerTime: CFTimeInterval = 0

        // Gentle stroking / petting detection + soft purr haptics
        private var strokeAccumulator: CGFloat = 0
        private var hapticStrokeAccumulator: CGFloat = 0
        private var lastGentlePetTime: CFTimeInterval = 0
        private let softHaptic = UIImpactFeedbackGenerator(style: .soft)

        // 3D rotation, bounce & edge-peek physics
        private var isDragging = false
        private var lastPanPoint: CGPoint = .zero
        private var targetRotY: Float = 0
        private var targetRotX: Float = 0
        private var curRotY: Float = 0
        private var curRotX: Float = 0
        private var curRotZ: Float = 0
        private var velY: Float = 0
        private var velX: Float = 0
        private var bounceY: Float = 0
        private var bounceVel: Float = 0

        // Idle hide-and-peek state machine
        private var idlePeekPhase: IdlePeekPhase = .center
        private var peekSide: Float = 1.0
        private var curPosX: Float = 0
        private var targetPosX: Float = 0
        private var phaseStartTime: CFTimeInterval = CACurrentMediaTime()
        private var lastInteractTime: CFTimeInterval = CACurrentMediaTime()
        private var lastDizzyTriggerTime: CFTimeInterval = 0

        // Idle blink & glance state
        private var frameCounter: Int = 0
        private var lookX: CGFloat = 0
        private var lookY: CGFloat = 0
        private var targetLookX: CGFloat = 0
        private var targetLookY: CGFloat = 0
        private var nextGlanceTime: CFTimeInterval = CACurrentMediaTime() + 2.8
        private var nextBlinkTime: CFTimeInterval = CACurrentMediaTime() + 2.2
        private var blinkEndTime: CFTimeInterval = 0

        private let faceSize = CGSize(width: 384, height: 288)
        private lazy var faceRenderer = UIGraphicsImageRenderer(size: faceSize)

        init(
            onTapPet: @escaping () -> Void,
            onGentlePet: @escaping () -> Void,
            onSpinDizzy: @escaping () -> Void,
            onShakeDevice: @escaping (Bool) -> Void,
            onPeekOut: @escaping () -> Void
        ) {
            self.onTapPet = onTapPet
            self.onGentlePet = onGentlePet
            self.onSpinDizzy = onSpinDizzy
            self.onShakeDevice = onShakeDevice
            self.onPeekOut = onPeekOut
            super.init()
        }

        deinit {
            phoneMotionManager.stopDeviceMotionUpdates()
            headphoneMotionManager.stopDeviceMotionUpdates()
            displayLink?.invalidate()
        }

        func setupScene(in scnView: SCNView, accentColor: UIColor, accessory: VIVEEAccessory, compactMode: Bool = false) {
            let scene = SCNScene()
            scnView.scene = scene

            // Camera framed slightly wider so tall 3D Santa Hat / Reindeer Antlers & edge-peek fit gracefully
            let cameraNode = SCNNode()
            let camera = SCNCamera()
            camera.fieldOfView = 38
            camera.zNear = 0.1
            camera.zFar = 50
            cameraNode.camera = camera
            cameraNode.position = compactMode
                ? SCNVector3(Float(0), Float(0.20), Float(4.45))
                : SCNVector3(Float(0), Float(0.24), Float(9.20))
            scene.rootNode.addChildNode(cameraNode)

            // Studio 3-point + warm fill lighting for rich 3D ceramic gloss against seasonal skies
            let ambientNode = SCNNode()
            let ambient = SCNLight()
            ambient.type = .ambient
            ambient.color = UIColor.white
            ambient.intensity = 460
            ambientNode.light = ambient
            scene.rootNode.addChildNode(ambientNode)

            let keyNode = SCNNode()
            let keyLight = SCNLight()
            keyLight.type = .directional
            keyLight.color = UIColor(red: 1.0, green: 0.99, blue: 0.96, alpha: 1.0)
            keyLight.intensity = 1220
            keyNode.light = keyLight
            keyNode.position = SCNVector3(Float(3.0), Float(5.2), Float(4.5))
            keyNode.look(at: SCNVector3(Float(0), Float(0), Float(0)))
            scene.rootNode.addChildNode(keyNode)

            let rim = SCNLight()
            rim.type = .omni
            rim.color = accentColor
            rim.intensity = 1250
            rim.attenuationStartDistance = 1.0
            rim.attenuationEndDistance = 10.0
            rimLightNode.light = rim
            rimLightNode.position = SCNVector3(Float(-2.6), Float(1.7), Float(-2.0))
            scene.rootNode.addChildNode(rimLightNode)

            let fillNode = SCNNode()
            let fillLight = SCNLight()
            fillLight.type = .omni
            fillLight.color = UIColor(red: 0.90, green: 0.94, blue: 1.0, alpha: 1.0)
            fillLight.intensity = 500
            fillNode.light = fillLight
            fillNode.position = SCNVector3(Float(0.4), Float(-3.4), Float(2.8))
            scene.rootNode.addChildNode(fillNode)

            // Pure rounded EVE glossy pearl-white sphere capsule (NO ears, NO halo)
            let bodyGeom = SCNSphere(radius: 1.06)
            bodyGeom.segmentCount = 72
            let bodyMat = SCNMaterial()
            bodyMat.lightingModel = .physicallyBased
            bodyMat.diffuse.contents = UIColor(red: 0.975, green: 0.982, blue: 0.996, alpha: 1.0)
            bodyMat.roughness.contents = NSNumber(value: 0.15)
            bodyMat.metalness.contents = NSNumber(value: 0.10)
            bodyMat.clearCoat.contents = NSNumber(value: 0.92)
            bodyMat.clearCoatRoughness.contents = NSNumber(value: 0.05)
            bodyGeom.materials = [bodyMat]

            let bodyNode = SCNNode(geometry: bodyGeom)
            bodyNode.scale = SCNVector3(Float(1.07), Float(0.95), Float(0.95))
            petNode.addChildNode(bodyNode)

            // Smooth curved jet-black glossy glass face visor (Wall-E EVE face dome)
            let visorGeom = SCNSphere(radius: 0.97)
            visorGeom.segmentCount = 72
            let visorMat = SCNMaterial()
            visorMat.lightingModel = .physicallyBased
            visorMat.diffuse.contents = UIColor(red: 0.032, green: 0.045, blue: 0.078, alpha: 1.0)
            visorMat.roughness.contents = NSNumber(value: 0.05)
            visorMat.metalness.contents = NSNumber(value: 0.08)
            visorMat.clearCoat.contents = NSNumber(value: 0.15)
            visorMat.clearCoatRoughness.contents = NSNumber(value: 0.55)
            visorGeom.materials = [visorMat]

            let visorNode = SCNNode(geometry: visorGeom)
            visorNode.scale = SCNVector3(Float(0.92), Float(0.72), Float(0.55))
            visorNode.position = SCNVector3(Float(0), Float(0.02), Float(0.52))
            petNode.addChildNode(visorNode)

            // Glowing LED Face Plane hugging the front of the black visor
            let facePlane = SCNPlane(width: 1.26, height: 0.94)
            faceMaterial.lightingModel = .constant
            faceMaterial.blendMode = .alpha
            faceMaterial.writesToDepthBuffer = false
            faceMaterial.isDoubleSided = false
            facePlane.materials = [faceMaterial]

            let faceNode = SCNNode(geometry: facePlane)
            faceNode.position = SCNVector3(Float(0), Float(0.02), Float(1.068))
            petNode.addChildNode(faceNode)

            // 3D Seasonal Headwear Container (rotates & peeks in 3D together with EVE!)
            petNode.addChildNode(accessoryContainer)
            updateAccessory(accessory)

            petNode.position = SCNVector3(Float(0), Float(0.0), Float(0))
            scene.rootNode.addChildNode(petNode)

            // Soft floating contact shadow underneath EVE
            let shadowPlane = SCNPlane(width: 2.0, height: 2.0)
            let shadowMat = SCNMaterial()
            shadowMat.lightingModel = .constant
            shadowMat.diffuse.contents = makeSoftShadowImage()
            shadowMat.writesToDepthBuffer = false
            shadowPlane.materials = [shadowMat]

            shadowNode.geometry = shadowPlane
            shadowNode.eulerAngles = SCNVector3(Float(-Double.pi / 2.0), Float(0), Float(0))
            shadowNode.position = SCNVector3(Float(0), Float(-1.18), Float(0))
            shadowNode.isHidden = compactMode
            scene.rootNode.addChildNode(shadowNode)

            faceMaterial.diffuse.contents = renderFaceImage(t: 0, now: CACurrentMediaTime())
        }

        func updateAccentColor(_ color: UIColor) {
            accentColor = color
            rimLightNode.light?.color = color
        }

        func updateAccessory(_ accessory: VIVEEAccessory) {
            guard accessory != currentAccessory else { return }
            currentAccessory = accessory
            accessoryContainer.childNodes.forEach { $0.removeFromParentNode() }

            switch accessory {
            case .santaHat:
                build3DSantaHat(in: accessoryContainer)
            case .reindeerAntlers:
                build3DReindeerAntlers(in: accessoryContainer)
            case .sakuraClip:
                build3DSakuraClip(in: accessoryContainer)
            case .sunglasses:
                build3DSunglasses(in: accessoryContainer)
            case .none, .auto:
                break
            }
        }

        func recallToCenter() {
            if idlePeekPhase != .center {
                idlePeekPhase = .center
                targetPosX = 0
                bounceVel = 0.12
            }
            lastInteractTime = CACurrentMediaTime()
        }

        // MARK: - 3D Seasonal Headwear Builders

        private func build3DSantaHat(in parent: SCNNode) {
            let plushMat = SCNMaterial()
            plushMat.lightingModel = .physicallyBased
            plushMat.diffuse.contents = UIColor(red: 0.98, green: 0.98, blue: 0.99, alpha: 1.0)
            plushMat.roughness.contents = NSNumber(value: 0.78)
            plushMat.metalness.contents = NSNumber(value: 0.02)

            let redMat = SCNMaterial()
            redMat.lightingModel = .physicallyBased
            redMat.diffuse.contents = UIColor(red: 0.85, green: 0.11, blue: 0.16, alpha: 1.0)
            redMat.roughness.contents = NSNumber(value: 0.42)
            redMat.metalness.contents = NSNumber(value: 0.05)

            let hatGroup = SCNNode()
            hatGroup.position = SCNVector3(Float(0), Float(0.84), Float(0.02))
            hatGroup.eulerAngles = SCNVector3(Float(-0.08), Float(0), Float(-0.14))

            let brim = SCNTorus(ringRadius: 0.62, pipeRadius: 0.15)
            brim.materials = [plushMat]
            hatGroup.addChildNode(SCNNode(geometry: brim))

            let cone = SCNCone(topRadius: 0.05, bottomRadius: 0.57, height: 1.02)
            cone.materials = [redMat]
            let coneNode = SCNNode(geometry: cone)
            coneNode.position = SCNVector3(Float(0.08), Float(0.50), Float(-0.02))
            coneNode.eulerAngles = SCNVector3(Float(-0.12), Float(0), Float(-0.20))
            hatGroup.addChildNode(coneNode)

            let pom = SCNSphere(radius: 0.17)
            pom.materials = [plushMat]
            let pomNode = SCNNode(geometry: pom)
            pomNode.position = SCNVector3(Float(0.24), Float(0.98), Float(-0.10))
            hatGroup.addChildNode(pomNode)

            parent.addChildNode(hatGroup)
        }

        private func build3DReindeerAntlers(in parent: SCNNode) {
            let bandMat = SCNMaterial()
            bandMat.lightingModel = .physicallyBased
            bandMat.diffuse.contents = UIColor(red: 0.82, green: 0.14, blue: 0.18, alpha: 1.0)
            bandMat.roughness.contents = NSNumber(value: 0.35)

            let antlerMat = SCNMaterial()
            antlerMat.lightingModel = .physicallyBased
            antlerMat.diffuse.contents = UIColor(red: 0.60, green: 0.37, blue: 0.19, alpha: 1.0)
            antlerMat.roughness.contents = NSNumber(value: 0.45)

            let berryMat = SCNMaterial()
            berryMat.lightingModel = .physicallyBased
            berryMat.diffuse.contents = UIColor(red: 0.92, green: 0.12, blue: 0.18, alpha: 1.0)
            berryMat.roughness.contents = NSNumber(value: 0.2)

            let leafMat = SCNMaterial()
            leafMat.lightingModel = .physicallyBased
            leafMat.diffuse.contents = UIColor(red: 0.12, green: 0.56, blue: 0.26, alpha: 1.0)
            leafMat.roughness.contents = NSNumber(value: 0.35)

            // Headband arching vertically over EVE's smooth head
            let band = SCNTorus(ringRadius: 0.96, pipeRadius: 0.065)
            band.materials = [bandMat]
            let bandNode = SCNNode(geometry: band)
            bandNode.position = SCNVector3(Float(0), Float(0.14), Float(0.02))
            bandNode.eulerAngles = SCNVector3(Float(Double.pi / 2.0), Float(0), Float(0))
            parent.addChildNode(bandNode)

            // Left & Right sculpted 3D branching antlers
            for side in [-1.0, 1.0] {
                let s = Float(side)
                let antlerGroup = SCNNode()
                antlerGroup.position = SCNVector3(s * 0.48, Float(0.92), Float(0.02))
                antlerGroup.eulerAngles = SCNVector3(Float(0), Float(0), -s * 0.32)

                let mainStalk = SCNCapsule(capRadius: 0.068, height: 0.82)
                mainStalk.materials = [antlerMat]
                let stalkNode = SCNNode(geometry: mainStalk)
                stalkNode.position = SCNVector3(Float(0), Float(0.36), Float(0))
                antlerGroup.addChildNode(stalkNode)

                let innerBranch = SCNCapsule(capRadius: 0.052, height: 0.38)
                innerBranch.materials = [antlerMat]
                let innerNode = SCNNode(geometry: innerBranch)
                innerNode.position = SCNVector3(-s * 0.14, Float(0.42), Float(0.02))
                innerNode.eulerAngles = SCNVector3(Float(0), Float(0), s * 0.68)
                antlerGroup.addChildNode(innerNode)

                let outerBranch = SCNCapsule(capRadius: 0.048, height: 0.34)
                outerBranch.materials = [antlerMat]
                let outerNode = SCNNode(geometry: outerBranch)
                outerNode.position = SCNVector3(s * 0.13, Float(0.56), Float(0))
                outerNode.eulerAngles = SCNVector3(Float(0), Float(0), -s * 0.58)
                antlerGroup.addChildNode(outerNode)

                parent.addChildNode(antlerGroup)
            }

            // Festive holly berries & leaves at top center
            let berryL = SCNNode(geometry: SCNSphere(radius: 0.075))
            berryL.geometry?.materials = [berryMat]
            berryL.position = SCNVector3(Float(-0.06), Float(1.09), Float(0.14))
            parent.addChildNode(berryL)

            let berryR = SCNNode(geometry: SCNSphere(radius: 0.075))
            berryR.geometry?.materials = [berryMat]
            berryR.position = SCNVector3(Float(0.06), Float(1.09), Float(0.14))
            parent.addChildNode(berryR)

            for side in [-1.0, 1.0] {
                let leaf = SCNNode(geometry: SCNSphere(radius: 0.10))
                leaf.geometry?.materials = [leafMat]
                leaf.scale = SCNVector3(Float(1.4), Float(0.55), Float(0.35))
                leaf.position = SCNVector3(Float(side) * 0.16, Float(1.07), Float(0.11))
                leaf.eulerAngles = SCNVector3(Float(0), Float(0), Float(side) * -0.35)
                parent.addChildNode(leaf)
            }
        }

        private func build3DSakuraClip(in parent: SCNNode) {
            let petalMat = SCNMaterial()
            petalMat.lightingModel = .physicallyBased
            petalMat.diffuse.contents = UIColor(red: 1.0, green: 0.72, blue: 0.83, alpha: 1.0)
            petalMat.roughness.contents = NSNumber(value: 0.35)

            let centerMat = SCNMaterial()
            centerMat.lightingModel = .physicallyBased
            centerMat.diffuse.contents = UIColor(red: 1.0, green: 0.84, blue: 0.28, alpha: 1.0)

            let flower = SCNNode()
            flower.position = SCNVector3(Float(0.66), Float(0.76), Float(0.46))
            flower.eulerAngles = SCNVector3(Float(-0.35), Float(0.55), Float(-0.35))

            for i in 0..<5 {
                let angle = Float(i) * (Float.pi * 2.0 / 5.0)
                let p = SCNNode(geometry: SCNSphere(radius: 0.14))
                p.geometry?.materials = [petalMat]
                p.scale = SCNVector3(Float(1.1), Float(0.75), Float(0.35))
                p.position = SCNVector3(cos(angle) * 0.16, sin(angle) * 0.16, Float(0))
                flower.addChildNode(p)
            }

            let center = SCNNode(geometry: SCNSphere(radius: 0.08))
            center.geometry?.materials = [centerMat]
            center.position = SCNVector3(Float(0), Float(0), Float(0.04))
            flower.addChildNode(center)
            parent.addChildNode(flower)
        }

        private func build3DSunglasses(in parent: SCNNode) {
            let lensMat = SCNMaterial()
            lensMat.lightingModel = .physicallyBased
            lensMat.diffuse.contents = UIColor(red: 0.05, green: 0.08, blue: 0.14, alpha: 0.92)
            lensMat.roughness.contents = NSNumber(value: 0.06)
            lensMat.metalness.contents = NSNumber(value: 0.65)

            let frameMat = SCNMaterial()
            frameMat.lightingModel = .physicallyBased
            frameMat.diffuse.contents = UIColor(red: 0.92, green: 0.70, blue: 0.22, alpha: 1.0)
            frameMat.roughness.contents = NSNumber(value: 0.22)
            frameMat.metalness.contents = NSNumber(value: 0.75)

            let glasses = SCNNode()
            glasses.position = SCNVector3(Float(0), Float(0.08), Float(1.11))

            for side in [-1.0, 1.0] {
                let lens = SCNBox(width: 0.48, height: 0.30, length: 0.05, chamferRadius: 0.10)
                lens.materials = [lensMat]
                let lensNode = SCNNode(geometry: lens)
                lensNode.position = SCNVector3(Float(side) * 0.30, Float(0), Float(0))
                glasses.addChildNode(lensNode)
            }

            let bridge = SCNBox(width: 0.18, height: 0.05, length: 0.05, chamferRadius: 0.02)
            bridge.materials = [frameMat]
            let bridgeNode = SCNNode(geometry: bridge)
            bridgeNode.position = SCNVector3(Float(0), Float(0.04), Float(0.01))
            glasses.addChildNode(bridgeNode)

            parent.addChildNode(glasses)
        }

        func startLoop() {
            stopLoop()
            let link = CADisplayLink(target: self, selector: #selector(tick(_:)))
            link.add(to: .main, forMode: .common)
            displayLink = link
        }

        func stopLoop() {
            displayLink?.invalidate()
            displayLink = nil
        }

        func updateMotionSettings(phoneMotion: Bool, airPodsMotion: Bool) {
            if phoneMotion != isPhoneMotionEnabled {
                isPhoneMotionEnabled = phoneMotion
                if phoneMotion {
                    startPhoneMotion()
                } else {
                    phoneMotionManager.stopDeviceMotionUpdates()
                    if !isAirPodsMotionEnabled {
                        resetMotionTargets()
                    }
                }
            }

            if airPodsMotion != isAirPodsMotionEnabled {
                isAirPodsMotionEnabled = airPodsMotion
                if airPodsMotion {
                    startAirPodsMotion()
                } else {
                    headphoneMotionManager.stopDeviceMotionUpdates()
                    headphoneBasePitch = nil
                    headphoneBaseRoll = nil
                    headphoneBaseYaw = nil
                    if !isPhoneMotionEnabled {
                        resetMotionTargets()
                    }
                }
            }
        }

        func stopMotion() {
            phoneMotionManager.stopDeviceMotionUpdates()
            headphoneMotionManager.stopDeviceMotionUpdates()
            isPhoneMotionEnabled = false
            isAirPodsMotionEnabled = false
            headphoneBasePitch = nil
            headphoneBaseRoll = nil
            headphoneBaseYaw = nil
            resetMotionTargets()
        }

        private func resetMotionTargets() {
            motionTargetRotX = 0
            motionTargetRotY = 0
            motionTargetRotZ = 0
            motionTargetPosX = 0
        }

        private func startPhoneMotion() {
            guard phoneMotionManager.isDeviceMotionAvailable else { return }
            phoneMotionManager.deviceMotionUpdateInterval = 1.0 / 30.0
            phoneMotionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let self = self, let motion = motion else { return }

                // Gentle gravity-driven tilt & parallax (only applied when AirPods headset isn't actively driving)
                if !self.headphoneMotionManager.isDeviceMotionActive || self.headphoneBaseYaw == nil {
                    let gx = motion.gravity.x
                    let gy = motion.gravity.y
                    self.motionTargetRotY = Float(max(-0.46, min(0.46, gx * 0.68)))
                    self.motionTargetRotZ = Float(max(-0.28, min(0.28, -gx * 0.36)))
                    self.motionTargetRotX = Float(max(-0.30, min(0.30, (gy + 0.72) * 0.45)))
                    self.motionTargetPosX = Float(max(-0.28, min(0.28, gx * 0.36)))
                }

                // Shake-the-box detection via linear userAcceleration magnitude
                let a = motion.userAcceleration
                let mag = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
                let now = CACurrentMediaTime()
                if mag > 1.38 && (now - self.lastShakeTriggerTime) > 1.8 {
                    self.lastShakeTriggerTime = now
                    self.recallToCenter()
                    self.bounceVel = 0.22
                    self.velY = Float(a.x >= 0 ? 0.34 : -0.34)
                    self.velX = Float(max(-0.14, min(0.14, a.y * 0.12)))
                    self.onShakeDevice(false)
                }
            }
        }

        private func startAirPodsMotion() {
            guard headphoneMotionManager.isDeviceMotionAvailable else { return }
            headphoneBasePitch = nil
            headphoneBaseRoll = nil
            headphoneBaseYaw = nil
            headphoneMotionManager.startDeviceMotionUpdates(to: .main) { [weak self] motion, _ in
                guard let self = self, let motion = motion else { return }
                let pitch = motion.attitude.pitch
                let roll = motion.attitude.roll
                let yaw = motion.attitude.yaw

                if self.headphoneBasePitch == nil {
                    self.headphoneBasePitch = pitch
                    self.headphoneBaseRoll = roll
                    self.headphoneBaseYaw = yaw
                }
                guard let bPitch = self.headphoneBasePitch,
                      let bRoll = self.headphoneBaseRoll,
                      let bYaw = self.headphoneBaseYaw else { return }

                // Slowly re-center baseline so natural posture shifts stay comfortable
                self.headphoneBasePitch = bPitch + (pitch - bPitch) * 0.015
                self.headphoneBaseRoll = bRoll + (roll - bRoll) * 0.015
                self.headphoneBaseYaw = bYaw + (yaw - bYaw) * 0.015

                let dPitch = pitch - bPitch
                let dRoll = roll - bRoll
                let dYaw = yaw - bYaw

                self.motionTargetRotX = Float(max(-0.45, min(0.45, -dPitch * 1.15)))
                self.motionTargetRotY = Float(max(-0.65, min(0.65, dYaw * 1.15)))
                self.motionTargetRotZ = Float(max(-0.42, min(0.42, -dRoll * 0.95)))
                self.motionTargetPosX = Float(max(-0.24, min(0.24, -dRoll * 0.32)))

                let a = motion.userAcceleration
                let mag = sqrt(a.x * a.x + a.y * a.y + a.z * a.z)
                let now = CACurrentMediaTime()
                if mag > 1.25 && (now - self.lastShakeTriggerTime) > 1.8 {
                    self.lastShakeTriggerTime = now
                    self.recallToCenter()
                    self.bounceVel = 0.18
                    self.velY = Float(dYaw >= 0 ? 0.24 : -0.24)
                    self.onShakeDevice(true)
                }
            }
        }

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let loc = gesture.location(in: gesture.view)
            let now = CACurrentMediaTime()
            switch gesture.state {
            case .began:
                isDragging = true
                lastPanPoint = loc
                strokeAccumulator = 0
                hapticStrokeAccumulator = 0
                softHaptic.prepare()
                recallToCenter()
            case .changed:
                let dx = loc.x - lastPanPoint.x
                let dy = loc.y - lastPanPoint.y
                lastPanPoint = loc
                let stepDist = hypot(dx, dy)

                velY = Float(dx) * 0.014
                velX = Float(dy) * 0.011
                targetRotY += velY
                targetRotX = max(-0.60, min(0.60, targetRotX + velX))
                lastInteractTime = now

                if abs(dx) > 26 && (now - lastDizzyTriggerTime) > 1.8 {
                    strokeAccumulator = 0
                    hapticStrokeAccumulator = 0
                    lastDizzyTriggerTime = now
                    onSpinDizzy()
                } else if stepDist > 0.5 && stepDist < 18.0 {
                    // Gentle rubbing / petting gesture with soft purring haptic ticks!
                    strokeAccumulator += stepDist
                    hapticStrokeAccumulator += stepDist
                    if isPhoneMotionEnabled && hapticStrokeAccumulator > 58.0 {
                        hapticStrokeAccumulator = 0
                        softHaptic.impactOccurred(intensity: 0.45)
                    }
                    if strokeAccumulator > 165.0 && (now - lastGentlePetTime) > 2.4 {
                        strokeAccumulator = 0
                        lastGentlePetTime = now
                        bounceVel = 0.10
                        onGentlePet()
                    }
                }
            case .ended, .cancelled, .failed:
                isDragging = false
                strokeAccumulator = 0
                hapticStrokeAccumulator = 0
                lastInteractTime = now
            default:
                break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            recallToCenter()
            bounceVel = 0.16
            onTapPet()
        }

        @objc func tick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let t = now

            // 1. Edge-Hide & Peek-Out Idle State Machine (disabled in compact floating map companion mode)
            let idleDuration = now - lastInteractTime
            if isCompactCompanion || isDragging || isBusy || mood == .listen || mood == .think || mood == .speak || mood == .dizzy {
                if idlePeekPhase != .center {
                    idlePeekPhase = .center
                    targetPosX = 0
                }
            } else {
                switch idlePeekPhase {
                case .center:
                    targetPosX = 0
                    if idleDuration > 13.0 {
                        peekSide = Bool.random() ? 1.0 : -1.0
                        idlePeekPhase = .hidingToEdge
                        phaseStartTime = now
                        targetPosX = peekSide * 3.15
                    }
                case .hidingToEdge:
                    targetPosX = peekSide * 3.15
                    if now - phaseStartTime > 1.8 {
                        idlePeekPhase = .peekingFromEdge
                        phaseStartTime = now
                        targetPosX = peekSide * 1.98
                        onPeekOut()
                    }
                case .peekingFromEdge:
                    targetPosX = peekSide * 1.98
                    if now - phaseStartTime > 8.5 {
                        idlePeekPhase = .center
                        targetPosX = 0
                        lastInteractTime = now - 3.0
                    }
                }
            }

            // 2. Rotation & spring physics
            if !isDragging {
                targetRotY += velY
                targetRotX = max(-0.60, min(0.60, targetRotX + velX))
                velY *= 0.92
                velX *= 0.92

                if idlePeekPhase == .hidingToEdge {
                    let desiredY = peekSide * 0.45
                    targetRotY += (desiredY - targetRotY) * 0.08
                    targetRotX += (0 - targetRotX) * 0.08
                } else if idlePeekPhase == .peekingFromEdge {
                    // Turn head inward toward center to peek curiously at the user!
                    let desiredY = -peekSide * 0.42
                    targetRotY += (desiredY - targetRotY) * 0.10
                    targetRotX += (Float(0.06) - targetRotX) * 0.10
                } else if idleDuration > 2.0 {
                    let twoPi = Float.pi * 2.0
                    let nearestZero = round(targetRotY / twoPi) * twoPi
                    let curiousYaw: Float = isCompactCompanion ? Float(sin(t * 0.85) * 0.24) : 0
                    let curiousPitch: Float = isCompactCompanion ? Float(sin(t * 0.55) * 0.05) : 0
                    targetRotY += ((nearestZero + curiousYaw) - targetRotY) * 0.055
                    targetRotX += (curiousPitch - targetRotX) * 0.055
                }
            }

            bounceY += bounceVel
            bounceVel -= bounceY * 0.18
            bounceVel *= 0.82

            let speakBob: Float = mood == .speak ? Float(abs(sin(t * 9.0)) * 0.065) : 0
            let floatY = Float(sin(t * 2.2) * 0.075) + speakBob
            let baseY: Float = (currentAccessory == .santaHat || currentAccessory == .reindeerAntlers) ? -0.10 : 0.04

            let targetZ: Float
            if idlePeekPhase == .peekingFromEdge {
                // Cute sideways peek lean from edge!
                targetZ = peekSide * 0.36
            } else if idlePeekPhase == .hidingToEdge {
                targetZ = -peekSide * 0.18
            } else {
                switch mood {
                case .think, .curious: targetZ = -0.13
                case .speak: targetZ = Float(sin(t * 6.0) * 0.065)
                case .dizzy: targetZ = Float(sin(t * 14.0) * 0.12)
                default: targetZ = Float(sin(t * 1.1) * 0.03)
                }
            }

            curPosX += (targetPosX - curPosX) * 0.085
            curRotY += (targetRotY - curRotY) * 0.16
            curRotX += (targetRotX - curRotX) * 0.16
            curRotZ += (targetZ - curRotZ) * 0.10

            // Smooth CoreMotion gyro offset (blended cleanly when centered & not hiding)
            let motionWeight: Float = (idlePeekPhase == .center && !isDragging) ? 1.0 : 0.0
            curMotionRotX += (motionTargetRotX * motionWeight - curMotionRotX) * 0.12
            curMotionRotY += (motionTargetRotY * motionWeight - curMotionRotY) * 0.12
            curMotionRotZ += (motionTargetRotZ * motionWeight - curMotionRotZ) * 0.12
            curMotionPosX += (motionTargetPosX * motionWeight - curMotionPosX) * 0.10

            let finalPosX = curPosX + curMotionPosX
            let finalRotX = curRotX + curMotionRotX
            let finalRotY = curRotY + curMotionRotY
            let finalRotZ = curRotZ + curMotionRotZ

            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            petNode.position = SCNVector3(finalPosX, baseY + floatY + bounceY, Float(0))
            petNode.eulerAngles = SCNVector3(finalRotX, finalRotY, finalRotZ)

            let shadowScale = max(0.72, 1.0 - (floatY + bounceY) * 0.45)
            shadowNode.position = SCNVector3(finalPosX, Float(-1.18), Float(0))
            shadowNode.scale = SCNVector3(shadowScale, shadowScale, Float(1))
            SCNTransaction.commit()

            // Natural blink & idle glance scheduler
            if now >= nextBlinkTime {
                blinkEndTime = now + 0.13
                nextBlinkTime = now + Double.random(in: 2.4...4.6)
            }
            if now >= nextGlanceTime {
                let dirs: [(CGFloat, CGFloat)] = [(0, 0), (-16, -4), (16, -4), (-12, 8), (12, 8), (0, -10)]
                let chosen = dirs[Int.random(in: 0..<dirs.count)]
                targetLookX = chosen.0
                targetLookY = chosen.1
                nextGlanceTime = now + Double.random(in: 2.6...5.2)
            }

            frameCounter += 1
            if frameCounter % 2 == 0 {
                faceMaterial.diffuse.contents = renderFaceImage(t: t, now: now)
            }
        }

        private func renderFaceImage(t: Double, now: CFTimeInterval) -> UIImage {
            let destX: CGFloat
            let destY: CGFloat
            if idlePeekPhase == .peekingFromEdge {
                // Eyes glance playfully inward toward the user while peeking!
                destX = CGFloat(-peekSide * 20.0)
                destY = -4
            } else if mood == .think {
                destX = 18; destY = -14
            } else if mood == .speak {
                destX = CGFloat(sin(t * 2.5) * 6); destY = -3
            } else {
                destX = targetLookX + CGFloat(curMotionRotY * 26.0)
                destY = targetLookY + CGFloat(curMotionRotX * 22.0)
            }
            lookX += (destX - lookX) * 0.16
            lookY += (destY - lookY) * 0.16

            let displayMood: VIVEEMood = (idlePeekPhase == .peekingFromEdge && mood == .normal) ? .curious : mood
            let isBlinking = now < blinkEndTime && displayMood != .dizzy && displayMood != .happy && displayMood != .love

            let eyeColor: UIColor = {
                switch displayMood {
                case .listen: return UIColor(red: 0.14, green: 0.82, blue: 0.44, alpha: 1.0)
                case .dizzy: return UIColor(red: 0.98, green: 0.80, blue: 0.12, alpha: 1.0)
                case .love: return UIColor(red: 0.96, green: 0.45, blue: 0.71, alpha: 1.0)
                default: return accentColor
                }
            }()

            return faceRenderer.image { rendererCtx in
                let ctx = rendererCtx.cgContext
                ctx.clear(CGRect(origin: .zero, size: faceSize))
                ctx.setLineCap(.round)
                ctx.setLineJoin(.round)

                let midX = faceSize.width * 0.5
                let eyeY = faceSize.height * 0.46
                let leftX = midX - 66
                let rightX = midX + 66

                if displayMood == .happy || displayMood == .shy || displayMood == .love {
                    ctx.saveGState()
                    let blushAlpha: CGFloat = displayMood == .shy ? 0.55 : 0.36
                    ctx.setFillColor(UIColor(red: 1.0, green: 0.45, blue: 0.68, alpha: blushAlpha).cgColor)
                    ctx.setShadow(offset: .zero, blur: 12, color: UIColor.systemPink.withAlphaComponent(0.5).cgColor)
                    ctx.fillEllipse(in: CGRect(x: leftX - 38 + lookX * 0.5, y: eyeY + 34 + lookY * 0.5, width: 38, height: 18))
                    ctx.fillEllipse(in: CGRect(x: rightX + lookX * 0.5, y: eyeY + 34 + lookY * 0.5, width: 38, height: 18))
                    ctx.restoreGState()
                }

                ctx.saveGState()
                ctx.setShadow(offset: .zero, blur: 18, color: eyeColor.cgColor)
                ctx.setFillColor(eyeColor.cgColor)
                ctx.setStrokeColor(eyeColor.cgColor)

                let drawEye: (CGFloat, CGFloat, Bool) -> Void = { cx, cy, isRight in
                    ctx.saveGState()
                    ctx.translateBy(x: cx + self.lookX, y: cy + self.lookY)

                    if isBlinking {
                        ctx.setLineWidth(8.5)
                        ctx.move(to: CGPoint(x: -22, y: 0))
                        ctx.addLine(to: CGPoint(x: 22, y: 0))
                        ctx.strokePath()
                    } else if displayMood == .happy {
                        ctx.setLineWidth(10.5)
                        ctx.addArc(center: CGPoint(x: 0, y: 12), radius: 24, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
                        ctx.strokePath()
                    } else if displayMood == .wink && isRight {
                        ctx.setLineWidth(9.5)
                        ctx.move(to: CGPoint(x: -20, y: -7))
                        ctx.addLine(to: CGPoint(x: 15, y: 1))
                        ctx.addLine(to: CGPoint(x: -20, y: 10))
                        ctx.strokePath()
                    } else if displayMood == .love {
                        self.drawHeart(in: ctx, size: 24)
                    } else if displayMood == .dizzy {
                        ctx.setLineWidth(9)
                        ctx.rotate(by: CGFloat(t * 7.0) * (isRight ? -1 : 1))
                        ctx.move(to: CGPoint(x: -18, y: -18))
                        ctx.addLine(to: CGPoint(x: 18, y: 18))
                        ctx.move(to: CGPoint(x: 18, y: -18))
                        ctx.addLine(to: CGPoint(x: -18, y: 18))
                        ctx.strokePath()
                    } else {
                        var rx: CGFloat = 22
                        var ry: CGFloat = 37
                        if displayMood == .shy { ry = 21 }
                        else if displayMood == .think { ry = 27 }
                        else if displayMood == .curious {
                            rx = isRight ? 25 : 18
                            ry = isRight ? 42 : 28
                        } else if displayMood == .listen {
                            rx = 24
                            ry = 41
                        } else if displayMood == .speak {
                            ry = 34 + CGFloat(sin(t * 10.0) * 4.5)
                        }

                        let eyeRect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
                        ctx.fillEllipse(in: eyeRect)

                        ctx.saveGState()
                        ctx.setShadow(offset: .zero, blur: 0, color: nil)
                        ctx.setFillColor(UIColor.white.withAlphaComponent(0.75).cgColor)
                        ctx.fillEllipse(in: CGRect(x: -rx * 0.45, y: -ry * 0.52, width: rx * 0.42, height: rx * 0.42))
                        ctx.restoreGState()
                    }
                    ctx.restoreGState()
                }

                drawEye(leftX, eyeY, false)
                drawEye(rightX, eyeY, true)

                let mouthY = faceSize.height * 0.74
                let mx = midX + lookX * 0.4
                let my = mouthY + lookY * 0.4

                switch displayMood {
                case .speak:
                    let h = CGFloat(8.0 + abs(sin(t * 13.0)) * 18.0)
                    let rect = CGRect(x: mx - 18, y: my - h * 0.5, width: 36, height: h)
                    let path = UIBezierPath(roundedRect: rect, cornerRadius: h * 0.5)
                    ctx.addPath(path.cgPath)
                    ctx.fillPath()
                case .think:
                    ctx.setLineWidth(7)
                    ctx.move(to: CGPoint(x: mx - 14, y: my + 2))
                    ctx.addLine(to: CGPoint(x: mx + 14, y: my - 4))
                    ctx.strokePath()
                case .dizzy:
                    ctx.setLineWidth(7)
                    ctx.move(to: CGPoint(x: mx - 20, y: my))
                    ctx.addQuadCurve(to: CGPoint(x: mx, y: my), control: CGPoint(x: mx - 10, y: my - 10))
                    ctx.addQuadCurve(to: CGPoint(x: mx + 20, y: my), control: CGPoint(x: mx + 10, y: my + 10))
                    ctx.strokePath()
                case .shy:
                    ctx.setLineWidth(7)
                    ctx.move(to: CGPoint(x: mx - 16, y: my - 2))
                    ctx.addQuadCurve(to: CGPoint(x: mx, y: my + 5), control: CGPoint(x: mx - 8, y: my + 10))
                    ctx.addQuadCurve(to: CGPoint(x: mx + 16, y: my - 2), control: CGPoint(x: mx + 8, y: my + 10))
                    ctx.strokePath()
                default:
                    ctx.setLineWidth(7.5)
                    let depth: CGFloat = (displayMood == .happy || displayMood == .love) ? 16 : 10
                    ctx.move(to: CGPoint(x: mx - 18, y: my - 2))
                    ctx.addQuadCurve(to: CGPoint(x: mx + 18, y: my - 2), control: CGPoint(x: mx, y: my + depth))
                    ctx.strokePath()
                }
                ctx.restoreGState()
            }
        }

        private func drawHeart(in ctx: CGContext, size s: CGFloat) {
            ctx.beginPath()
            ctx.move(to: CGPoint(x: 0, y: s * 0.45))
            ctx.addCurve(to: CGPoint(x: 0, y: -s * 0.35), control1: CGPoint(x: -s * 1.15, y: -s * 0.3), control2: CGPoint(x: -s * 0.55, y: -s * 1.15))
            ctx.addCurve(to: CGPoint(x: 0, y: s * 0.45), control1: CGPoint(x: s * 0.55, y: -s * 1.15), control2: CGPoint(x: s * 1.15, y: -s * 0.3))
            ctx.fillPath()
        }

        private func makeSoftShadowImage() -> UIImage {
            let size = CGSize(width: 128, height: 128)
            return UIGraphicsImageRenderer(size: size).image { rctx in
                let ctx = rctx.cgContext
                let colors = [
                    UIColor.black.withAlphaComponent(0.32).cgColor,
                    UIColor.black.withAlphaComponent(0.10).cgColor,
                    UIColor.clear.cgColor
                ] as CFArray
                let locations: [CGFloat] = [0.0, 0.52, 1.0]
                if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: locations) {
                    let center = CGPoint(x: 64, y: 64)
                    ctx.drawRadialGradient(gradient, startCenter: center, startRadius: 2, endCenter: center, endRadius: 58, options: [])
                }
            }
        }
    }
}

// MARK: - 6. VIVEE Memory Wall Sheet (Apple Native Style)

private struct VIVEEMemorySheet: View {
    @ObservedObject var vm: BridgeViewModel
    let auraColor: Color
    @Environment(\.dismiss) private var dismiss
    @State private var newMemoryText = ""

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        TextField("新增一條備忘（可選）", text: $newMemoryText)
                        Button("記住") {
                            vm.addVIVEEMemory(newMemoryText)
                            newMemoryText = ""
                        }
                        .font(.subheadline.weight(.semibold))
                        .disabled(newMemoryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("\(vm.viveeState.displayName) 備忘筆記")
                } footer: {
                    Text("僅在你主動問起或高度相關時才會參考，平常聊天與眼鏡拍照不會硬套個人習慣。")
                }

                Section("已記錄（\(vm.viveeState.memories.count)）") {
                    if vm.viveeState.memories.isEmpty {
                        Text("目前沒有紀錄。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(vm.viveeState.memories, id: \.self) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "sparkle")
                                    .font(.caption2)
                                    .foregroundStyle(auraColor)
                                Text(item)
                                    .font(.subheadline)
                            }
                        }
                        .onDelete { offsets in
                            vm.deleteVIVEEMemory(at: offsets)
                        }
                    }
                }
            }
            .navigationTitle("\(vm.viveeState.displayName) 備忘筆記")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}

// MARK: - 7. BW1300 Hardware-Accelerated RTSP Live Preview Viewfinder

struct GlassesRTSPLivePreviewView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        GlassesRTSPLivePreviewContent(
            vm: vm,
            engine: vm.rtspEngine,
            phoneCamera: vm.phoneCamera,
            ble: vm.ble,
            voice: vm.voice
        )
    }
}

private struct GlassesRTSPLivePreviewContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var engine: GlassesRTSPLiveEngine
    @ObservedObject var phoneCamera: PhoneLiveCameraEngine
    @ObservedObject var ble: GlassesBLEManager
    @ObservedObject var voice: VoiceAssistantService
    @Environment(\.scenePhase) private var scenePhase

    @State private var fillScreen = true
    @AppStorage("bw1300.ios.rtspRotationDegrees") private var rotationDegrees: Int = 270
    @State private var localWiFiIP: String? = BWNovatekClient.localWiFiIPv4Address()
    @State private var isWakingHotspot = false
    @State private var wakeFeedback: String?
    @State private var showTopicDrawer = false
    @State private var customLiveTopicText = ""

    private var isPhoneMode: Bool {
        vm.livePreviewUsePhoneCamera
    }

    private var hasLiveFrame: Bool {
        isPhoneMode ? phoneCamera.hasReceivedFrame : engine.hasReceivedFrame
    }

    private var isOnGlassesSubnet: Bool {
        localWiFiIP?.hasPrefix("192.168.1.") == true
    }

    private var elapsedFormatted: String {
        let mins = engine.elapsedSeconds / 60
        let secs = engine.elapsedSeconds % 60
        return String(format: "%02d:%02d", mins, secs)
    }

    private var showLiveAICard: Bool {
        voice.isListening || vm.isLiveRTSPAsking || vm.liveRTSPLastReply != nil || vm.liveRTSPLastError != nil
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            // Dual-source hardware-accelerated live viewport (iPhone Camera OR BW1300 RTSP)
            Group {
                if isPhoneMode {
                    PhoneCameraPreviewLayerView(session: phoneCamera.session, fillScreen: fillScreen)
                        .ignoresSafeArea()
                } else {
                    GeometryReader { geo in
                        let isQuarterTurn = (rotationDegrees % 180) != 0
                        let targetW = isQuarterTurn ? geo.size.height : geo.size.width
                        let targetH = isQuarterTurn ? geo.size.width : geo.size.height
                        RTSPVideoDisplayView(engine: engine, fillScreen: fillScreen)
                            .frame(width: targetW, height: targetH)
                            .rotationEffect(.degrees(Double(rotationDegrees)))
                            .position(x: geo.size.width * 0.5, y: geo.size.height * 0.5)
                    }
                    .ignoresSafeArea()
                }
            }
            .onTapGesture {
                withAnimation(.easeInOut(duration: 0.2)) {
                    if showTopicDrawer {
                        showTopicDrawer = false
                    } else {
                        fillScreen.toggle()
                    }
                }
            }

            // Guided connection card (glasses mode) or camera error card (iPhone mode)
            if !isPhoneMode && !engine.hasReceivedFrame {
                connectionOverlayCard
                    .padding(.horizontal, 24)
            } else if isPhoneMode, let camErr = phoneCamera.errorMessage {
                phoneCameraErrorCard(camErr)
                    .padding(.horizontal, 24)
            }

            // Minimal Pure Viewfinder HUD (Topic drawer stays hidden until tapped!)
            VStack(spacing: 0) {
                topHUDBar
                if hasLiveFrame {
                    liveVisionModeBar
                        .padding(.top, 10)
                }
                if !isPhoneMode && engine.elapsedSeconds >= 120 {
                    thermalWarningBanner
                        .padding(.top, 8)
                }
                if let toast = vm.rtspSnapshotFeedback {
                    Text(toast)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                        .background(Color.black.opacity(0.72), in: Capsule())
                        .padding(.top, 10)
                        .transition(.opacity)
                }
                Spacer()
                if showLiveAICard {
                    liveAIAnswerCard
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                if hasLiveFrame && showTopicDrawer {
                    liveTopicDrawer
                        .padding(.horizontal, 14)
                        .padding(.bottom, 10)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }
                bottomControlDeck
            }
        }
        .preferredColorScheme(.dark)
        .onAppear {
            if isPhoneMode {
                phoneCamera.start()
            } else {
                refreshNetworkAndAutoConnect()
            }
        }
        .onChange(of: scenePhase) { _, newPhase in
            if newPhase == .active {
                if isPhoneMode {
                    if !phoneCamera.isRunning {
                        phoneCamera.start()
                    }
                } else {
                    refreshNetworkAndAutoConnect()
                }
            }
        }
        .onDisappear {
            phoneCamera.stop()
            vm.stopRTSPLiveStream(alsoStopHotspot: false)
        }
    }

    private func switchCameraSource(toPhone: Bool) {
        guard vm.livePreviewUsePhoneCamera != toPhone else { return }
        vm.stopLiveRTSPProactiveChat()
        withAnimation(.easeInOut(duration: 0.2)) {
            vm.livePreviewUsePhoneCamera = toPhone
        }
        if toPhone {
            vm.stopRTSPLiveStream(alsoStopHotspot: false)
            phoneCamera.start()
        } else {
            phoneCamera.stop()
            refreshNetworkAndAutoConnect()
        }
    }

    private func phoneCameraErrorCard(_ message: String) -> some View {
        VStack(spacing: 14) {
            Image(systemName: "camera.fill")
                .font(.system(size: 38))
                .foregroundStyle(.orange)
            Text("無法開啟 iPhone 相機")
                .font(.title3.weight(.bold))
                .foregroundStyle(.white)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.82))
                .multilineTextAlignment(.center)
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    UIApplication.shared.open(url)
                }
            } label: {
                Label("前往 iOS 設定開啟權限", systemImage: "gear")
                    .font(.body.weight(.semibold))
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 10)
            }
            .buttonStyle(.borderedProminent)
            .tint(.blue)
        }
        .padding(22)
        .background(Color.black.opacity(0.75), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var liveVisionModeBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 9) {
                // 1. Collapsible Topic Drawer Toggle (keeps viewfinder pure & minimal until needed!)
                Button {
                    withAnimation(.spring(duration: 0.24)) {
                        showTopicDrawer.toggle()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: showTopicDrawer ? "chevron.down" : "text.bubble.fill")
                            .font(.footnote.weight(.bold))
                        Text("話題")
                            .font(.footnote.weight(.bold))
                    }
                    .foregroundStyle(showTopicDrawer ? .black : .white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        showTopicDrawer ? Color.white : Color.blue.opacity(0.72),
                        in: Capsule()
                    )
                }
                .buttonStyle(.plain)

                // 2. Proactive Auto-Chat Toggle
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        vm.toggleLiveRTSPProactiveChat(rotationDegrees: rotationDegrees)
                    }
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(vm.isLiveRTSPProactiveEnabled ? Color.green : Color.yellow)
                            .frame(width: 7, height: 7)
                        Text(vm.isLiveRTSPProactiveEnabled ? "主動開聊中" : "主動開聊")
                            .font(.footnote.weight(.bold))
                    }
                    .foregroundStyle(vm.isLiveRTSPProactiveEnabled ? .black : .white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(
                        vm.isLiveRTSPProactiveEnabled ? Color.yellow : Color.black.opacity(0.58),
                        in: Capsule()
                    )
                    .overlay(
                        Capsule()
                            .stroke(Color.yellow.opacity(vm.isLiveRTSPProactiveEnabled ? 0 : 0.45), lineWidth: 1)
                    )
                }
                .buttonStyle(.plain)

                // 3. Five Vision Modes with large comfortable touch targets
                ForEach(BWGeminiVisionMode.allCases) { mode in
                    let selected = vm.selectedVisionMode == mode
                    Button {
                        withAnimation(.easeInOut(duration: 0.18)) {
                            vm.selectedVisionMode = mode
                        }
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: mode.systemImage)
                                .font(.footnote.weight(.bold))
                            Text(mode.shortTitle)
                                .font(.footnote.weight(.semibold))
                        }
                        .foregroundStyle(selected ? .black : .white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 9)
                        .background(
                            selected ? Color.white : Color.black.opacity(0.56),
                            in: Capsule()
                        )
                        .overlay(
                            Capsule()
                                .stroke(Color.white.opacity(selected ? 0 : 0.24), lineWidth: 1)
                        )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private var liveTopicDrawer: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("主動提話題（\(vm.selectedVisionMode.shortTitle)）", systemImage: "text.bubble.fill")
                    .font(.footnote.weight(.bold))
                    .foregroundStyle(.white)
                Spacer()
                Button {
                    withAnimation(.spring(duration: 0.22)) {
                        showTopicDrawer = false
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 32, height: 32)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }

            // Enlarged 1-tap mode topic chips
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 9) {
                    ForEach(vm.selectedVisionMode.liveTopicChips) { chip in
                        Button {
                            withAnimation(.easeOut(duration: 0.18)) {
                                showTopicDrawer = false
                            }
                            Task {
                                await vm.askLiveRTSPWithGemini(
                                    question: chip.prompt,
                                    rotationDegrees: rotationDegrees
                                )
                            }
                        } label: {
                            Text(chip.label)
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.white.opacity(0.16), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .disabled(vm.isLiveRTSPAsking)
                    }
                }
            }

            // Comfortable custom topic input field + large send button
            HStack(spacing: 10) {
                TextField("輸入想聊的話題或問題...", text: $customLiveTopicText)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .submitLabel(.send)
                    .onSubmit {
                        sendCustomLiveTopic()
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 11)
                    .background(Color.white.opacity(0.14), in: Capsule())

                Button {
                    sendCustomLiveTopic()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 38))
                        .foregroundStyle(
                            customLiveTopicText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.isLiveRTSPAsking
                                ? Color.white.opacity(0.35)
                                : Color.green
                        )
                }
                .buttonStyle(.plain)
                .disabled(customLiveTopicText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || vm.isLiveRTSPAsking)
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.82), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.20), lineWidth: 1)
        )
    }

    private func sendCustomLiveTopic() {
        let text = customLiveTopicText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !vm.isLiveRTSPAsking else { return }
        customLiveTopicText = ""
        showTopicDrawer = false
        Task {
            await vm.askLiveRTSPWithGemini(question: text, rotationDegrees: rotationDegrees)
        }
    }

    private var liveAIAnswerCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                if voice.isListening {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 9, height: 9)
                    Text("聆聽中（停頓即送出）")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                } else if vm.isLiveRTSPAsking {
                    ProgressView()
                        .tint(.white)
                        .controlSize(.small)
                    Text(isPhoneMode ? "iPhone 相機分析中・\(vm.selectedVisionMode.shortTitle)..." : "4G/5G 同步詢問・\(vm.selectedVisionMode.shortTitle)...")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                } else {
                    Image(systemName: vm.selectedVisionMode.systemImage)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.yellow)
                    Text(vm.selectedVisionMode.shortTitle)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.white)
                    if let badge = vm.liveRTSPTransportBadge {
                        Text(badge)
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 3)
                            .background(Color.green.opacity(0.22), in: Capsule())
                    }
                }

                Spacer()

                if let reply = vm.liveRTSPLastReply, !vm.isLiveRTSPAsking && !voice.isListening {
                    Button {
                        if voice.isSpeaking {
                            voice.stopSpeaking()
                        } else {
                            let pitch: Float = (vm.selectedVisionMode == .playfulDebate) ? vm.viveeState.persona.pitch : 1.0
                            voice.speak(reply, pitchMultiplier: pitch)
                        }
                    } label: {
                        Image(systemName: voice.isSpeaking ? "speaker.slash.fill" : "speaker.wave.2.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(voice.isSpeaking ? .orange : .white)
                            .frame(width: 38, height: 38)
                            .background(Color.white.opacity(0.16), in: Circle())
                    }
                    .buttonStyle(.plain)
                }

                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        if voice.isListening {
                            _ = voice.stopListening()
                            voice.onAutoCommitTranscript = nil
                        }
                        vm.clearLiveRTSPConversation()
                    }
                } label: {
                    Image(systemName: "xmark")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(.white.opacity(0.85))
                        .frame(width: 38, height: 38)
                        .background(Color.white.opacity(0.14), in: Circle())
                }
                .buttonStyle(.plain)
            }

            if voice.isListening {
                Text(voice.liveTranscript.isEmpty ? "請直接說出你的問題（例如：這是什麼？用英文形容它）..." : voice.liveTranscript)
                    .font(.body)
                    .foregroundStyle(.white.opacity(0.95))
                    .lineLimit(3)
            } else if let err = vm.liveRTSPLastError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.orange)
                Button {
                    Task { await vm.captureRTSPFrame(saveToPhotos: true, openInGemini: true, rotationDegrees: rotationDegrees) }
                } label: {
                    Label("改為截圖進入完整對話", systemImage: "arrow.triangle.2.circlepath")
                        .font(.footnote.weight(.semibold))
                }
                .buttonStyle(.borderedProminent)
                .tint(.orange)
                .controlSize(.regular)
            } else if let reply = vm.liveRTSPLastReply {
                ScrollView {
                    Text(reply)
                        .font(.body)
                        .foregroundStyle(.white)
                        .lineSpacing(4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 148)

                HStack {
                    Spacer()
                    Button {
                        Task { await vm.captureRTSPFrame(saveToPhotos: true, openInGemini: true, rotationDegrees: rotationDegrees) }
                    } label: {
                        Label("存這張圖進完整對話", systemImage: "arrow.up.right.square")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.88))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .padding(14)
        .background(Color.black.opacity(0.78), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 22, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private var topHUDBar: some View {
        VStack(spacing: 6) {
            HStack(spacing: 8) {
                Button {
                    phoneCamera.stop()
                    vm.stopRTSPLiveStream(alsoStopHotspot: false)
                    vm.showRTSPLivePreview = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 40, height: 40)
                        .background(Color.black.opacity(0.52), in: Circle())
                }
                .buttonStyle(.plain)

                Spacer(minLength: 4)

                // 1-Tap Dual Lens Switcher: BW1300 Glasses ⇄ iPhone Camera
                HStack(spacing: 3) {
                    Button {
                        switchCameraSource(toPhone: false)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "eyeglasses")
                                .font(.caption.weight(.bold))
                            Text("眼鏡")
                                .font(.footnote.weight(.bold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(!isPhoneMode ? .black : .white.opacity(0.88))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(!isPhoneMode ? Color.white : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)

                    Button {
                        switchCameraSource(toPhone: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "iphone")
                                .font(.caption.weight(.bold))
                            Text("手機")
                                .font(.footnote.weight(.bold))
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(isPhoneMode ? .black : .white.opacity(0.88))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(isPhoneMode ? Color.white : Color.clear, in: Capsule())
                    }
                    .buttonStyle(.plain)
                }
                .padding(3)
                .background(Color.black.opacity(0.62), in: Capsule())
                .overlay(
                    Capsule().stroke(Color.white.opacity(0.20), lineWidth: 1)
                )

                Spacer(minLength: 4)

                HStack(spacing: 6) {
                    if !isPhoneMode {
                        Button {
                            withAnimation(.easeInOut(duration: 0.2)) {
                                rotationDegrees = (rotationDegrees + 90) % 360
                            }
                        } label: {
                            Image(systemName: "rotate.right")
                                .font(.system(size: 16, weight: .semibold))
                                .foregroundStyle(.white)
                                .frame(width: 38, height: 38)
                                .background(Color.black.opacity(0.52), in: Circle())
                        }
                        .buttonStyle(.plain)
                    }

                    Button {
                        withAnimation(.easeInOut(duration: 0.2)) {
                            fillScreen.toggle()
                        }
                    } label: {
                        Image(systemName: fillScreen ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: isPhoneMode ? 40 : 38, height: isPhoneMode ? 40 : 38)
                            .background(Color.black.opacity(0.52), in: Circle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 10)

            if isPhoneMode {
                HStack(spacing: 6) {
                    Circle()
                        .fill(phoneCamera.isRunning ? Color.green : Color.orange)
                        .frame(width: 7, height: 7)
                    Text(phoneCamera.isFrontCamera ? "iPhone 前鏡頭" : "iPhone 主鏡頭")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.92))
                        .lineLimit(1)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.48), in: Capsule())
            } else if engine.state == .streaming {
                HStack(spacing: 8) {
                    Circle()
                        .fill(Color.red)
                        .frame(width: 7, height: 7)
                    Text("LIVE · \(engine.currentFPS) fps · \(engine.transportModeLabel)")
                    if !engine.videoDimensionsText.isEmpty {
                        Text(engine.videoDimensionsText)
                    }
                    Text(elapsedFormatted)
                }
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(1)
                .minimumScaleFactor(0.82)
                .padding(.horizontal, 12)
                .padding(.vertical, 4)
                .background(Color.black.opacity(0.45), in: Capsule())
            }
        }
    }

    private var thermalWarningBanner: some View {
        HStack(spacing: 6) {
            Image(systemName: "thermometer.high")
                .foregroundStyle(.orange)
            Text("連續直播已超過 2 分鐘，請留意眼鏡鏡腳溫度")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 7)
        .background(Color.orange.opacity(0.35), in: Capsule())
    }

    private var connectionOverlayCard: some View {
        VStack(spacing: 16) {
            if engine.state == .connecting || (engine.state == .streaming && !engine.hasReceivedFrame) {
                ProgressView()
                    .tint(.white)
                    .scaleEffect(1.3)
                Text(engine.state == .streaming ? "已連線，等待眼鏡傳送首張影像..." : engine.statusText)
                    .font(.body.weight(.medium))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                if !engine.diagnosticText.isEmpty {
                    Text(engine.diagnosticText)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.72))
                        .multilineTextAlignment(.center)
                }
                Button {
                    localWiFiIP = BWNovatekClient.localWiFiIPv4Address()
                    Task { await vm.startRTSPLiveStream(forceResetLiveView: true) }
                } label: {
                    Label("強制重設並重連", systemImage: "arrow.clockwise")
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 18)
                        .padding(.vertical, 10)
                }
                .buttonStyle(.bordered)
                .tint(.white)
                .padding(.top, 4)
            } else {
                Image(systemName: "eyeglasses")
                    .font(.system(size: 40))
                    .foregroundStyle(.white)

                Text("BW1300 即時觀景窗")
                    .font(.title3.weight(.bold))
                    .foregroundStyle(.white)

                Text(
                    isOnGlassesSubnet
                        ? "已偵測到眼鏡 Wi-Fi（\(localWiFiIP ?? "")），點下方立即開始串流。"
                        : "請先喚醒眼鏡直播熱點，並將 iPhone Wi-Fi 連上 \(ble.discoveredSSID ?? vm.fallbackSSID)（目前：\(localWiFiIP ?? "未連上眼鏡 Wi-Fi")）。"
                )
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.80))
                .multilineTextAlignment(.center)

                if case .failed(let msg) = engine.state {
                    Text(msg)
                        .font(.footnote)
                        .foregroundStyle(.orange)
                        .multilineTextAlignment(.center)
                }

                if !engine.diagnosticText.isEmpty {
                    Text(engine.diagnosticText)
                        .font(.caption.monospaced())
                        .foregroundStyle(.white.opacity(0.62))
                        .multilineTextAlignment(.center)
                }

                if let wakeFeedback {
                    Text(wakeFeedback)
                        .font(.footnote)
                        .foregroundStyle(.green)
                        .multilineTextAlignment(.center)
                }

                VStack(spacing: 12) {
                    if !isOnGlassesSubnet {
                        Button {
                            Task {
                                isWakingHotspot = true
                                defer { isWakingHotspot = false }
                                do {
                                    let ssid = try await ble.wakeLivePreviewWiFi(
                                        devicePrefix: vm.bleDevicePrefix,
                                        fallbackSSID: vm.fallbackSSID
                                    )
                                    wakeFeedback = "已喚醒直播熱點：\(ssid)，請點下方連上 Wi-Fi"
                                } catch {
                                    wakeFeedback = error.localizedDescription
                                }
                            }
                        } label: {
                            HStack(spacing: 8) {
                                if isWakingHotspot {
                                    ProgressView().tint(.white).controlSize(.small)
                                } else {
                                    Image(systemName: "dot.radiowaves.left.and.right")
                                }
                                Text("1. 喚醒眼鏡直播熱點")
                                    .font(.body.weight(.semibold))
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                        }
                        .buttonStyle(.borderedProminent)
                        .tint(.blue)
                        .disabled(isWakingHotspot)

                        Button {
                            if let url = URL(string: UIApplication.openSettingsURLString) {
                                UIApplication.shared.open(url)
                            }
                        } label: {
                            Label("2. 開啟 iPhone Wi-Fi 設定", systemImage: "wifi")
                                .font(.body.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                        }
                        .buttonStyle(.bordered)
                        .tint(.white)
                    }

                    Button {
                        localWiFiIP = BWNovatekClient.localWiFiIPv4Address()
                        let shouldReset: Bool
                        if case .failed = engine.state {
                            shouldReset = true
                        } else {
                            shouldReset = false
                        }
                        Task { await vm.startRTSPLiveStream(forceResetLiveView: shouldReset) }
                    } label: {
                        Label(isOnGlassesSubnet ? "立即開始觀看" : "已連上，立即開始觀看", systemImage: "play.fill")
                            .font(.body.weight(.bold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)

                    Button {
                        switchCameraSource(toPhone: true)
                    } label: {
                        Label("免連眼鏡，改用 iPhone 相機", systemImage: "camera.fill")
                            .font(.subheadline.weight(.semibold))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 10)
                    }
                    .buttonStyle(.bordered)
                    .tint(.cyan)
                }
            }
        }
        .padding(22)
        .background(Color.white.opacity(0.11), in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 26, style: .continuous)
                .stroke(Color.white.opacity(0.18), lineWidth: 1)
        )
    }

    private var bottomControlDeck: some View {
        HStack(spacing: 0) {
            // 1. Save crisp HD live snapshot to iPhone Photos (56pt large tap target)
            Button {
                Task { await vm.captureRTSPFrame(saveToPhotos: true, openInGemini: false, rotationDegrees: rotationDegrees) }
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: "square.and.arrow.down")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(hasLiveFrame ? .white : .white.opacity(0.35))
                        .frame(width: 56, height: 56)
                        .background(Color.white.opacity(0.16), in: Circle())
                    Text("存相簿")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white.opacity(0.9))
                }
            }
            .buttonStyle(.plain)
            .disabled(!hasLiveFrame)

            Spacer(minLength: 8)

            // 2. Main Hero Shutter: Instant 1-tap Live Look & Speak (76pt large thumb target!)
            Button {
                Task { await vm.askLiveRTSPWithGemini(question: nil, rotationDegrees: rotationDegrees) }
            } label: {
                VStack(spacing: 6) {
                    ZStack {
                        Circle()
                            .stroke(Color.white, lineWidth: 3.5)
                            .frame(width: 76, height: 76)
                        Circle()
                            .fill(hasLiveFrame ? Color.white : Color.white.opacity(0.3))
                            .frame(width: 62, height: 62)
                        if vm.isLiveRTSPAsking {
                            ProgressView()
                                .tint(.black)
                        } else {
                            Image(systemName: vm.selectedVisionMode.systemImage)
                                .font(.system(size: 25, weight: .bold))
                                .foregroundStyle(.black)
                        }
                    }
                    Text("看眼前問")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .disabled(!hasLiveFrame || vm.isLiveRTSPAsking)

            Spacer(minLength: 8)

            // 3. Live Voice Question (60pt large prominent mic button!)
            Button {
                Task { await vm.toggleLiveRTSPVoiceQuestion(rotationDegrees: rotationDegrees) }
            } label: {
                VStack(spacing: 6) {
                    Image(systemName: voice.isListening ? "waveform" : "mic.fill")
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 60, height: 60)
                        .background(
                            voice.isListening ? Color.red : Color.blue.opacity(hasLiveFrame ? 0.85 : 0.28),
                            in: Circle()
                        )
                    Text(voice.isListening ? "送出" : "語音問")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
            .buttonStyle(.plain)
            .disabled(!hasLiveFrame || vm.isLiveRTSPAsking)

            Spacer(minLength: 8)

            // 4. Phone mode: Flip Camera; Glasses mode: Stop Hotspot / Reconnect (56pt large tap target)
            if isPhoneMode {
                Button {
                    phoneCamera.flipCamera()
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: "camera.rotate.fill")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 56, height: 56)
                            .background(Color.white.opacity(0.16), in: Circle())
                        Text(phoneCamera.isFrontCamera ? "切主鏡" : "切前鏡")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .buttonStyle(.plain)
            } else {
                Button {
                    if engine.state == .streaming {
                        vm.stopRTSPLiveStream(alsoStopHotspot: true)
                        vm.showRTSPLivePreview = false
                    } else {
                        localWiFiIP = BWNovatekClient.localWiFiIPv4Address()
                        Task { await vm.startRTSPLiveStream(forceResetLiveView: true) }
                    }
                } label: {
                    VStack(spacing: 6) {
                        Image(systemName: engine.state == .streaming ? "stop.fill" : "arrow.clockwise")
                            .font(.system(size: 21, weight: .semibold))
                            .foregroundStyle(engine.state == .streaming ? .red : .white)
                            .frame(width: 56, height: 56)
                            .background(Color.white.opacity(0.16), in: Circle())
                        Text(engine.state == .streaming ? "關熱點" : "重連")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.9))
                    }
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 16)
        .padding(.bottom, 24)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(
                colors: [Color.black.opacity(0.0), Color.black.opacity(0.84)],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea(edges: .bottom)
        )
    }

    private func refreshNetworkAndAutoConnect() {
        localWiFiIP = BWNovatekClient.localWiFiIPv4Address()
        guard isOnGlassesSubnet else { return }
        switch engine.state {
        case .idle, .failed:
            Task { await vm.startRTSPLiveStream() }
        case .connecting, .streaming:
            break
        }
    }
}

private struct RTSPVideoDisplayView: UIViewRepresentable {
    let engine: GlassesRTSPLiveEngine
    let fillScreen: Bool

    func makeUIView(context: Context) -> SampleBufferHostView {
        let view = SampleBufferHostView()
        view.backgroundColor = .black
        view.displayLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        engine.displayLayer = view.displayLayer
        return view
    }

    func updateUIView(_ uiView: SampleBufferHostView, context: Context) {
        uiView.displayLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        if engine.displayLayer !== uiView.displayLayer {
            engine.displayLayer = uiView.displayLayer
        }
    }

    final class SampleBufferHostView: UIView {
        override class var layerClass: AnyClass {
            AVSampleBufferDisplayLayer.self
        }

        var displayLayer: AVSampleBufferDisplayLayer {
            layer as! AVSampleBufferDisplayLayer
        }
    }
}

private struct PhoneCameraPreviewLayerView: UIViewRepresentable {
    let session: AVCaptureSession
    var fillScreen: Bool = true

    func makeUIView(context: Context) -> PreviewHostView {
        let view = PreviewHostView()
        view.backgroundColor = .black
        view.previewLayer.session = session
        view.previewLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
        return view
    }

    func updateUIView(_ uiView: PreviewHostView, context: Context) {
        if uiView.previewLayer.session !== session {
            uiView.previewLayer.session = session
        }
        uiView.previewLayer.videoGravity = fillScreen ? .resizeAspectFill : .resizeAspect
    }

    final class PreviewHostView: UIView {
        override class var layerClass: AnyClass {
            AVCaptureVideoPreviewLayer.self
        }

        var previewLayer: AVCaptureVideoPreviewLayer {
            layer as! AVCaptureVideoPreviewLayer
        }
    }
}

// MARK: - 7. R9 MapKit Explorer View (Native iOS 17 MapKit + Local Footprint & AI Missions)

struct ExplorerMapSheetView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        ExplorerMapContent(vm: vm, explorer: vm.explorer, voice: vm.voice, isEmbedded: false)
    }
}

private struct ExplorerMapContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var explorer: ExplorerLocationManager
    @ObservedObject var voice: VoiceAssistantService
    var isEmbedded: Bool = false

    @State private var cameraPosition: MapCameraPosition = .userLocation(fallback: .automatic)
    @State private var showHistorySheet = false
    @State private var showExplorerCamera = false
    @State private var showPinPrompt = false
    @State private var pinDraftTitle = ""
    @State private var pinDraftNote = ""
    @State private var selectedPin: ExplorerMemoryPin?
    @State private var showCompanionBubble = true
    @State private var preferPetReactionText = false
    @State private var mapHeartBurst = false

    private var companionAura: Color {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return Color(red: 0.95, green: 0.62, blue: 0.14)
        case .auroraCyan: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .nebulaViolet: return Color(red: 0.54, green: 0.42, blue: 0.98)
        case .sakuraPink: return Color(red: 0.96, green: 0.44, blue: 0.68)
        case .javisBlue: return Color(red: 0.16, green: 0.42, blue: 0.96)
        }
    }

    private var companionAuraUIColor: UIColor {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return UIColor(red: 0.96, green: 0.64, blue: 0.15, alpha: 1.0)
        case .auroraCyan: return UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        case .nebulaViolet: return UIColor(red: 0.54, green: 0.42, blue: 0.98, alpha: 1.0)
        case .sakuraPink: return UIColor(red: 0.96, green: 0.44, blue: 0.68, alpha: 1.0)
        case .javisBlue: return UIColor(red: 0.16, green: 0.42, blue: 0.96, alpha: 1.0)
        }
    }

    private var explorerEVEMood: VIVEEMood {
        if vm.isExplorerAIThinking || vm.isCapturingBLEPhoto { return .think }
        if voice.isSpeaking { return .speak }
        if vm.viveeMood == .dizzy || vm.viveeMood == .happy || vm.viveeMood == .curious {
            return vm.viveeMood
        }
        if explorer.trackingState == .recording { return .happy }
        return vm.viveeMood
    }

    private var activeCompanionBubbleText: String {
        if vm.isExplorerAIThinking {
            return "正在觀察周圍，幫你想一個有趣的探索任務…"
        }
        if preferPetReactionText {
            return vm.viveeBubble
        }
        if let mission = vm.explorerAIMission, !mission.isEmpty {
            return mission
        }
        if explorer.trackingState == .recording {
            return "正跟著你一起探索！看到有趣的事物隨時拍給我看～"
        }
        return "準備好和我一起探索了嗎？點我互動，或按下方「任務」出發！"
    }

    var body: some View {
        ZStack {
            Map(position: $cameraPosition) {
                UserAnnotation()

                // Unlocked ~100 m geographic cells (local fog-clearing exploration footprint)
                ForEach(explorer.exploredCells, id: \.self) { cell in
                    MapCircle(center: cell.centerCoordinate, radius: 55)
                        .stroke(Color.teal.opacity(0.42), lineWidth: 1)
                        .foregroundStyle(Color.teal.opacity(0.22))
                }

                // Saved walking routes
                ForEach(explorer.savedSessions) { session in
                    if session.coordinates.count >= 2 {
                        MapPolyline(coordinates: session.coordinates)
                            .stroke(Color.blue.opacity(0.55), lineWidth: 3)
                    }
                }

                // Active live recording route
                if explorer.activeCoordinates.count >= 2 {
                    MapPolyline(coordinates: explorer.activeCoordinates)
                        .stroke(Color.orange, lineWidth: 5)
                }

                // Local memory / photo pins
                ForEach(explorer.pins) { pin in
                    Annotation(pin.title, coordinate: pin.coordinate) {
                        Button {
                            selectedPin = pin
                        } label: {
                            Image(systemName: pin.symbolName)
                                .font(.body.weight(.bold))
                                .foregroundStyle(.white)
                                .frame(width: 32, height: 32)
                                .background(
                                    pin.photoRecordID != nil ? companionAura : Color.teal,
                                    in: Circle()
                                )
                                .overlay(Circle().stroke(Color.white, lineWidth: 2))
                                .shadow(color: .black.opacity(0.25), radius: 4, y: 2)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .mapStyle(.standard(elevation: .realistic))
            .mapControls {
                MapUserLocationButton()
                MapCompass()
                MapScaleView()
            }
            .ignoresSafeArea(edges: isEmbedded ? [] : .bottom)

            VStack(spacing: 6) {
                topExplorerHUD

                Spacer()

                if let pin = selectedPin {
                    selectedPinCard(pin)
                        .padding(.horizontal, 14)
                        .transition(.move(edge: .bottom).combined(with: .opacity))
                }

                floatingEVECompanionRow
                    .padding(.horizontal, 12)

                bottomExplorerDeck
                    .padding(.horizontal, 12)
                    .padding(.bottom, isEmbedded ? 6 : 10)
            }
        }
        .onAppear {
            explorer.requestLocationAccess()
            Task {
                _ = await explorer.resolveCurrentPlaceName()
            }
        }
        .onChange(of: vm.explorerAIMission) { _, newValue in
            if newValue != nil {
                preferPetReactionText = false
                withAnimation(.spring(duration: 0.3)) {
                    showCompanionBubble = true
                }
            }
        }
        .onChange(of: vm.viveeHeartBurstID) { _, _ in
            triggerMapHeartBurst()
        }
        .sheet(isPresented: $showHistorySheet) {
            ExplorerHistorySheet(vm: vm, explorer: explorer)
        }
        .fullScreenCover(isPresented: $showExplorerCamera) {
            QuickCameraPicker { jpegData in
                Task { await vm.captureExplorerPhotoPin(jpegData, sourceLabel: "手機") }
            }
            .ignoresSafeArea()
        }
        .alert("新增探索打卡", isPresented: $showPinPrompt) {
            TextField("地點或標題（可留空自動帶入）", text: $pinDraftTitle)
            TextField("隨手記一句心得", text: $pinDraftNote)
            Button("取消", role: .cancel) {
                pinDraftTitle = ""
                pinDraftNote = ""
            }
            Button("打卡") {
                explorer.dropPin(title: pinDraftTitle, note: pinDraftNote)
                pinDraftTitle = ""
                pinDraftNote = ""
            }
        } message: {
            Text("標記只儲存在你的 iPhone 本機，不會自動上傳。")
        }
    }

    private func triggerMapHeartBurst() {
        withAnimation(.spring(duration: 0.28)) {
            mapHeartBurst = true
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 850_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.32)) {
                mapHeartBurst = false
            }
        }
    }

    private var topExplorerHUD: some View {
        HStack(spacing: 8) {
            Button {
                if isEmbedded {
                    vm.showExplorerMap = true
                } else {
                    vm.showExplorerMap = false
                }
            } label: {
                Image(systemName: isEmbedded ? "arrow.up.left.and.arrow.down.right" : "xmark")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
                Circle()
                    .fill(explorer.trackingState == .recording ? Color.orange : Color.teal)
                    .frame(width: 8, height: 8)
                Text("\(explorer.explorerRankTitle) · \(explorer.totalExploredCells) 格 · \(String(format: "%.2f", explorer.combinedDistanceKm)) km")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.76)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(.ultraThinMaterial, in: Capsule())
            .shadow(color: .black.opacity(0.12), radius: 5, y: 2)

            Spacer(minLength: 4)

            Button {
                showHistorySheet = true
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.primary)
                    .frame(width: 36, height: 36)
                    .background(.ultraThinMaterial, in: Circle())
                    .shadow(color: .black.opacity(0.12), radius: 5, y: 2)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
    }

    /// True 3D Transparent Floating EVE Companion perched directly over the Map with a collapsible speech bubble!
    private var floatingEVECompanionRow: some View {
        HStack(alignment: .bottom, spacing: 6) {
            ZStack(alignment: .bottom) {
                VIVEESceneKit3DView(
                    mood: explorerEVEMood,
                    accentUIColor: companionAuraUIColor,
                    accessory: vm.viveeState.activeAccessory,
                    isBusy: vm.isExplorerAIThinking || voice.isSpeaking,
                    motionEnabled: false,
                    airPodsMotionEnabled: vm.viveeState.isAirPodsMotionEnabled,
                    compactCompanionMode: true,
                    onTapPet: {
                        preferPetReactionText = true
                        withAnimation(.spring(duration: 0.28)) {
                            showCompanionBubble = true
                        }
                        vm.petVIVEEHead()
                    },
                    onGentlePet: {
                        preferPetReactionText = true
                        withAnimation(.spring(duration: 0.28)) {
                            showCompanionBubble = true
                        }
                        vm.gentlePetVIVEE()
                    },
                    onSpinDizzy: {
                        preferPetReactionText = true
                        withAnimation(.spring(duration: 0.28)) {
                            showCompanionBubble = true
                        }
                        vm.makeVIVEEDizzy()
                    },
                    onShakeDevice: { _ in },
                    onPeekOut: {}
                )
                .frame(width: 96, height: 96)
                .shadow(color: .black.opacity(0.24), radius: 7, y: 4)

                Text("Lv.\(vm.viveeState.level)")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .background(.ultraThinMaterial, in: Capsule())
                    .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                    .offset(y: 2)
                    .allowsHitTesting(false)

                if mapHeartBurst {
                    HStack(spacing: 10) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 13))
                            .foregroundStyle(.pink)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(companionAura)
                    }
                    .offset(y: -82)
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.5).combined(with: .opacity),
                        removal: .offset(y: -16).combined(with: .opacity)
                    ))
                    .allowsHitTesting(false)
                }
            }
            .frame(width: 96, height: 98)

            if showCompanionBubble && selectedPin == nil {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        Text(vm.viveeState.displayName)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)

                        if let place = explorer.currentPlaceSummary {
                            Text(place)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }

                        Spacer(minLength: 2)

                        Button {
                            if voice.isSpeaking {
                                voice.stopSpeaking()
                            } else {
                                voice.speak(activeCompanionBubbleText, pitchMultiplier: vm.viveeState.persona.pitch)
                            }
                        } label: {
                            Image(systemName: voice.isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                                .font(.system(size: 11, weight: .bold))
                                .foregroundStyle(voice.isSpeaking ? Color.red : companionAura)
                                .frame(width: 22, height: 22)
                                .background(companionAura.opacity(0.14), in: Circle())
                        }
                        .buttonStyle(.plain)

                        Button {
                            withAnimation(.easeOut(duration: 0.2)) {
                                showCompanionBubble = false
                            }
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 20, height: 20)
                        }
                        .buttonStyle(.plain)
                    }

                    Text(activeCompanionBubbleText)
                        .font(.footnote)
                        .foregroundStyle(.primary)
                        .lineSpacing(2)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 0.8)
                )
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                .padding(.bottom, 6)
                .transition(.scale(scale: 0.9, anchor: .bottomLeading).combined(with: .opacity))
            } else {
                Spacer(minLength: 0)
            }
        }
    }

    private func selectedPinCard(_ pin: ExplorerMemoryPin) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(pin.title, systemImage: pin.symbolName)
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Spacer()
                Button {
                    withAnimation { selectedPin = nil }
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }

            if !pin.note.isEmpty {
                Text(pin.note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(3)
            }

            HStack(spacing: 8) {
                if let recordID = pin.photoRecordID {
                    Button {
                        vm.showExplorerMap = false
                        vm.openRecordInGemini(recordID)
                    } label: {
                        Label("看照片", systemImage: "photo")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.small)
                    .tint(.orange)
                }

                if let gmapsURL = URL(string: "https://www.google.com/maps/search/?api=1&query=\(pin.latitude),\(pin.longitude)") {
                    Button {
                        UIApplication.shared.open(gmapsURL)
                    } label: {
                        Label("Google 導航", systemImage: "arrow.triangle.turn.up.right.diamond")
                            .font(.caption.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }

                Spacer(minLength: 0)

                Button(role: .destructive) {
                    explorer.deletePin(id: pin.id)
                    selectedPin = nil
                } label: {
                    Image(systemName: "trash")
                        .font(.caption)
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            }
        }
        .padding(12)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
    }

    private var bottomExplorerDeck: some View {
        VStack(spacing: 7) {
            if let status = explorer.statusMessage {
                HStack(spacing: 6) {
                    Circle()
                        .fill(explorer.trackingState == .recording ? Color.orange : Color.teal)
                        .frame(width: 6, height: 6)
                    Text(status)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.82)
                    Spacer(minLength: 0)
                }
            }

            // Slim Primary Route Control Row
            HStack(spacing: 8) {
                switch explorer.trackingState {
                case .idle:
                    Button {
                        preferPetReactionText = false
                        vm.startExploringWithCompanion()
                    } label: {
                        Label("帶\(vm.viveeState.displayName)出發", systemImage: "figure.walk")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.82)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)

                case .recording:
                    Button {
                        explorer.pauseExploring()
                    } label: {
                        Label("暫停", systemImage: "pause.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .tint(.orange)

                    Button {
                        explorer.stopAndSaveSession()
                    } label: {
                        Label("儲存足跡", systemImage: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)

                case .paused:
                    Button {
                        explorer.resumeExploring()
                    } label: {
                        Label("繼續", systemImage: "play.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.teal)

                    Button {
                        explorer.stopAndSaveSession()
                    } label: {
                        Label("儲存足跡", systemImage: "stop.fill")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 4)
                    }
                    .buttonStyle(.bordered)
                    .tint(.red)
                }
            }

            // Slim 4-action bar (zero wrapping under Bold Large Dynamic Type)
            HStack(spacing: 6) {
                Button {
                    explorer.refreshOneShotLocation()
                    showPinPrompt = true
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "mappin.and.ellipse")
                            .font(.footnote.weight(.semibold))
                        Text("打卡")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)

                Button {
                    explorer.refreshOneShotLocation()
                    preferPetReactionText = false
                    Task { await vm.captureExplorerGlassesPhotoPin() }
                } label: {
                    VStack(spacing: 2) {
                        if vm.isCapturingBLEPhoto {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "eyeglasses")
                                .font(.footnote.weight(.semibold))
                        }
                        Text("眼鏡")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.isCapturingBLEPhoto || vm.isExplorerAIThinking)

                Button {
                    explorer.refreshOneShotLocation()
                    preferPetReactionText = false
                    showExplorerCamera = true
                } label: {
                    VStack(spacing: 2) {
                        Image(systemName: "camera.fill")
                            .font(.footnote.weight(.semibold))
                        Text("手機")
                            .font(.caption2.weight(.bold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(.primary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.isExplorerAIThinking)

                Button {
                    preferPetReactionText = false
                    withAnimation(.spring(duration: 0.25)) {
                        showCompanionBubble = true
                    }
                    Task { await vm.askGeminiExplorerMission() }
                } label: {
                    VStack(spacing: 2) {
                        if vm.isExplorerAIThinking {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Image(systemName: "sparkles")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(companionAura)
                        }
                        Text("任務")
                            .font(.caption2.weight(.bold))
                            .foregroundStyle(companionAura)
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                    .background(companionAura.opacity(0.14), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
                }
                .buttonStyle(.plain)
                .disabled(vm.isExplorerAIThinking)
            }
        }
        .padding(10)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(0.15), radius: 8, y: 3)
    }
}

private struct ExplorerHistorySheet: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var explorer: ExplorerLocationManager
    @Environment(\.dismiss) private var dismiss
    @State private var explorationDraft: ExplorationCardDraft?
    @State private var showExplorationCard = false
    @State private var confirmClearAll = false

    var body: some View {
        NavigationStack {
            List {
                Section("探索成就（僅儲存在本機）") {
                    LabeledContent("探索稱號", value: explorer.explorerRankTitle)
                    LabeledContent("已解鎖區塊", value: "\(explorer.totalExploredCells) 格")
                    LabeledContent("約涵蓋面積", value: String(format: "%.2f km²", explorer.exploredAreaKm2))
                    LabeledContent("累計里程", value: String(format: "%.2f km", explorer.combinedDistanceKm))
                    LabeledContent("足跡打卡", value: "\(explorer.pins.count) 處")
                }

                Section("匯出與隱私") {
                    ShareLink(
                        item: explorer.buildGPX(),
                        preview: SharePreview("BW1300_Explorer.gpx")
                    ) {
                        Label("匯出全部足跡為 GPX", systemImage: "square.and.arrow.up")
                    }
                    .disabled(explorer.savedSessions.isEmpty && explorer.pins.isEmpty)
                    Button {
                        let formatter = DateFormatter()
                        formatter.locale = Locale(identifier: "zh_Hant_TW")
                        formatter.dateFormat = "yyyy/MM/dd"
                        let today = formatter.string(from: Date())
                        let area = explorer.explorerRankTitle.isEmpty ? "今日探索" : explorer.explorerRankTitle
                        explorationDraft = ExplorationCardDraft(
                            dateText: today,
                            areaText: area,
                            photoIdentifiers: [],
                            activePhotoIndex: 0,
                            route: nil,
                            captionMode: .blank,
                            customCaption: "",
                            selectedTone: .documentary,
                            presetOptions: [:]
                        )
                        showExplorationCard = true
                    } label: {
                        Label("今日探索小卡", systemImage: "sparkles.rectangle.stack")
                    }
                    .disabled(explorer.savedSessions.isEmpty && explorer.pins.isEmpty && explorer.totalExploredCells == 0)

                    Button(role: .destructive) {
                        confirmClearAll = true
                    } label: {
                        Label("清除所有本機探索資料", systemImage: "trash")
                    }
                    .disabled(explorer.savedSessions.isEmpty && explorer.pins.isEmpty && explorer.exploredCells.isEmpty)
                }

                if !explorer.pins.isEmpty {
                    Section("足跡打卡（\(explorer.pins.count)）") {
                        ForEach(explorer.pins) { pin in
                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(pin.title)
                                        .font(.subheadline.weight(.semibold))
                                    Spacer()
                                    Text(pin.createdAt.formatted(date: .abbreviated, time: .shortened))
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if !pin.note.isEmpty {
                                    Text(pin.note)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    explorer.deletePin(id: pin.id)
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }

                Section("路線紀錄（\(explorer.savedSessions.count)）") {
                    if explorer.savedSessions.isEmpty {
                        Text("尚未有路線紀錄。點「開始探索」走走看就能解鎖區域並留下路線！")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(explorer.savedSessions) { session in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(session.title)
                                    .font(.subheadline.weight(.semibold))
                                Text(
                                    String(
                                        format: "%.2f km · 新解鎖 %d 格 · %d 個座標點",
                                        session.distanceMeters / 1000.0,
                                        session.unlockedCellCount,
                                        session.points.count
                                    )
                                )
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                            .swipeActions {
                                Button(role: .destructive) {
                                    explorer.deleteSession(id: session.id)
                                } label: {
                                    Label("刪除", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            .sheet(isPresented: $showExplorationCard) {
                if let draft = explorationDraft {
                    ExplorationCardShareSheet(draft: draft, images: [])
                }
            }
            }
            .navigationTitle("探索日誌")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
            .alert("清除所有本機探索資料？", isPresented: $confirmClearAll) {
                Button("取消", role: .cancel) {}
                Button("全部清除", role: .destructive) {
                    explorer.clearAllData()
                }
            } message: {
                Text("這會刪除 iPhone 上所有已解鎖區域、路線紀錄與打卡標記，且無法復原。")
            }
        }
    }
}

