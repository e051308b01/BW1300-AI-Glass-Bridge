import SwiftUI
import UIKit
import SceneKit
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
        "幫我整理待辦提醒清單"
    ]

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(spacing: 14) {
                            if vm.voiceChatHistory.isEmpty {
                                emptyStateHeader
                            } else {
                                ForEach(vm.voiceChatHistory) { turn in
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
                                                    Label("耳機重播", systemImage: "speaker.wave.2")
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
                            }

                            if vm.isVoiceAsking {
                                HStack(spacing: 8) {
                                    ProgressView()
                                        .controlSize(.small)
                                    Text("Gemini 思考中...")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.vertical, 6)
                            }

                            if let err = vm.lastErrorMessage {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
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
            .background(Color(.systemGroupedBackground))
            .navigationTitle("語音聊")
            .navigationBarTitleDisplayMode(.inline)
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
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") {
                        continuousPocketMode = false
                        voice.resetAudioRoute()
                        dismiss()
                    }
                }
            }
        }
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

            Text("開啟「口袋連聊」後，說完停頓 2 秒會自動送出並透過眼鏡耳機回覆。")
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

// MARK: - 4. Split-Screen Simultaneous Interpretation View (Light Default + 1-Tap Cinema Dark Mode)

struct SimultaneousInterpreterSheetView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        SimultaneousInterpreterContent(vm: vm, interpreter: vm.interpreter)
    }
}

private struct SimultaneousInterpreterContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var interpreter: LiveInterpreterEngine
    @AppStorage("bw1300.ios.interpreterDarkMode") private var darkMode = false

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
            quickPresetStrip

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
        .background(topBackground.ignoresSafeArea())
        .preferredColorScheme(darkMode ? .dark : .light)
        .onChange(of: interpreter.isRunning) { _, running in
            UIApplication.shared.isIdleTimerDisabled = running
        }
        .onDisappear {
            UIApplication.shared.isIdleTimerDisabled = false
            interpreter.stop(deactivateAudioSession: true)
        }
    }

    private var topHeaderBar: some View {
        HStack(spacing: 8) {
            Button {
                vm.closeInterpreter()
            } label: {
                Image(systemName: "chevron.left")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .frame(width: 34, height: 34)
                    .background(chipBackground, in: Circle())
            }
            .buttonStyle(.plain)

            Spacer(minLength: 2)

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
                            .foregroundStyle(secondaryInk)
                    }
                    .foregroundStyle(primaryInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(chipBackground, in: Capsule())
                }

                Button {
                    vm.swapInterpreterLanguages()
                } label: {
                    Image(systemName: "arrow.left.arrow.right")
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(accentColor)
                        .frame(width: 32, height: 32)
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
                    HStack(spacing: 4) {
                        Text(vm.interpreterTarget.displayName)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                            .fixedSize(horizontal: true, vertical: false)
                        Image(systemName: "chevron.down")
                            .font(.caption2.bold())
                            .foregroundStyle(secondaryInk)
                    }
                    .foregroundStyle(primaryInk)
                    .padding(.horizontal, 11)
                    .padding(.vertical, 7)
                    .background(chipBackground, in: Capsule())
                }
            }

            Spacer(minLength: 2)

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
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(primaryInk)
                    .frame(width: 34, height: 34)
                    .background(chipBackground, in: Circle())
            }
        }
        .padding(.horizontal, 14)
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
                            .foregroundStyle(isSelected ? Color.white : secondaryInk)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(
                                isSelected ? accentColor : chipBackground,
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

    private var sourcePane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Circle()
                    .fill(interpreter.isRunning ? Color.green : Color.gray.opacity(0.45))
                    .frame(width: 8, height: 8)
                Text(interpreter.statusText)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(secondaryInk)
                    .lineLimit(1)
                Spacer()
                Text(interpreter.usePhoneMicWithGlassesA2DP ? "手機收音" : "眼鏡收音")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accentColor)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(accentColor.opacity(0.14), in: Capsule())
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
                                    .foregroundStyle(secondaryInk)
                                Text("點下方 ▶ 開始同聲傳譯。預設由手機收音、翻譯直接從 BW1300 眼鏡耳機播放。")
                                    .font(.subheadline)
                                    .foregroundStyle(mutedInk)
                                    .lineSpacing(4)
                            }
                            .padding(.top, 10)
                        } else {
                            ForEach(vm.interpreterSegments) { seg in
                                Text(seg.sourceText)
                                    .font(.system(size: 19, weight: .regular))
                                    .foregroundStyle(primaryInk)
                                    .lineSpacing(4)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .textSelection(.enabled)
                            }

                            if !interpreter.livePartialText.isEmpty {
                                HStack(alignment: .top, spacing: 6) {
                                    Image(systemName: "waveform")
                                        .font(.caption)
                                        .foregroundStyle(accentColor)
                                        .padding(.top, 5)
                                    Text(interpreter.livePartialText)
                                        .font(.system(size: 19, weight: .regular))
                                        .italic()
                                        .foregroundStyle(accentColor)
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

    private var translationPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Text(vm.interpreterTarget.displayName)
                    .font(.caption.weight(.bold))
                    .foregroundStyle(accentColor)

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

                Spacer()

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
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 4)
                        .background(accentColor, in: Capsule())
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
                    .foregroundStyle(vm.interpreterMuted ? mutedInk : accentColor)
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
                        .foregroundStyle(primaryInk)
                    Spacer(minLength: 0)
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

                        if vm.interpreterSegments.isEmpty {
                            Text("譯文（\(vm.interpreterTarget.displayName)）會即時顯示在這裡並從耳機播報，點選任一句可單獨重播。")
                                .font(.subheadline)
                                .foregroundStyle(mutedInk)
                                .lineSpacing(4)
                                .padding(.top, 10)
                        } else {
                            ForEach(vm.interpreterSegments) { seg in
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
                                            .font(.system(size: 20, weight: .medium))
                                            .foregroundStyle(primaryInk)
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
                    Circle()
                        .fill(accentColor)
                        .frame(width: 70, height: 70)
                        .shadow(color: accentColor.opacity(0.35), radius: 10, x: 0, y: 4)
                    Image(systemName: interpreter.isRunning ? "pause.fill" : "play.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .offset(x: interpreter.isRunning ? 0 : 2)
                }
            }
            .buttonStyle(.plain)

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

// MARK: - 5. VIVEE Pocket AI Companion Tab (True 3D SceneKit EVE Silhouette + 360° Drag Rotation)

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

    private var auraColor: Color {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return Color(red: 0.95, green: 0.62, blue: 0.14)
        case .auroraCyan: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .nebulaViolet: return Color(red: 0.54, green: 0.42, blue: 0.98)
        case .sakuraPink: return Color(red: 0.96, green: 0.44, blue: 0.68)
        }
    }

    private var auraUIColor: UIColor {
        switch vm.viveeState.shellTheme {
        case .champagneGold: return UIColor(red: 0.96, green: 0.64, blue: 0.15, alpha: 1.0)
        case .auroraCyan: return UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        case .nebulaViolet: return UIColor(red: 0.54, green: 0.42, blue: 0.98, alpha: 1.0)
        case .sakuraPink: return UIColor(red: 0.96, green: 0.44, blue: 0.68, alpha: 1.0)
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
                    VStack(spacing: 14) {
                        personaHeaderRow
                        pet3DStageCard
                        speechBubbleCard
                        visionLinkageStrip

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
                            .padding(11)
                            .background(Color.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }

                        if !vm.viveeChatHistory.isEmpty {
                            recentVIVEEHistoryStrip
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.top, 6)
                    .padding(.bottom, 14)
                }

                viveeControlDock
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("VIVEE 夥伴")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 12) {
                        Button {
                            vm.cycleVIVEEShellTheme()
                        } label: {
                            Circle()
                                .fill(auraColor)
                                .frame(width: 18, height: 18)
                                .overlay(
                                    Circle().stroke(Color(.separator), lineWidth: 1)
                                )
                        }
                        .buttonStyle(.plain)

                        Button {
                            showMemorySheet = true
                        } label: {
                            HStack(spacing: 3) {
                                Image(systemName: "brain.head.profile")
                                if !vm.viveeState.memories.isEmpty {
                                    Text("\(vm.viveeState.memories.count)")
                                        .font(.caption2.weight(.bold))
                                }
                            }
                        }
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

    // Full-width breathable persona selector (never truncates at large Dynamic Type)
    private var personaHeaderRow: some View {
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
                        .font(.subheadline.bold())
                        .foregroundStyle(auraColor)
                    Text(vm.viveeState.persona.name)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .fixedSize(horizontal: true, vertical: false)
                    Image(systemName: "chevron.down")
                        .font(.caption2.bold())
                        .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(Color(.secondarySystemGroupedBackground), in: Capsule())
            }

            Spacer(minLength: 6)

            Button {
                vm.rollVIVEEBlindBox()
            } label: {
                Label("開盲盒", systemImage: "dice.fill")
                    .font(.footnote.weight(.semibold))
                    .fixedSize(horizontal: true, vertical: false)
            }
            .buttonStyle(.borderedProminent)
            .tint(auraColor)
            .controlSize(.small)
        }
    }

    // Real 3D SceneKit Stage with EVE rounded capsule + 360° touch rotation & spring bounce
    private var pet3DStageCard: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Lv.\(vm.viveeState.level) \(vm.viveeState.levelTitle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(auraColor)
                Spacer()
                HStack(spacing: 6) {
                    GeometryReader { geo in
                        ZStack(alignment: .leading) {
                            Capsule().fill(Color(.systemFill))
                            Capsule()
                                .fill(auraColor)
                                .frame(width: max(6, geo.size.width * CGFloat(vm.viveeState.levelProgress)))
                        }
                    }
                    .frame(width: 56, height: 5)
                    Text("\(vm.viveeState.affinity)")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)

            ZStack {
                VIVEESceneKit3DView(
                    mood: effectiveMood,
                    accentUIColor: auraUIColor,
                    onTapPet: { vm.petVIVEEHead() },
                    onSpinDizzy: { vm.makeVIVEEDizzy() }
                )
                .frame(maxWidth: .infinity)
                .frame(height: 236)

                if heartFloatActive {
                    HStack(spacing: 14) {
                        Image(systemName: "heart.fill")
                            .font(.system(size: 16))
                            .foregroundStyle(.pink)
                            .offset(y: -86)
                        Text("+2")
                            .font(.caption.weight(.heavy))
                            .foregroundStyle(auraColor)
                            .offset(y: -98)
                        Image(systemName: "heart.fill")
                            .font(.system(size: 14))
                            .foregroundStyle(auraColor)
                            .offset(y: -82)
                    }
                    .transition(.asymmetric(
                        insertion: .scale(scale: 0.6).combined(with: .opacity),
                        removal: .offset(y: -24).combined(with: .opacity)
                    ))
                    .allowsHitTesting(false)
                }
            }

            Text("拖曳可 360° 旋轉 · 輕點互動彈跳 · 快轉會頭暈")
                .font(.caption2)
                .foregroundStyle(.tertiary)
                .padding(.bottom, 12)
        }
        .frame(maxWidth: .infinity)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }

    private var speechBubbleCard: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top, spacing: 10) {
                Text(vm.viveeBubble)
                    .font(.subheadline)
                    .foregroundStyle(.primary)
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
                        .background(auraColor.opacity(0.12), in: Circle())
                }
                .buttonStyle(.plain)
            }

            if voice.isListening {
                HStack(spacing: 6) {
                    Circle().fill(Color.red).frame(width: 7, height: 7)
                    Text(voice.liveTranscript.isEmpty ? "正在聆聽..." : voice.liveTranscript)
                        .font(.caption)
                        .foregroundStyle(auraColor)
                        .lineLimit(2)
                }
            }
        }
        .padding(14)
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

    private var viveeControlDock: some View {
        VStack(spacing: 9) {
            Toggle(isOn: $continuousCallLoop) {
                HStack(spacing: 6) {
                    Image(systemName: "infinity")
                        .font(.caption)
                        .foregroundStyle(continuousCallLoop ? Color.green : Color.secondary)
                    Text("口袋連聊（說完自動回覆）")
                        .font(.footnote.weight(.medium))
                }
            }
            .tint(.green)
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
                                .controlSize(.small)
                        } else {
                            Image(systemName: "eye.fill")
                                .font(.subheadline)
                        }
                        Text(vm.isCapturingBLEPhoto ? "看眼前中..." : "看眼前")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.bordered)
                .disabled(vm.isVIVEETalking || vm.isCapturingBLEPhoto)

                Button {
                    toggleVIVEEVoice()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: voice.isListening ? "stop.fill" : "mic.fill")
                            .font(.subheadline)
                        Text(voice.isListening ? "說完了" : "說話")
                            .font(.subheadline.weight(.semibold))
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .tint(voice.isListening ? .red : auraColor)
                .disabled(vm.isVIVEETalking)
            }
            .padding(.horizontal, 16)

            HStack(spacing: 8) {
                TextField("打字跟 VIVEE 聊聊...", text: $inputText)
                    .font(.subheadline)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.tertiarySystemGroupedBackground), in: Capsule())
                    .submitLabel(.send)
                    .onSubmit { sendTypedToVIVEE() }
                    .disabled(vm.isVIVEETalking)

                Button {
                    sendTypedToVIVEE()
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.system(size: 30))
                }
                .tint(auraColor)
                .disabled(vm.isVIVEETalking || inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 10)
        }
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

// MARK: - True 3D SceneKit EVE-Style VIVEE Companion (Ported 1:1 from ai-pocket-pet Three.js)

private struct VIVEESceneKit3DView: UIViewRepresentable {
    let mood: VIVEEMood
    let accentUIColor: UIColor
    let onTapPet: () -> Void
    let onSpinDizzy: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onTapPet: onTapPet, onSpinDizzy: onSpinDizzy)
    }

    func makeUIView(context: Context) -> SCNView {
        let scnView = SCNView(frame: .zero)
        scnView.backgroundColor = .clear
        scnView.antialiasingMode = .multisampling4X
        scnView.autoenablesDefaultLighting = false
        scnView.isPlaying = true
        scnView.rendersContinuously = true

        let coordinator = context.coordinator
        coordinator.setupScene(in: scnView, accentColor: accentUIColor)
        coordinator.mood = mood
        coordinator.accentColor = accentUIColor
        coordinator.startLoop()

        let pan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handlePan(_:)))
        scnView.addGestureRecognizer(pan)

        let tap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTap(_:)))
        scnView.addGestureRecognizer(tap)

        return scnView
    }

    func updateUIView(_ uiView: SCNView, context: Context) {
        context.coordinator.mood = mood
        context.coordinator.updateAccentColor(accentUIColor)
        context.coordinator.onTapPet = onTapPet
        context.coordinator.onSpinDizzy = onSpinDizzy
    }

    static func dismantleUIView(_ uiView: SCNView, coordinator: Coordinator) {
        coordinator.stopLoop()
    }

    final class Coordinator: NSObject {
        var mood: VIVEEMood = .normal
        var accentColor: UIColor = UIColor(red: 0.22, green: 0.74, blue: 0.97, alpha: 1.0)
        var onTapPet: () -> Void
        var onSpinDizzy: () -> Void

        private let petNode = SCNNode()
        private let shadowNode = SCNNode()
        private let rimLightNode = SCNNode()
        private let faceMaterial = SCNMaterial()
        private var displayLink: CADisplayLink?

        // 3D rotation & spring physics (ported directly from ai-pocket-pet)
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

        init(onTapPet: @escaping () -> Void, onSpinDizzy: @escaping () -> Void) {
            self.onTapPet = onTapPet
            self.onSpinDizzy = onSpinDizzy
            super.init()
        }

        deinit {
            displayLink?.invalidate()
        }

        func setupScene(in scnView: SCNView, accentColor: UIColor) {
            let scene = SCNScene()
            scnView.scene = scene

            // Camera (matches Three.js PerspectiveCamera fov 36 @ z=4.4)
            let cameraNode = SCNNode()
            let camera = SCNCamera()
            camera.fieldOfView = 35
            camera.zNear = 0.1
            camera.zFar = 50
            cameraNode.camera = camera
            cameraNode.position = SCNVector3(Float(0), Float(0.06), Float(4.55))
            scene.rootNode.addChildNode(cameraNode)

            // Studio 3-point + bottom fill lighting for sculpted Eve 3D ceramic depth
            let ambientNode = SCNNode()
            let ambient = SCNLight()
            ambient.type = .ambient
            ambient.color = UIColor.white
            ambient.intensity = 420
            ambientNode.light = ambient
            scene.rootNode.addChildNode(ambientNode)

            let keyNode = SCNNode()
            let keyLight = SCNLight()
            keyLight.type = .directional
            keyLight.color = UIColor(red: 1.0, green: 0.99, blue: 0.97, alpha: 1.0)
            keyLight.intensity = 1180
            keyNode.light = keyLight
            keyNode.position = SCNVector3(Float(3.0), Float(5.0), Float(4.5))
            keyNode.look(at: SCNVector3(Float(0), Float(0), Float(0)))
            scene.rootNode.addChildNode(keyNode)

            let rim = SCNLight()
            rim.type = .omni
            rim.color = accentColor
            rim.intensity = 1150
            rim.attenuationStartDistance = 1.0
            rim.attenuationEndDistance = 10.0
            rimLightNode.light = rim
            rimLightNode.position = SCNVector3(Float(-2.6), Float(1.6), Float(-2.0))
            scene.rootNode.addChildNode(rimLightNode)

            let fillNode = SCNNode()
            let fillLight = SCNLight()
            fillLight.type = .omni
            fillLight.color = UIColor(red: 0.88, green: 0.93, blue: 1.0, alpha: 1.0)
            fillLight.intensity = 460
            fillNode.light = fillLight
            fillNode.position = SCNVector3(Float(0.4), Float(-3.4), Float(2.8))
            scene.rootNode.addChildNode(fillNode)

            // Pure rounded EVE glossy pearl-white sphere capsule (NO ears, NO halo)
            let bodyGeom = SCNSphere(radius: 1.06)
            bodyGeom.segmentCount = 72
            let bodyMat = SCNMaterial()
            bodyMat.lightingModel = .physicallyBased
            bodyMat.diffuse.contents = UIColor(red: 0.97, green: 0.98, blue: 0.995, alpha: 1.0)
            bodyMat.roughness.contents = NSNumber(value: 0.16)
            bodyMat.metalness.contents = NSNumber(value: 0.10)
            bodyMat.clearCoat.contents = NSNumber(value: 0.90)
            bodyMat.clearCoatRoughness.contents = NSNumber(value: 0.06)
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
            visorMat.metalness.contents = NSNumber(value: 0.42)
            visorMat.clearCoat.contents = NSNumber(value: 1.0)
            visorMat.clearCoatRoughness.contents = NSNumber(value: 0.03)
            visorGeom.materials = [visorMat]

            let visorNode = SCNNode(geometry: visorGeom)
            visorNode.scale = SCNVector3(Float(0.92), Float(0.72), Float(0.55))
            visorNode.position = SCNVector3(Float(0), Float(0.02), Float(0.52))
            petNode.addChildNode(visorNode)

            // Glowing LED Face Plane hugging the front of the black visor
            let facePlane = SCNPlane(width: 1.32, height: 0.98)
            faceMaterial.lightingModel = .constant
            faceMaterial.blendMode = .alpha
            faceMaterial.writesToDepthBuffer = false
            faceMaterial.isDoubleSided = false
            facePlane.materials = [faceMaterial]

            let faceNode = SCNNode(geometry: facePlane)
            faceNode.position = SCNVector3(Float(0), Float(0.02), Float(1.075))
            petNode.addChildNode(faceNode)

            petNode.position = SCNVector3(Float(0), Float(0.08), Float(0))
            scene.rootNode.addChildNode(petNode)

            // Soft floating contact shadow underneath EVE for grounded 3D feel
            let shadowPlane = SCNPlane(width: 1.95, height: 1.95)
            let shadowMat = SCNMaterial()
            shadowMat.lightingModel = .constant
            shadowMat.diffuse.contents = makeSoftShadowImage()
            shadowMat.writesToDepthBuffer = false
            shadowPlane.materials = [shadowMat]

            shadowNode.geometry = shadowPlane
            shadowNode.eulerAngles = SCNVector3(Float(-Double.pi / 2.0), Float(0), Float(0))
            shadowNode.position = SCNVector3(Float(0), Float(-1.14), Float(0))
            scene.rootNode.addChildNode(shadowNode)

            // Draw initial face immediately so first frame is never blank
            faceMaterial.diffuse.contents = renderFaceImage(t: 0, now: CACurrentMediaTime())
        }

        func updateAccentColor(_ color: UIColor) {
            accentColor = color
            rimLightNode.light?.color = color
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

        @objc func handlePan(_ gesture: UIPanGestureRecognizer) {
            let loc = gesture.location(in: gesture.view)
            let now = CACurrentMediaTime()
            switch gesture.state {
            case .began:
                isDragging = true
                lastPanPoint = loc
                lastInteractTime = now
            case .changed:
                let dx = loc.x - lastPanPoint.x
                let dy = loc.y - lastPanPoint.y
                lastPanPoint = loc
                velY = Float(dx) * 0.014
                velX = Float(dy) * 0.011
                targetRotY += velY
                targetRotX = max(-0.60, min(0.60, targetRotX + velX))
                lastInteractTime = now

                if abs(dx) > 26 && (now - lastDizzyTriggerTime) > 1.8 {
                    lastDizzyTriggerTime = now
                    onSpinDizzy()
                }
            case .ended, .cancelled, .failed:
                isDragging = false
                lastInteractTime = now
            default:
                break
            }
        }

        @objc func handleTap(_ gesture: UITapGestureRecognizer) {
            guard gesture.state == .ended else { return }
            lastInteractTime = CACurrentMediaTime()
            bounceVel = 0.16
            onTapPet()
        }

        @objc func tick(_ link: CADisplayLink) {
            let now = CACurrentMediaTime()
            let t = now

            if !isDragging {
                targetRotY += velY
                targetRotX = max(-0.60, min(0.60, targetRotX + velX))
                velY *= 0.92
                velX *= 0.92

                // After 2 seconds of idle, gently spring back toward front-facing
                if now - lastInteractTime > 2.0 {
                    // Normalize targetRotY to nearest multiple of 2*pi so full 360° spins settle cleanly
                    let twoPi = Float.pi * 2.0
                    let nearestZero = round(targetRotY / twoPi) * twoPi
                    targetRotY += (nearestZero - targetRotY) * 0.055
                    targetRotX += (0 - targetRotX) * 0.055
                }
            }

            bounceY += bounceVel
            bounceVel -= bounceY * 0.18
            bounceVel *= 0.82

            let speakBob: Float = mood == .speak ? Float(abs(sin(t * 9.0)) * 0.065) : 0
            let floatY = Float(sin(t * 2.2) * 0.075) + speakBob
            let targetZ: Float
            switch mood {
            case .think, .curious: targetZ = -0.13
            case .speak: targetZ = Float(sin(t * 6.0) * 0.065)
            case .dizzy: targetZ = Float(sin(t * 14.0) * 0.12)
            default: targetZ = Float(sin(t * 1.1) * 0.03)
            }

            curRotY += (targetRotY - curRotY) * 0.18
            curRotX += (targetRotX - curRotX) * 0.18
            curRotZ += (targetZ - curRotZ) * 0.12

            SCNTransaction.begin()
            SCNTransaction.disableActions = true
            petNode.position = SCNVector3(Float(0), Float(0.08) + floatY + bounceY, Float(0))
            petNode.eulerAngles = SCNVector3(curRotX, curRotY, curRotZ)

            let shadowScale = max(0.72, 1.0 - (floatY + bounceY) * 0.45)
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

            // Redraw glowing LED face at ~30fps
            frameCounter += 1
            if frameCounter % 2 == 0 {
                faceMaterial.diffuse.contents = renderFaceImage(t: t, now: now)
            }
        }

        private func renderFaceImage(t: Double, now: CFTimeInterval) -> UIImage {
            let destX: CGFloat = mood == .think ? 18 : (mood == .speak ? CGFloat(sin(t * 2.5) * 6) : targetLookX)
            let destY: CGFloat = mood == .think ? -14 : (mood == .speak ? -3 : targetLookY)
            lookX += (destX - lookX) * 0.16
            lookY += (destY - lookY) * 0.16

            let isBlinking = now < blinkEndTime && mood != .dizzy && mood != .happy && mood != .love

            let eyeColor: UIColor = {
                switch mood {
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

                // Soft glowing cheek blush for happy / shy / love
                if mood == .happy || mood == .shy || mood == .love {
                    ctx.saveGState()
                    let blushAlpha: CGFloat = mood == .shy ? 0.55 : 0.36
                    ctx.setFillColor(UIColor(red: 1.0, green: 0.45, blue: 0.68, alpha: blushAlpha).cgColor)
                    ctx.setShadow(offset: .zero, blur: 12, color: UIColor.systemPink.withAlphaComponent(0.5).cgColor)
                    ctx.fillEllipse(in: CGRect(x: leftX - 38 + lookX * 0.5, y: eyeY + 34 + lookY * 0.5, width: 38, height: 18))
                    ctx.fillEllipse(in: CGRect(x: rightX + lookX * 0.5, y: eyeY + 34 + lookY * 0.5, width: 38, height: 18))
                    ctx.restoreGState()
                }

                // Glow setup for EVE LED eyes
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
                    } else if self.mood == .happy {
                        ctx.setLineWidth(10.5)
                        ctx.addArc(center: CGPoint(x: 0, y: 12), radius: 24, startAngle: .pi * 1.15, endAngle: .pi * 1.85, clockwise: false)
                        ctx.strokePath()
                    } else if self.mood == .wink && isRight {
                        ctx.setLineWidth(9.5)
                        ctx.move(to: CGPoint(x: -20, y: -7))
                        ctx.addLine(to: CGPoint(x: 15, y: 1))
                        ctx.addLine(to: CGPoint(x: -20, y: 10))
                        ctx.strokePath()
                    } else if self.mood == .love {
                        self.drawHeart(in: ctx, size: 24)
                    } else if self.mood == .dizzy {
                        ctx.setLineWidth(9)
                        ctx.rotate(by: CGFloat(t * 7.0) * (isRight ? -1 : 1))
                        ctx.move(to: CGPoint(x: -18, y: -18))
                        ctx.addLine(to: CGPoint(x: 18, y: 18))
                        ctx.move(to: CGPoint(x: 18, y: -18))
                        ctx.addLine(to: CGPoint(x: -18, y: 18))
                        ctx.strokePath()
                    } else {
                        // Signature Wall-E EVE tall rounded luminous eyes
                        var rx: CGFloat = 22
                        var ry: CGFloat = 37
                        if self.mood == .shy { ry = 21 }
                        else if self.mood == .think { ry = 27 }
                        else if self.mood == .curious {
                            rx = isRight ? 25 : 18
                            ry = isRight ? 42 : 28
                        } else if self.mood == .listen {
                            rx = 24
                            ry = 41
                        } else if self.mood == .speak {
                            ry = 34 + CGFloat(sin(t * 10.0) * 4.5)
                        }

                        let eyeRect = CGRect(x: -rx, y: -ry, width: rx * 2, height: ry * 2)
                        ctx.fillEllipse(in: eyeRect)

                        // Crisp inner glass sparkle reflection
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

                // Expressive LED mouth
                let mouthY = faceSize.height * 0.74
                let mx = midX + lookX * 0.4
                let my = mouthY + lookY * 0.4

                switch mood {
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
                    let depth: CGFloat = (mood == .happy || mood == .love) ? 16 : 10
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
                    UIColor.black.withAlphaComponent(0.22).cgColor,
                    UIColor.black.withAlphaComponent(0.06).cgColor,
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
                    Text("VIVEE 備忘筆記")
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
            .navigationTitle("VIVEE 備忘筆記")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("完成") { dismiss() }
                }
            }
        }
    }
}
