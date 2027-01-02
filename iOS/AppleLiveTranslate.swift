import SwiftUI
import AVFoundation
import Speech
import Translation

@available(iOS 27, *)
@MainActor
final class AppleLiveTranslateEngine: ObservableObject {
    @Published var finalizedSource = ""
    @Published var volatileSource = ""
    @Published var translated = ""
    @Published var status = "未開始"
    @Published var isRunning = false

    private var analyzer: SpeechAnalyzer?
    private var audioEngine: AVAudioEngine?
    private var continuation: AsyncStream<AnalyzerInput>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var session: TranslationSession?

    func start() async {
        guard !isRunning else { return }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else { status = "麥克風權限未允許"; return }
        guard SpeechTranscriber.isAvailable else { status = "此裝置不支援 SpeechTranscriber"; return }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: "en-US")) else {
            status = "不支援英文轉錄"; return
        }
        let availability = await LanguageAvailability().status(
            from: Locale.Language(identifier: "en"),
            to: Locale.Language(identifier: "zh-Hant"))
        guard availability == .installed else {
            status = "英→繁中語言包未下載，請先到系統「翻譯」App 下載"; return
        }
        do {
            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                status = "下載英文語音模型中…"
                try await request.downloadAndInstall()
            }
            session = TranslationSession(
                installedSource: Locale.Language(identifier: "en"),
                target: Locale.Language(identifier: "zh-Hant"))
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            self.analyzer = analyzer
            let converter = try await AnalyzerInputConverter.converter(compatibleWith: [transcriber])
            let (stream, continuation) = AsyncStream<AnalyzerInput>.makeStream()
            self.continuation = continuation
            resultsTask = Task { [weak self] in
                do {
                    for try await result in transcriber.results {
                        guard let self else { return }
                        let text = String(result.text.characters)
                        if result.isFinal {
                            self.volatileSource = ""
                            self.finalizedSource += text
                            await self.translate(text)
                        } else {
                            self.volatileSource = text
                        }
                    }
                } catch {
                    self?.status = "轉錄結束：\(error.localizedDescription)"
                }
            }
            try await analyzer.start(inputSequence: stream)
            let audioSession = AVAudioSession.sharedInstance()
            try audioSession.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
            try audioSession.setActive(true)
            let engine = AVAudioEngine()
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                status = "麥克風格式無效：\(format.sampleRate)Hz / \(format.channelCount)ch"
                return
            }
            input.installTap(onBus: 0, bufferSize: 4096, format: format) { buffer, time in
                if let inputs = try? converter.convert(buffer, at: time) {
                    for item in inputs { continuation.yield(item) }
                }
            }
            engine.prepare()
            try engine.start()
            audioEngine = engine
            isRunning = true
            status = "聆聽中（英文→繁中，本機）"
        } catch {
            status = "啟動失敗：\(error.localizedDescription)"
        }
    }

    private func translate(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let session else { return }
        do {
            let response = try await session.translate(trimmed)
            translated += response.targetText
        } catch {
            status = "翻譯失敗：\(error.localizedDescription)"
        }
    }

    func stop() async {
        audioEngine?.inputNode.removeTap(onBus: 0)
        audioEngine?.stop()
        audioEngine = nil
        continuation?.finish()
        continuation = nil
        if let analyzer { await analyzer.cancelAndFinishNow() }
        analyzer = nil
        resultsTask?.cancel()
        resultsTask = nil
        isRunning = false
        status = "已停止"
    }
}

@available(iOS 27, *)
struct AppleLiveTranslateView: View {
    @StateObject private var engine = AppleLiveTranslateEngine()
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(engine.status).font(.footnote).foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    Text(engine.finalizedSource + engine.volatileSource)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Divider()
                    Text(engine.translated)
                        .font(.title3)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Button(engine.isRunning ? "停止" : "開始本機同傳") {
                Task { engine.isRunning ? await engine.stop() : await engine.start() }
            }
            .buttonStyle(.borderedProminent)
        }
        .padding()
        .navigationTitle("本機同傳（驗證）")
    }
}
