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

    private var record: StoredMediaRecord? {
        mediaStore.records.first(where: { $0.id == recordID })
    }

    private let quickPrompts = [
        "這張照片重點是什麼？",
        "請翻譯畫面中的文字",
        "幫我整理畫面中的資訊與數字"
    ]

    var body: some View {
        Group {
            if let rec = record {
                VStack(spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            photoHeader(rec)
                            actionBar(rec)

                            if let err = vm.lastErrorMessage {
                                Text(err)
                                    .font(.caption)
                                    .foregroundStyle(.red)
                                    .padding(10)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
                            }

                            if let analysis = rec.analysis {
                                analysisCard(analysis)
                            }

                            if !rec.ocrLines.isEmpty {
                                ocrCard(rec.ocrLines)
                            }

                            chatSection(rec)
                        }
                        .padding()
                    }

                    Divider()
                    inputBar(rec)
                }
                .navigationTitle(rec.name)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarTrailing) {
                        if voice.isSpeaking {
                            Button {
                                voice.stopSpeaking()
                            } label: {
                                Label("停止朗讀", systemImage: "speaker.slash.fill")
                            }
                        } else if !rec.chatHistory.isEmpty {
                            Button("清除對話") {
                                mediaStore.clearChat(for: rec.id)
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
    private func photoHeader(_ rec: StoredMediaRecord) -> some View {
        if let data = mediaStore.imageData(for: rec),
           let image = UIImage(data: data) {
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .frame(maxWidth: .infinity, maxHeight: 280)
                .clipShape(RoundedRectangle(cornerRadius: 14))
        }
    }

    @ViewBuilder
    private func actionBar(_ rec: StoredMediaRecord) -> some View {
        HStack(spacing: 10) {
            Button {
                Task { await vm.analyzeRecordWithGemini(rec.id, speakResult: vm.autoSpeakAnswers) }
            } label: {
                if vm.isAnalyzing {
                    ProgressView()
                } else {
                    Label("Gemini 分析", systemImage: "sparkles")
                }
            }
            .buttonStyle(.borderedProminent)
            .disabled(vm.isAnalyzing || vm.isAsking)

            Button {
                Task { await vm.runOCR(for: rec.id) }
            } label: {
                if vm.isRunningOCR {
                    ProgressView()
                } else {
                    Label("本機 OCR", systemImage: "text.viewfinder")
                }
            }
            .buttonStyle(.bordered)
            .disabled(vm.isRunningOCR)

            Spacer()
        }
    }

    @ViewBuilder
    private func analysisCard(_ analysis: BWAIAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label("Gemini 場景分析", systemImage: "sparkles")
                    .font(.headline)
                Spacer()
                Button {
                    voice.speak(analysis.observedDescription)
                } label: {
                    Image(systemName: "speaker.wave.2")
                }
                .buttonStyle(.borderless)
            }

            Text(analysis.observedDescription)
                .font(.subheadline)
                .textSelection(.enabled)

            if !analysis.recognizedText.isEmpty {
                Text("辨識文字：" + analysis.recognizedText.joined(separator: " / "))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
            }

            if !analysis.unverifiedClaims.isEmpty {
                Text("不確定細節：" + analysis.unverifiedClaims.joined(separator: "；"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            Text("模型：\(analysis.engine)")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.blue.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func ocrCard(_ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("Apple Vision 本機 OCR（\(lines.count) 行）", systemImage: "text.viewfinder")
                .font(.subheadline.bold())
            Text(lines.joined(separator: "\n"))
                .font(.caption)
                .textSelection(.enabled)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder
    private func chatSection(_ rec: StoredMediaRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("針對照片與 Gemini 對話")
                .font(.headline)

            if rec.chatHistory.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickPrompts, id: \.self) { prompt in
                            Button(prompt) {
                                Task { await vm.askGemini(for: rec.id, question: prompt) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(vm.isAsking)
                        }
                    }
                }
            } else {
                ForEach(rec.chatHistory) { turn in
                    HStack {
                        if turn.role == .user { Spacer(minLength: 32) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(turn.text)
                                .font(.subheadline)
                                .textSelection(.enabled)
                            if turn.role == .model {
                                Button {
                                    voice.speak(turn.text)
                                } label: {
                                    Label("朗讀", systemImage: "speaker.wave.2")
                                        .font(.caption2)
                                }
                                .buttonStyle(.borderless)
                            }
                        }
                        .padding(12)
                        .background(
                            turn.role == .user
                                ? Color.accentColor.opacity(0.16)
                                : Color.secondary.opacity(0.12),
                            in: RoundedRectangle(cornerRadius: 12)
                        )
                        if turn.role == .model { Spacer(minLength: 32) }
                    }
                }
            }

            if vm.isAsking {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("Gemini 思考中...")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private func inputBar(_ rec: StoredMediaRecord) -> some View {
        VStack(spacing: 6) {
            if voice.isListening {
                Text(voice.liveTranscript.isEmpty ? voice.statusText : voice.liveTranscript)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal)
            }

            HStack(spacing: 10) {
                Button {
                    if voice.isListening {
                        let spoken = voice.stopListening()
                        if !spoken.isEmpty {
                            inputQuestion = spoken
                            Task {
                                let q = inputQuestion
                                inputQuestion = ""
                                await vm.askGemini(for: rec.id, question: q)
                            }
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
                } label: {
                    Image(systemName: voice.isListening ? "stop.circle.fill" : "mic.circle.fill")
                        .font(.title2)
                        .foregroundStyle(voice.isListening ? .red : .accentColor)
                }
                .disabled(vm.isAsking)

                TextField("輸入或用語音問 Gemini...", text: $inputQuestion)
                    .textFieldStyle(.roundedBorder)
                    .submitLabel(.send)
                    .onSubmit { sendQuestion(rec.id) }
                    .disabled(vm.isAsking)

                Button {
                    sendQuestion(rec.id)
                } label: {
                    Image(systemName: "arrow.up.circle.fill")
                        .font(.title2)
                }
                .disabled(vm.isAsking || inputQuestion.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.horizontal)
            .padding(.vertical, 10)
        }
        .background(.bar)
    }

    private func sendQuestion(_ id: UUID) {
        let q = inputQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return }
        inputQuestion = ""
        Task { await vm.askGemini(for: id, question: q) }
    }
}
