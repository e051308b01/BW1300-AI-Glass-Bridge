import SwiftUI
import UIKit
import BW1300SharedCore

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

    private let quickPrompts = [
        "這張照片重點是什麼？",
        "請翻譯畫面中的文字",
        "這是什麼東西？",
        "整理畫面中的文字與數字"
    ]

    var body: some View {
        Group {
            if let rec = record {
                VStack(spacing: 0) {
                    ScrollViewReader { proxy in
                        ScrollView {
                            VStack(alignment: .leading, spacing: 14) {
                                photoPreviewCard(rec)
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
                                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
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
                                    .background(.green.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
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
                .background(BWTheme.bgPrimary.ignoresSafeArea())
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
                                    .foregroundStyle(BWTheme.gold)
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
                    .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .frame(maxWidth: .infinity)
                    .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .stroke(BWTheme.stroke, lineWidth: 1)
                    )

                VStack {
                    HStack {
                        HStack(spacing: 5) {
                            Image(systemName: rec.sourceBadge.systemImage)
                                .font(.system(size: 10, weight: .bold))
                            Text("\(rec.sourceBadge.label) ・ \(rec.shortTimeDisplay)")
                                .font(.system(size: 11, weight: .semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: Capsule())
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
                                .background(.black.opacity(0.62), in: Circle())
                        }
                    }
                }
                .padding(10)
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
                            .tint(.black)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "sparkles")
                            .font(.footnote.bold())
                    }
                    Text(vm.isAnalyzing ? "分析中..." : "Gemini 分析")
                        .font(.footnote.weight(.bold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.75)
                }
                .foregroundStyle(.black)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
                .background(BWTheme.gold, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            }
            .buttonStyle(.plain)
            .disabled(vm.isAnalyzing || vm.isAsking)

            Button {
                Task { await vm.runOCR(for: rec.id) }
            } label: {
                HStack(spacing: 4) {
                    if vm.isRunningOCR {
                        ProgressView()
                            .tint(BWTheme.gold)
                            .controlSize(.small)
                    } else {
                        Image(systemName: "text.viewfinder")
                            .font(.footnote)
                    }
                    Text("OCR")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(BWTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(BWTheme.stroke, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(vm.isRunningOCR)

            Button {
                Task { await vm.saveRecordToPhotosLibrary(rec.id) }
            } label: {
                HStack(spacing: 4) {
                    if vm.isSavingToPhotos {
                        ProgressView()
                            .tint(BWTheme.emerald)
                            .controlSize(.small)
                    } else {
                        Image(systemName: rec.isSavedToPhotos ? "checkmark" : "square.and.arrow.down")
                            .font(.footnote.bold())
                    }
                    Text(rec.isSavedToPhotos ? "已存" : "存相簿")
                        .font(.footnote.weight(.semibold))
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                }
                .foregroundStyle(rec.isSavedToPhotos ? BWTheme.emerald : BWTheme.textPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(
                    rec.isSavedToPhotos ? BWTheme.emerald.opacity(0.14) : BWTheme.surface,
                    in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(rec.isSavedToPhotos ? BWTheme.emerald.opacity(0.35) : BWTheme.stroke, lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
            .fixedSize(horizontal: true, vertical: false)
            .disabled(vm.isSavingToPhotos)
        }
    }

    @ViewBuilder
    private func analysisCard(_ analysis: BWAIAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Gemini 場景分析", systemImage: "sparkles")
                    .font(.subheadline.weight(.bold))
                    .foregroundStyle(BWTheme.gold)
                Spacer()
                Button {
                    if voice.isSpeaking {
                        voice.stopSpeaking()
                    } else {
                        voice.speak(analysis.observedDescription)
                    }
                } label: {
                    Label(voice.isSpeaking ? "停止" : "朗讀", systemImage: voice.isSpeaking ? "stop.fill" : "speaker.wave.2.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(voice.isSpeaking ? .red : BWTheme.goldSoft)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(BWTheme.surfaceElevated, in: Capsule())
                }
                .buttonStyle(.plain)
            }

            Text(analysis.observedDescription)
                .font(.subheadline)
                .foregroundStyle(BWTheme.textPrimary)
                .lineSpacing(3)
                .textSelection(.enabled)

            if !analysis.recognizedText.isEmpty {
                Text("畫面文字：" + analysis.recognizedText.joined(separator: " / "))
                    .font(.caption)
                    .foregroundStyle(BWTheme.textSecondary)
                    .textSelection(.enabled)
            }

            if !analysis.unverifiedClaims.isEmpty {
                Text("不確定細節：" + analysis.unverifiedClaims.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(BWTheme.textMuted)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(BWTheme.gold.opacity(0.25), lineWidth: 1)
        )
    }

    @ViewBuilder
    private func ocrCard(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("本機 OCR 文字（\(lines.count) 行）", systemImage: "text.viewfinder")
                .font(.caption.weight(.semibold))
                .foregroundStyle(BWTheme.textSecondary)
            Text(lines.joined(separator: "\n"))
                .font(.caption)
                .foregroundStyle(BWTheme.textPrimary)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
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
                        .foregroundStyle(BWTheme.textPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(BWTheme.surface, in: Capsule())
                        .overlay(
                            Capsule().stroke(BWTheme.stroke, lineWidth: 1)
                        )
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
                            .foregroundStyle(turn.role == .user ? Color.black : BWTheme.textPrimary)
                            .lineSpacing(3)
                            .textSelection(.enabled)
                        if turn.role == .model {
                            Button {
                                voice.speak(turn.text)
                            } label: {
                                Label("耳機朗讀", systemImage: "speaker.wave.2")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(BWTheme.gold)
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(
                        turn.role == .user
                            ? BWTheme.gold
                            : BWTheme.surface,
                        in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                    )
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(turn.role == .user ? Color.clear : BWTheme.stroke, lineWidth: 1)
                    )
                    if turn.role == .model { Spacer(minLength: 40) }
                }
            }

            if vm.isAsking {
                HStack(spacing: 8) {
                    ProgressView()
                        .tint(BWTheme.gold)
                        .controlSize(.small)
                    Text("Gemini 正在回答...")
                        .font(.caption)
                        .foregroundStyle(BWTheme.textSecondary)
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
                        .fill(.red)
                        .frame(width: 8, height: 8)
                    Text(voice.liveTranscript.isEmpty ? "正在聆聽（支援眼鏡麥克風）..." : voice.liveTranscript)
                        .font(.caption)
                        .foregroundStyle(BWTheme.textPrimary)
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
                        .foregroundStyle(voice.isListening ? .red : BWTheme.gold)
                }
                .disabled(vm.isAsking)

                TextField("說或輸入問題問 Gemini...", text: $inputQuestion)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(BWTheme.surfaceElevated, in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendQuestion(rec.id) }
                    .disabled(vm.isAsking)

                Button {
                    sendQuestion(rec.id)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(
                            vm.isAsking || inputQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? BWTheme.textMuted
                                : BWTheme.gold
                        )
                }
                .disabled(vm.isAsking || inputQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(BWTheme.surface)
        .overlay(alignment: .top) {
            Divider().overlay(BWTheme.stroke)
        }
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

// MARK: - Pure Voice / Text Gemini Assistant Sheet (No Photo Required)

struct VoiceGeminiSheetView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        VoiceGeminiSheetContent(vm: vm, voice: vm.voice)
    }
}

private struct VoiceGeminiSheetContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var voice: VoiceAssistantService
    @Environment(\.dismiss) private var dismiss

    @State private var inputText = ""
    @State private var continuousPocketMode = false

    private let starterPrompts = [
        "今天台灣天氣或穿搭建議？",
        "幫我把下一句翻譯成英文",
        "用三句話介紹量子電腦",
        "幫我記一個待辦提醒清單"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 14) {
                            siriTipBanner

                            if vm.voiceChatHistory.isEmpty {
                                emptyStateHeader
                            } else {
                                ForEach(vm.voiceChatHistory) { turn in
                                    HStack {
                                        if turn.role == .user { Spacer(minLength: 40) }
                                        VStack(alignment: .leading, spacing: 6) {
                                            Text(turn.text)
                                                .font(.subheadline)
                                                .foregroundStyle(turn.role == .user ? Color.black : BWTheme.textPrimary)
                                                .lineSpacing(3)
                                                .textSelection(.enabled)
                                            if turn.role == .model {
                                                Button {
                                                    voice.speak(turn.text)
                                                } label: {
                                                    Label("耳機重播", systemImage: "speaker.wave.2")
                                                        .font(.caption2.weight(.semibold))
                                                        .foregroundStyle(BWTheme.gold)
                                                }
                                                .buttonStyle(.borderless)
                                            }
                                        }
                                        .padding(.horizontal, 14)
                                        .padding(.vertical, 10)
                                        .background(
                                            turn.role == .user
                                                ? BWTheme.gold
                                                : BWTheme.surface,
                                            in: RoundedRectangle(cornerRadius: 16, style: .continuous)
                                        )
                                        .overlay(
                                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                                .stroke(turn.role == .user ? Color.clear : BWTheme.stroke, lineWidth: 1)
                                        )
                                        if turn.role == .model { Spacer(minLength: 40) }
                                    }
                                }
                            }

                            if vm.isVoiceAsking {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .tint(BWTheme.gold)
                                        .controlSize(.small)
                                    Text("Gemini 思考中...")
                                        .font(.caption)
                                        .foregroundStyle(BWTheme.textSecondary)
                                }
                                .padding(.vertical, 6)
                            }

                            if let err = vm.lastErrorMessage {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.red.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                            }

                            Color.clear
                                .frame(height: 12)
                                .id("voice-bottom")
                        }
                        .padding(16)
                    }
                    .onChange(of: vm.voiceChatHistory.count) { _, _ in
                        withAnimation {
                            proxy.scrollTo("voice-bottom", anchor: .bottom)
                        }
                    }
                }

                voiceControlDeck
            }
            .background(BWTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("語音問 Gemini")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .onAppear {
                wireVoiceCallbacks()
            }
            .onDisappear {
                continuousPocketMode = false
                voice.onAutoCommitTranscript = nil
                voice.onFinishSpeaking = nil
                voice.resetAudioRoute()
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !vm.voiceChatHistory.isEmpty {
                        Button("新對話") {
                            vm.clearVoiceChat()
                        }
                        .foregroundStyle(BWTheme.gold)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        continuousPocketMode = false
                        voice.resetAudioRoute()
                        dismiss()
                    }
                    .foregroundStyle(BWTheme.gold)
                }
            }
        }
    }

    private var siriTipBanner: some View {
        HStack(spacing: 8) {
            Image(systemName: "waveform.badge.mic")
                .foregroundStyle(BWTheme.indigo)
            Text("想鎖螢幕用眼鏡喊 Siri？到「捷徑」建立「問我的AI」（詳見設定頁）。")
                .font(.caption)
                .foregroundStyle(BWTheme.textSecondary)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 12))
        .overlay(
            RoundedRectangle(cornerRadius: 12)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
    }

    private var emptyStateHeader: some View {
        VStack(spacing: 14) {
            ZStack {
                Circle()
                    .fill(BWTheme.indigo.opacity(0.18))
                    .frame(width: 72, height: 72)
                Image(systemName: "waveform.and.mic")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(BWTheme.indigo)
            }
            .padding(.top, 8)

            Text("免拍照，直接用語音問 Gemini")
                .font(.headline)
                .foregroundStyle(BWTheme.textPrimary)

            Text("開啟「口袋免手持連聊」後，說完停頓 2 秒自動送出、念完自動再聽下一句，手機放口袋也能一路聊。")
                .font(.caption)
                .foregroundStyle(BWTheme.textSecondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 12)

            VStack(spacing: 8) {
                ForEach(starterPrompts, id: \.self) { prompt in
                    Button {
                        Task { await vm.askGeminiVoiceOnly(prompt) }
                    } label: {
                        HStack {
                            Text(prompt)
                                .font(.subheadline)
                                .foregroundStyle(BWTheme.textPrimary)
                            Spacer()
                            Image(systemName: "arrow.up.right")
                                .font(.caption)
                                .foregroundStyle(BWTheme.gold)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14, style: .continuous)
                                .stroke(BWTheme.stroke, lineWidth: 1)
                        )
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
                        .foregroundStyle(continuousPocketMode ? BWTheme.emerald : BWTheme.textSecondary)
                    Text("口袋免手持連聊（停頓 2 秒自動送出）")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(BWTheme.textPrimary)
                }
            }
            .tint(BWTheme.emerald)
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
                        .fill(.red)
                        .frame(width: 8, height: 8)
                    Text(voice.liveTranscript.isEmpty ? voice.statusText : voice.liveTranscript)
                        .font(.subheadline)
                        .foregroundStyle(BWTheme.textPrimary)
                        .lineLimit(3)
                    Spacer()
                }
                .padding(.horizontal, 16)
            }

            HStack(spacing: 14) {
                if voice.isSpeaking {
                    Button {
                        voice.stopSpeaking()
                    } label: {
                        Label("停止朗讀", systemImage: "speaker.slash.fill")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(.red.opacity(0.18), in: Capsule())
                            .foregroundStyle(.red)
                    }
                }

                Button {
                    toggleVoiceAsk()
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                            .font(.title3)
                        Text(voice.isListening ? "說完了，送出" : "按一下開始說話")
                            .font(.headline.weight(.bold))
                    }
                    .foregroundStyle(voice.isListening ? Color.white : Color.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 14)
                    .background(
                        voice.isListening ? Color.red : BWTheme.gold,
                        in: Capsule()
                    )
                }
                .disabled(vm.isVoiceAsking)
            }
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                TextField("也可以直接打字問 Gemini...", text: $inputText)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(BWTheme.surfaceElevated, in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendTypedQuestion() }
                    .disabled(vm.isVoiceAsking)

                Button {
                    sendTypedQuestion()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(
                            vm.isVoiceAsking || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? BWTheme.textMuted
                                : BWTheme.gold
                        )
                }
                .disabled(vm.isVoiceAsking || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .background(BWTheme.surface)
        .overlay(alignment: .top) {
            Divider().overlay(BWTheme.stroke)
        }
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
                guard continuousPocketMode, !voice.isListening, !voice.isSpeaking, !vm.isVoiceAsking else { return }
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
}

// MARK: - Native iPhone Camera Capture Sheet for 2-Second "Look & Ask Gemini"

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

// MARK: - Split-Screen Simultaneous Interpretation View (英 / 韓 / 日 ⇄ 繁中)

struct SimultaneousInterpreterSheetView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        SimultaneousInterpreterContent(vm: vm, interpreter: vm.interpreter)
    }
}

private struct SimultaneousInterpreterContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var interpreter: LiveInterpreterEngine

    private let topBackground = Color(red: 0.075, green: 0.08, blue: 0.095)
    private let bottomBackground = Color(red: 0.19, green: 0.165, blue: 0.075)
    private let accentGold = Color(red: 0.89, green: 0.67, blue: 0.17)

    private let quickPresets: [(label: String, source: InterpreterLanguage, target: InterpreterLanguage)] = [
        ("英 → 繁中", .english, .traditionalChinese),
        ("韓 → 繁中", .korean, .traditionalChinese),
        ("日 → 繁中", .japanese, .traditionalChinese),
        ("繁中 → 英", .traditionalChinese, .english)
    ]

    var body: some View {
        VStack(spacing: 0) {
            topHeaderBar
            quickPresetStrip

            // Top Half: Live Source Speech
            sourcePane
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(topBackground)

            // Warm Amber Accent Divider
            LinearGradient(
                colors: [accentGold.opacity(0.35), accentGold, accentGold.opacity(0.35)],
                startPoint: .leading,
                endPoint: .trailing
            )
            .frame(height: 2)

            // Bottom Half: Real-Time Translation + Floating Controls
            ZStack(alignment: .bottom) {
                translationPane
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(bottomBackground)

                floatingControlDeck
                    .padding(.bottom, 18)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(topBackground.ignoresSafeArea())
        .preferredColorScheme(.dark)
        .onChange(of: interpreter.isRunning) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            interpreter.stop(deactivateAudioSession: true)
        }
    }

    // MARK: - Top Language Selector Bar

    private var topHeaderBar: some View {
        HStack(spacing: 10) {
            Button {
                vm.closeInterpreter()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            HStack(spacing: 6) {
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
                    HStack(spacing: 4) {
                        Text(vm.interpreterSource.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down")
                            .font(.caption2.bold())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.12), in: Capsule())
                }

                Button {
                    vm.swapInterpreterLanguages()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(accentGold)
                        .frame(width: 34, height: 34)
                        .background(accentGold.opacity(0.16), in: Circle())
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
                    HStack(spacing: 4) {
                        Text(vm.interpreterTarget.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down")
                            .font(.caption2.bold())
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color.white.opacity(0.12), in: Capsule())
                }
            }

            Spacer(minLength: 4)

            Menu {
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
                            ? "改用眼鏡麥克風收音"
                            : "改用手機收音＋眼鏡耳機聽（推薦）",
                        systemImage: interpreter.usePhoneMicWithGlassesA2DP ? "eyeglasses" : "iphone.gen3"
                    )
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
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 36, height: 36)
                    .background(Color.white.opacity(0.1), in: Circle())
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 10)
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
                            .foregroundStyle(isSelected ? Color.black : Color.white.opacity(0.82))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? accentGold : Color.white.opacity(0.09),
                                in: Capsule()
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .background(topBackground)
    }

    // MARK: - Top Pane: Live Source Transcript

    private var sourcePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(interpreter.isRunning ? Color.green : Color.gray.opacity(0.6))
                    .frame(width: 8, height: 8)
                Text(interpreter.statusText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                Spacer()
                Text(interpreter.usePhoneMicWithGlassesA2DP ? "手機收音" : "眼鏡收音")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accentGold.opacity(0.9))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accentGold.opacity(0.14), in: Capsule())
            }
            .padding(.horizontal, 18)
            .padding(.top, 6)
            .padding(.bottom, 8)

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        if vm.interpreterSegments.isEmpty && interpreter.livePartialText.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("原文（\(vm.interpreterSource.displayName)）")
                                    .font(.headline)
                                    .foregroundStyle(.white.opacity(0.5))
                                Text("點擊下方 ▶ 開始同聲傳譯。看外語影片、聽演講或與外國人聊天時，建議用預設「手機收音 → 眼鏡耳機聽」，收音清晰且零提示音。")
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.42))
                                    .lineSpacing(4)
                            }
                            .padding(.top, 12)
                        } else {
                            ForEach(vm.interpreterSegments) { seg in
                                Text(seg.sourceText)
                                    .font(.system(size: 19, weight: .regular))
                                    .foregroundStyle(.white.opacity(0.9))
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }

                            if !interpreter.livePartialText.isEmpty {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "waveform")
                                        .font(.caption)
                                        .foregroundStyle(accentGold)
                                        .padding(.top, 5)
                                    Text(interpreter.livePartialText)
                                        .font(.system(size: 19, weight: .regular))
                                        .italic()
                                        .foregroundStyle(accentGold.opacity(0.92))
                                        .lineSpacing(4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 8)
                            .id("source-bottom")
                    }
                    .padding(.horizontal, 18)
                    .padding(.bottom, 12)
                }
                .onChange(of: vm.interpreterSegments.count) { _, _ in
                    withAnimation(.easeOut(duration: 0.2)) {
                        proxy.scrollTo("source-bottom", anchor: .bottom)
                    }
                }
                .onChange(of: interpreter.livePartialText) { _, _ in
                    proxy.scrollTo("source-bottom", anchor: .bottom)
                }
            }
        }
    }

    // MARK: - Bottom Pane: Real-Time Translation

    private var translationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(vm.interpreterTarget.displayName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accentGold)

                Button {
                    vm.cycleInterpreterSpeechRate()
                } label: {
                    HStack(spacing: 3) {
                        Image(systemName: "speedometer")
                            .font(.system(size: 10))
                        Text(vm.interpreterSpeechRate.label)
                            .font(.system(size: 11, weight: .semibold))
                    }
                    .foregroundStyle(.white.opacity(0.86))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Color.white.opacity(0.11), in: Capsule())
                }
                .buttonStyle(.plain)

                Spacer()

                if vm.interpreterSegments.contains(where: { !($0.translatedText?.isEmpty ?? true) }) {
                    Button {
                        Task { await vm.summarizeInterpreterWithGemini() }
                    } label: {
                        HStack(spacing: 4) {
                            if vm.isSummarizingInterpreter {
                                ProgressView()
                                    .tint(.black)
                                    .controlSize(.mini)
                            } else {
                                Image(systemName: "sparkles")
                                    .font(.system(size: 10, weight: .bold))
                            }
                            Text(vm.isSummarizingInterpreter ? "整理中..." : "AI 重點")
                                .font(.system(size: 11, weight: .bold))
                        }
                        .foregroundStyle(.black)
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4)
                        .background(accentGold, in: Capsule())
                    }
                    .buttonStyle(.plain)
                    .disabled(vm.isSummarizingInterpreter)
                } else {
                    HStack(spacing: 4) {
                        Image(systemName: vm.interpreterMuted ? "speaker.slash.fill" : "headphones")
                            .font(.caption2)
                        Text(
                            vm.interpreterMuted
                                ? "已靜音"
                                : (interpreter.isSpeaking ? "播報中..." : "耳機待命")
                        )
                        .font(.caption2.weight(.medium))
                    }
                    .foregroundStyle(vm.interpreterMuted ? Color.white.opacity(0.5) : accentGold.opacity(0.95))
                }
            }
            .padding(.horizontal, 18)
            .padding(.top, 12)
            .padding(.bottom, 8)

            if let err = vm.interpreterError {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill")
                        .foregroundStyle(.red)
                        .font(.caption)
                    Text(err)
                        .font(.caption)
                        .foregroundStyle(.white)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .background(Color.red.opacity(0.28), in: RoundedRectangle(cornerRadius: 12))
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
                        .foregroundStyle(.white)
                    Spacer()
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.green.opacity(0.24), in: RoundedRectangle(cornerRadius: 10))
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
            }

            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if let summary = vm.interpreterSummary {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    Label("Gemini 重點摘要", systemImage: "sparkles")
                                        .font(.caption.weight(.bold))
                                        .foregroundStyle(accentGold)
                                    Spacer()
                                    Button {
                                        vm.speakInterpreterSummary()
                                    } label: {
                                        Label("耳機朗讀", systemImage: "speaker.wave.2.fill")
                                            .font(.caption2.weight(.semibold))
                                            .foregroundStyle(.black)
                                            .padding(.horizontal, 9)
                                            .padding(.vertical, 4)
                                            .background(accentGold, in: Capsule())
                                    }
                                    .buttonStyle(.plain)

                                    Button {
                                        vm.interpreterSummary = nil
                                    } label: {
                                        Image(systemName: "xmark")
                                            .font(.caption2.bold())
                                            .foregroundStyle(.white.opacity(0.65))
                                            .padding(6)
                                            .background(Color.white.opacity(0.1), in: Circle())
                                    }
                                    .buttonStyle(.plain)
                                }

                                Text(summary)
                                    .font(.subheadline)
                                    .foregroundStyle(.white.opacity(0.95))
                                    .lineSpacing(4)
                                    .textSelection(.enabled)
                            }
                            .padding(14)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.black.opacity(0.36), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .stroke(accentGold.opacity(0.45), lineWidth: 1)
                            )
                        }

                        if vm.interpreterSegments.isEmpty {
                            Text("翻譯結果（\(vm.interpreterTarget.displayName)）將即時顯示在這裡，並自動透過 BW1300 眼鏡耳機朗讀。點選任一句譯文可單獨重播。")
                                .font(.subheadline)
                                .foregroundStyle(.white.opacity(0.48))
                                .lineSpacing(4)
                                .padding(.top, 12)
                        } else {
                            ForEach(vm.interpreterSegments) { seg in
                                if seg.isTranslating {
                                    HStack(spacing: 8) {
                                        ProgressView()
                                            .tint(accentGold)
                                            .controlSize(.small)
                                        Text("即時翻譯中...")
                                            .font(.subheadline)
                                            .foregroundStyle(accentGold.opacity(0.85))
                                    }
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                } else if let translated = seg.translatedText {
                                    Button {
                                        vm.replayInterpreterSegment(seg)
                                    } label: {
                                        Text(translated)
                                            .font(.system(size: 20, weight: .medium))
                                            .foregroundStyle(.white)
                                            .lineSpacing(5)
                                            .multilineTextAlignment(.leading)
                                            .frame(maxWidth: .infinity, alignment: .leading)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }

                        Color.clear
                            .frame(height: 104)
                            .id("target-bottom")
                    }
                    .padding(.horizontal, 18)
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
            }
        }
    }

    // MARK: - Bottom Floating Control Deck

    private var floatingControlDeck: some View {
        HStack(spacing: 32) {
            // Left: Mute / Unmute Earphone Readout
            Button {
                vm.toggleInterpreterMute()
            } label: {
                Image(systemName: vm.interpreterMuted ? "speaker.slash.fill" : "speaker.wave.2.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(vm.interpreterMuted ? Color.red.opacity(0.95) : .white)
                    .frame(width: 54, height: 54)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)

            // Center: Primary Play / Pause Live Interpretation
            Button {
                Task { await vm.toggleInterpreter() }
            } label: {
                ZStack {
                    Circle()
                        .fill(accentGold)
                        .frame(width: 72, height: 72)
                        .shadow(color: accentGold.opacity(0.45), radius: 12, x: 0, y: 4)
                    Image(systemName: interpreter.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: interpreter.isRunning ? 0 : 2)
                }
            }
            .buttonStyle(.plain)

            // Right: Save Bilingual Transcript to Voice History
            Button {
                vm.saveInterpreterToVoiceHistory()
            } label: {
                Image(systemName: vm.interpreterSaveNotice != nil ? "checkmark" : "tray.and.arrow.down.fill")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(
                        vm.interpreterSegments.isEmpty
                            ? Color.white.opacity(0.32)
                            : (vm.interpreterSaveNotice != nil ? Color.green : .white)
                    )
                    .frame(width: 54, height: 54)
                    .background(Color.black.opacity(0.45), in: Circle())
                    .overlay(
                        Circle()
                            .stroke(Color.white.opacity(0.16), lineWidth: 1)
                    )
            }
            .buttonStyle(.plain)
            .disabled(vm.interpreterSegments.isEmpty)
        }
        .padding(.horizontal, 24)
    }
}

// MARK: - VIVEE Pocket AI Companion Tab (Ported from ai-pocket-pet + BW1300 Glasses Synergy)

struct VIVEEPetTabView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        VIVEEPetTabContent(vm: vm, voice: vm.voice, ble: vm.ble)
    }
}

private struct VIVEEPetTabContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var voice: VoiceAssistantService
    @ObservedObject var ble: GlassesBLEManager

    @State private var inputText = ""
    @State private var continuousCallLoop = false
    @State private var showMemorySheet = false
    @State private var heartFloatActive = false
    @State private var dragFlipCount = 0
    @State private var lastDragDirection: Int = 0

    private var auraColor: Color {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return BWTheme.gold
        case .auroraCyan: return Color(red: 0.22, green: 0.78, blue: 0.96)
        case .nebulaViolet: return Color(red: 0.65, green: 0.48, blue: 1.0)
        case .sakuraPink: return Color(red: 0.98, green: 0.52, blue: 0.72)
        }
    }

    private var effectiveMood: VIVEEMood {
        if voice.isListening { return .listen }
        if vm.isVIVEETalking && vm.viveeMood == .think { return .think }
        if voice.isSpeaking { return .speak }
        return vm.viveeMood
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollView(showsIndicators: false) {
                    VStack(spacing: 16) {
                        personaAndAffinityHeader
                        petInteractiveStage
                        speechBubbleCard
                        visionLinkageStrip

                        if let err = vm.viveeError {
                            HStack(alignment: .top, spacing: 8) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .foregroundStyle(.red)
                                    .font(.caption)
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.92))
                                Spacer(minLength: 0)
                            }
                            .padding(11)
                            .background(Color.red.opacity(0.20), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        if !vm.viveeChatHistory.isEmpty {
                            recentVIVEEHistoryStrip
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 14)
                }

                viveeControlDock
            }
            .background(BWTheme.bgPrimary.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .principal) {
                    HStack(spacing: 6) {
                        Text("VIVEE")
                            .font(.headline.weight(.bold))
                            .tracking(1.0)
                            .foregroundStyle(BWTheme.textPrimary)
                        Text("夥伴")
                            .font(.caption2.weight(.heavy))
                            .foregroundStyle(.black)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(auraColor, in: Capsule())
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        Button {
                            vm.cycleVIVEEShellTheme()
                        } label: {
                            Circle()
                                .fill(auraColor)
                                .frame(width: 20, height: 20)
                                .overlay(
                                    Circle().stroke(Color.white.opacity(0.5), lineWidth: 1.5)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            showMemorySheet = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "brain.head.profile")
                                    .font(.subheadline.weight(.semibold))
                                if !vm.viveeState.memories.isEmpty {
                                    Text("\(vm.viveeState.memories.count)")
                                        .font(.caption2.weight(.bold))
                                }
                            }
                            .foregroundStyle(auraColor)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .sheet(isPresented: $showMemorySheet) {
                VIVEEMemorySheet(vm: vm, auraColor: auraColor)
            }
            .onAppear {
                wireVIVEEVoiceCallbacks()
            }
            .onDisappear {
                continuousCallLoop = false
                voice.onAutoCommitTranscript = nil
                voice.onFinishSpeaking = nil
                voice.resetAudioRoute()
            }
            .onChange(of: vm.viveeHeartBurstID) { _, _ in
                triggerHeartBurst()
            }
        }
    }

    // MARK: - 1. Persona Blind-Box & Affinity Bar

    private var personaAndAffinityHeader: some View {
        HStack(spacing: 10) {
            Menu {
                ForEach(VIVEEPersona.allCases) { persona in
                    Button {
                        vm.selectVIVEEPersona(persona, announceAsBlindBox: false)
                    } label: {
                        if vm.viveeState.persona == persona {
                            Label(persona.name, systemImage: "checkmark")
                        } else {
                            Label(persona.name, systemImage: persona.badgeIcon)
                        }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: vm.viveeState.persona.badgeIcon)
                        .font(.caption.bold())
                        .foregroundStyle(auraColor)
                    Text(vm.viveeState.persona.name)
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(BWTheme.textPrimary)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(BWTheme.textSecondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(BWTheme.surface, in: Capsule())
                .overlay(Capsule().stroke(auraColor.opacity(0.35), lineWidth: 1))
            }

            Button {
                vm.rollVIVEEBlindBox()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "dice.fill")
                        .font(.caption)
                    Text("盲盒")
                        .font(.caption.weight(.bold))
                }
                .foregroundStyle(.black)
                .padding(.horizontal, 11)
                .padding(.vertical, 8)
                .background(auraColor, in: Capsule())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 4)

            VStack(alignment: .trailing, spacing: 3) {
                Text("Lv.\(vm.viveeState.level) \(vm.viveeState.levelTitle)")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(auraColor)
                HStack(spacing: 5) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color.white.opacity(0.10))
                            Capsule()
                                .fill(auraColor)
                                .frame(width: max(6, geo.size.width * CGFloat(vm.viveeState.levelProgress)))
                        }
                    }
                    .frame(width: 54, height: 5)
                    Text("\(vm.viveeState.affinity)")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(BWTheme.textSecondary)
                }
            }
        }
    }

    // MARK: - 2. Animated Interactive VIVEE Stage

    private var petInteractiveStage: some View {
        VStack(spacing: 8) {
            ZStack {
                // Soft ambient radial glow behind VIVEE
                RadialGradient(
                    colors: [auraColor.opacity(0.24), auraColor.opacity(0.05), .clear],
                    center: .center,
                    startRadius: 16,
                    endRadius: 120
                )
                .frame(width: 240, height: 220)

                VIVEEAnimatedAvatar(
                    mood: effectiveMood,
                    auraColor: auraColor
                )
                .frame(width: 190, height: 190)
                .contentShape(Circle())
                .onTapGesture {
                    vm.petVIVEEHead()
                }
                .gesture(
                    DragGesture(minimumDistance: 12)
                        .onChanged { value in
                            let dx = value.translation.width
                            let dir = dx > 12 ? 1 : (dx < -12 ? -1 : 0)
                            if dir != 0 && dir != lastDragDirection {
                                lastDragDirection = dir
                                dragFlipCount += 1
                                if dragFlipCount >= 3 {
                                    dragFlipCount = 0
                                    vm.makeVIVEEDizzy()
                                }
                            }
                        }
                        .onEnded { _ in
                            dragFlipCount = 0
                            lastDragDirection = 0
                        }
                )

                // Floating Heart Burst Overlay when petted or affinity increases
                if heartFloatActive {
                    HStack(spacing: 14) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(Color.pink)
                            .offset(y: -76)
                        Text("+2")
                            .font(.caption.weight(.heavy))
                            .foregroundStyle(auraColor)
                            .offset(y: -88)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(auraColor)
                            .offset(y: -72)
                    }
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.6).combined(with: .opacity),
                        removal: .offset(y: -26).combined(with: .opacity)
                    ))
                    .allowsHitTesting(false)
                }
            }
            .frame(height: 204)

            Text("輕點摸頭加親密度 • 快速左右晃會頭暈")
                .font(.caption2)
                .foregroundStyle(BWTheme.textMuted)
        }
    }

    // MARK: - 3. VIVEE Speech Bubble

    private var speechBubbleCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Text(vm.viveeBubble)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(BWTheme.textPrimary)
                    .lineSpacing(4)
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
                        .frame(width: 32, height: 32)
                        .background(BWTheme.surfaceElevated, in: Circle())
                }
                .buttonStyle(.plain)
            }

            if voice.isListening {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(voice.liveTranscript.isEmpty ? "正在聆聽你說的話..." : voice.liveTranscript)
                        .font(.caption)
                        .foregroundStyle(auraColor)
                        .lineLimit(2)
                }
            }
        }
        .padding(14)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(auraColor.opacity(0.28), lineWidth: 1)
        )
    }

    // MARK: - 4. BW1300 Glasses Vision Linkage Strip

    private var visionLinkageStrip: some View {
        Toggle(isOn: $vm.viveeState.usePersonaForGlassesVision) {
            HStack(spacing: 8) {
                Image(systemName: "eyeglasses")
                    .font(.caption.bold())
                    .foregroundStyle(BWTheme.emerald)
                VStack(alignment: .leading, spacing: 1) {
                    Text("眼鏡實體鍵拍照也套用 VIVEE 人格與記憶")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(BWTheme.textPrimary)
                    Text("開啟後，按右鏡腳拍照會用「\(vm.viveeState.persona.name)」的語氣和音調播報")
                        .font(.caption2)
                        .foregroundStyle(BWTheme.textSecondary)
                }
            }
        }
        .tint(BWTheme.emerald)
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
    }

    private var recentVIVEEHistoryStrip: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("本次對話")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(BWTheme.textSecondary)
                Spacer()
                Button("新對話") {
                    vm.clearVIVEEChat()
                }
                .font(.caption2.weight(.semibold))
                .foregroundStyle(auraColor)
            }

            ForEach(Array(vm.viveeChatHistory.suffix(4))) { turn in
                HStack {
                    if turn.role == .user { Spacer(minLength: 32) }
                    Text(turn.text)
                        .font(.caption)
                        .foregroundStyle(turn.role == .user ? Color.black : BWTheme.textPrimary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 8)
                        .background(
                            turn.role == .user ? auraColor : BWTheme.surfaceElevated,
                            in: RoundedRectangle(cornerRadius: 13, style: .continuous)
                        )
                    if turn.role == .model { Spacer(minLength: 32) }
                }
            }
        }
        .padding(12)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
    }

    // MARK: - 5. Interactive Action & Voice Dock

    private var viveeControlDock: some View {
        VStack(spacing: 9) {
            Toggle(isOn: $continuousCallLoop) {
                HStack(spacing: 6) {
                    Image(systemName: "infinity")
                        .font(.caption)
                        .foregroundStyle(continuousCallLoop ? BWTheme.emerald : BWTheme.textSecondary)
                    Text("口袋通話連聊（講完停頓 2 秒自動回覆＋繼續聽）")
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(BWTheme.textSecondary)
                }
            }
            .tint(BWTheme.emerald)
            .padding(.horizontal, 16)
            .padding(.top, 9)
            .onChange(of: continuousCallLoop) { _, enabled in
                if enabled {
                    wireVIVEEVoiceCallbacks()
                    if !voice.isListening && !voice.isSpeaking && !vm.isVIVEETalking {
                        Task {
                            do {
                                try await voice.startListening(autoSendOnSilence: true)
                            } catch {
                                continuousCallLoop = false
                                vm.viveeError = error.localizedDescription
                            }
                        }
                    }
                } else {
                    voice.stopListening()
                }
            }

            HStack(spacing: 10) {
                Button {
                    Task { await vm.lookThroughGlassesWithVIVEE() }
                } label: {
                    HStack(spacing: 6) {
                        if vm.isCapturingBLEPhoto {
                            ProgressView()
                                .tint(BWTheme.emerald)
                                .controlSize(.small)
                        } else {
                            Image(systemName: "eye.fill")
                                .font(.subheadline.bold())
                        }
                        Text(vm.isCapturingBLEPhoto ? "看眼前中..." : "給 VIVEE 看眼前")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(BWTheme.emerald)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(BWTheme.emeraldSurface, in: Capsule())
                    .overlay(Capsule().stroke(BWTheme.emerald.opacity(0.40), lineWidth: 1))
                }
                .buttonStyle(.plain)
                .disabled(vm.isVIVEETalking || vm.isCapturingBLEPhoto)

                Button {
                    toggleVIVEEVoice()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                            .font(.subheadline.bold())
                        Text(voice.isListening ? "說完了" : "對 VIVEE 說話")
                            .font(.subheadline.weight(.bold))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(voice.isListening ? Color.white : Color.black)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .background(voice.isListening ? Color.red : auraColor, in: Capsule())
                }
                .buttonStyle(.plain)
                .disabled(vm.isVIVEETalking)
            }
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                TextField("跟 VIVEE 聊天（試試「我喜歡…」讓牠記住你）", text: $inputText)
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(BWTheme.surfaceElevated, in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendTypedToVIVEE() }
                    .disabled(vm.isVIVEETalking)

                Button {
                    sendTypedToVIVEE()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(
                            vm.isVIVEETalking || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                                ? BWTheme.textMuted
                                : auraColor
                        )
                }
                .disabled(vm.isVIVEETalking || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
        .background(BWTheme.surface)
        .overlay(alignment: .top) {
            Divider().overlay(BWTheme.stroke)
        }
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
            Task {
                await vm.askVIVEE(spoken)
            }
        }
        voice.onFinishSpeaking = {
            if vm.viveeMood == .speak {
                vm.viveeMood = .normal
            }
            guard continuousCallLoop, !vm.isVIVEETalking else { return }
            Task {
                try? await Task.sleep(nanoseconds: 650_000_000)
                guard !Task.isCancelled, continuousCallLoop, !voice.isListening, !voice.isSpeaking, !vm.isVIVEETalking else { return }
                try? await voice.startListening(autoSendOnSilence: true)
            }
        }
    }

    private func toggleVIVEEVoice() {
        if voice.isListening {
            let spoken = voice.stopListening()
            if !spoken.isEmpty {
                Task { await vm.askVIVEE(spoken) }
            }
        } else {
            wireVIVEEVoiceCallbacks()
            Task {
                do {
                    try await voice.startListening(autoSendOnSilence: continuousCallLoop)
                } catch {
                    vm.viveeError = error.localizedDescription
                }
            }
        }
    }

    private func sendTypedToVIVEE() {
        let q = inputText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputText = ""
        Task { await vm.askVIVEE(q) }
    }
}

// MARK: - 30fps Native SwiftUI Animated VIVEE Cyber-Pet Avatar

private struct VIVEEAnimatedAvatar: View {
    let mood: VIVEEMood
    let auraColor: Color

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30.0)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            let bobY = CGFloat(sin(t * 2.2) * 5.5)
            let wobbleDeg = mood == .dizzy ? sin(t * 14.0) * 8.0 : sin(t * 1.1) * 1.8
            let pulseScale: CGFloat = mood == .listen ? CGFloat(1.0 + sin(t * 6.0) * 0.05) : 1.0

            ZStack {
                // Listening sonar rings
                if mood == .listen {
                    Circle()
                        .stroke(auraColor.opacity(0.35), lineWidth: 2)
                        .frame(width: 172, height: 172)
                        .scaleEffect(CGFloat(0.95 + (sin(t * 5.0) + 1.0) * 0.09))
                }

                // Cute glowing pod ears
                HStack(spacing: 88) {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(auraColor.opacity(0.75))
                        .frame(width: 24, height: 34)
                        .rotationEffect(.degrees(-22))
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(auraColor.opacity(0.75))
                        .frame(width: 24, height: 34)
                        .rotationEffect(.degrees(22))
                }
                .offset(y: -58)

                // Dark metallic cyber-pod body
                RoundedRectangle(cornerRadius: 56, style: .continuous)
                    .fill(
                        LinearGradient(
                            colors: [Color(red: 0.16, green: 0.175, blue: 0.21), Color(red: 0.06, green: 0.065, blue: 0.085)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 156, height: 142)
                    .overlay(
                        RoundedRectangle(cornerRadius: 56, style: .continuous)
                            .stroke(
                                LinearGradient(
                                    colors: [auraColor.opacity(0.75), auraColor.opacity(0.18)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                ),
                                lineWidth: 2
                            )
                    )
                    .shadow(color: auraColor.opacity(0.30), radius: 18, x: 0, y: 8)

                // Glossy inner obsidian face visor
                RoundedRectangle(cornerRadius: 42, style: .continuous)
                    .fill(Color(red: 0.03, green: 0.035, blue: 0.045))
                    .frame(width: 128, height: 102)
                    .overlay(
                        RoundedRectangle(cornerRadius: 42, style: .continuous)
                            .stroke(Color.white.opacity(0.10), lineWidth: 1)
                    )

                // Animated Expressive Face Canvas
                Canvas { context, size in
                    drawVIVEEFace(context: &context, size: size, t: t)
                }
                .frame(width: 120, height: 92)
            }
            .scaleEffect(pulseScale)
            .rotationEffect(.degrees(wobbleDeg))
            .offset(y: bobY)
        }
    }

    private func drawVIVEEFace(context: inout GraphicsContext, size: CGSize, t: Double) {
        let midX = size.width * 0.5
        let eyeY = size.height * 0.44
        let eyeSpacing: CGFloat = 28
        let leftEyeX = midX - eyeSpacing
        let rightEyeX = midX + eyeSpacing

        // Natural periodic blink (~140ms every 3.8s)
        let cycle = t.truncatingRemainder(dividingBy: 3.8)
        let isBlinking = (mood == .normal || mood == .speak) && cycle > 3.64
        let glanceX: CGFloat = mood == .think ? 6.0 : (mood == .normal ? CGFloat(sin(t * 0.7) * 3.0) : 0)
        let glanceY: CGFloat = mood == .think ? -5.0 : 0

        let eyeColor = auraColor

        // Cheek blush for happy & shy moods
        if mood == .happy || mood == .shy {
            let blushOpacity = mood == .shy ? 0.55 : 0.35
            let blushColor = Color.pink.opacity(blushOpacity)
            context.fill(
                Path(ellipseIn: CGRect(x: leftEyeX - 18, y: eyeY + 12, width: 18, height: 9)),
                with: .color(blushColor)
            )
            context.fill(
                Path(ellipseIn: CGRect(x: rightEyeX, y: eyeY + 12, width: 18, height: 9)),
                with: .color(blushColor)
            )
        }

        // Eyes by mood
        switch mood {
        case .happy:
            for cx in [leftEyeX, rightEyeX] {
                var arch = Path()
                arch.move(to: CGPoint(x: cx - 10, y: eyeY + 3))
                arch.addQuadCurve(to: CGPoint(x: cx + 10, y: eyeY + 3), control: CGPoint(x: cx, y: eyeY - 12))
                context.stroke(arch, with: .color(eyeColor), style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
            }
        case .shy:
            for (idx, cx) in [leftEyeX, rightEyeX].enumerated() {
                var slash = Path()
                if idx == 0 {
                    slash.move(to: CGPoint(x: cx - 9, y: eyeY - 3))
                    slash.addLine(to: CGPoint(x: cx + 9, y: eyeY + 4))
                } else {
                    slash.move(to: CGPoint(x: cx - 9, y: eyeY + 4))
                    slash.addLine(to: CGPoint(x: cx + 9, y: eyeY - 3))
                }
                context.stroke(slash, with: .color(eyeColor), style: StrokeStyle(lineWidth: 4.2, lineCap: .round))
            }
        case .dizzy:
            for cx in [leftEyeX, rightEyeX] {
                var cross = Path()
                cross.move(to: CGPoint(x: cx - 8, y: eyeY - 8))
                cross.addLine(to: CGPoint(x: cx + 8, y: eyeY + 8))
                cross.move(to: CGPoint(x: cx + 8, y: eyeY - 8))
                cross.addLine(to: CGPoint(x: cx - 8, y: eyeY + 8))
                context.stroke(cross, with: .color(eyeColor), style: StrokeStyle(lineWidth: 4.0, lineCap: .round))
            }
        case .normal, .listen, .think, .speak:
            if isBlinking {
                for cx in [leftEyeX, rightEyeX] {
                    var line = Path()
                    line.move(to: CGPoint(x: cx - 9, y: eyeY))
                    line.addLine(to: CGPoint(x: cx + 9, y: eyeY))
                    context.stroke(line, with: .color(eyeColor), style: StrokeStyle(lineWidth: 4.0, lineCap: .round))
                }
            } else {
                let h: CGFloat = mood == .listen ? 24 : 20
                let w: CGFloat = mood == .listen ? 17 : 15
                for cx in [leftEyeX, rightEyeX] {
                    let rect = CGRect(
                        x: cx - w * 0.5 + glanceX,
                        y: eyeY - h * 0.5 + glanceY,
                        width: w,
                        height: h
                    )
                    context.fill(Path(roundedRect: rect, cornerRadius: w * 0.48), with: .color(eyeColor))
                    let shine = CGRect(x: rect.minX + 3, y: rect.minY + 3, width: 4.5, height: 4.5)
                    context.fill(Path(ellipseIn: shine), with: .color(.white.opacity(0.85)))
                }
            }
        }

        // Mouth by mood
        let mouthY = size.height * 0.72
        switch mood {
        case .speak:
            let openH = CGFloat(5.0 + abs(sin(t * 13.0)) * 10.0)
            let mouthRect = CGRect(x: midX - 9, y: mouthY - openH * 0.5, width: 18, height: openH)
            context.fill(Path(roundedRect: mouthRect, cornerRadius: openH * 0.5), with: .color(eyeColor))
        case .think:
            var thinkLine = Path()
            thinkLine.move(to: CGPoint(x: midX - 7, y: mouthY))
            thinkLine.addLine(to: CGPoint(x: midX + 7, y: mouthY - 2))
            context.stroke(thinkLine, with: .color(eyeColor), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        case .dizzy:
            var wavy = Path()
            wavy.move(to: CGPoint(x: midX - 11, y: mouthY))
            wavy.addQuadCurve(to: CGPoint(x: midX, y: mouthY), control: CGPoint(x: midX - 5, y: mouthY - 6))
            wavy.addQuadCurve(to: CGPoint(x: midX + 11, y: mouthY), control: CGPoint(x: midX + 5, y: mouthY + 6))
            context.stroke(wavy, with: .color(eyeColor), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        case .shy:
            var catMouth = Path()
            catMouth.move(to: CGPoint(x: midX - 10, y: mouthY - 1))
            catMouth.addQuadCurve(to: CGPoint(x: midX, y: mouthY + 3), control: CGPoint(x: midX - 5, y: mouthY + 6))
            catMouth.addQuadCurve(to: CGPoint(x: midX + 10, y: mouthY - 1), control: CGPoint(x: midX + 5, y: mouthY + 6))
            context.stroke(catMouth, with: .color(eyeColor), style: StrokeStyle(lineWidth: 3.5, lineCap: .round))
        case .normal, .happy, .listen:
            var smile = Path()
            let curveDepth: CGFloat = mood == .happy ? 11 : 7
            smile.move(to: CGPoint(x: midX - 11, y: mouthY - 2))
            smile.addQuadCurve(to: CGPoint(x: midX + 11, y: mouthY - 2), control: CGPoint(x: midX, y: mouthY + curveDepth))
            context.stroke(smile, with: .color(eyeColor), style: StrokeStyle(lineWidth: 3.8, lineCap: .round))
        }
    }
}

// MARK: - VIVEE Memory Wall Sheet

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
                        TextField("新增一條記憶（例：我喜歡喝冰美式）", text: $newMemoryText)
                        Button("記住") {
                            vm.addVIVEEMemory(newMemoryText)
                            newMemoryText = ""
                        }
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(auraColor)
                        .disabled(newMemoryText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                } header: {
                    Text("教 VIVEE 記住你的事")
                } footer: {
                    Text("平常聊天提到「我喜歡…／我愛吃…／我住在…／我是…」也會自動收錄進來。")
                }
                .listRowBackground(BWTheme.surface)

                Section("VIVEE 的記憶牆（\(vm.viveeState.memories.count)）") {
                    if vm.viveeState.memories.isEmpty {
                        Text("還沒有記憶喔！試著跟 VIVEE 說「我喜歡吃拉麵」吧。")
                            .font(.caption)
                            .foregroundStyle(BWTheme.textSecondary)
                    } else {
                        ForEach(vm.viveeState.memories, id: \.self) { item in
                            HStack(spacing: 8) {
                                Image(systemName: "sparkle")
                                    .font(.caption2)
                                    .foregroundStyle(auraColor)
                                Text(item)
                                    .font(.subheadline)
                                    .foregroundStyle(BWTheme.textPrimary)
                            }
                        }
                        .onDelete { offsets in
                            vm.deleteVIVEEMemory(at: offsets)
                        }
                    }
                }
                .listRowBackground(BWTheme.surface)
            }
            .scrollContentBackground(.hidden)
            .background(BWTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("VIVEE 記憶牆")
            .navigationBarTitleDisplayMode(.inline)
            .preferredColorScheme(.dark)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                        .foregroundStyle(auraColor)
                }
            }
        }
    }
}


