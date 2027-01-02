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
    var suppressMic = false
    private var resultsTask: Task<Void, Never>?
    private var translateChain: Task<Void, Never>?
    private var session: TranslationSession?
    var onCommitPair: ((String, String) -> Void)?
    var onError: ((String) -> Void)?
    var onVolatile: ((String) -> Void)?

    func start(source: InterpreterLanguage = .english, target: InterpreterLanguage = .traditionalChinese) async {
        guard !isRunning else { return }
        let granted = await AVCaptureDevice.requestAccess(for: .audio)
        guard granted else { status = "麥克風權限未允許"; return }
        guard SpeechTranscriber.isAvailable else { status = "此裝置不支援 SpeechTranscriber"; return }
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: source.rawValue)) else {
            status = "不支援\(source.displayName)轉錄"; onError?(status); return
        }
        let isRecordMode = source == target
        let availability = isRecordMode ? .installed : await LanguageAvailability().status(
            from: Locale.Language(identifier: source.translationCode),
            to: Locale.Language(identifier: target.translationCode))
        guard availability == .installed else {
            status = "\(source.displayName)→\(target.displayName)語言包未下載，請先到系統「翻譯」App 下載"; onError?(status); return
        }
        do {
            let transcriber = SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                status = "下載英文語音模型中…"
                try await request.downloadAndInstall()
            }
            session = isRecordMode ? nil : TranslationSession(
                installedSource: Locale.Language(identifier: source.translationCode),
                target: Locale.Language(identifier: target.translationCode))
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
                            self.onVolatile?("")
                            self.finalizedSource += text
                            let prev = self.translateChain
                            self.translateChain = Task { [weak self] in
                                await prev?.value
                                await self?.translate(text)
                            }
                        } else {
                            self.volatileSource = text
                            self.onVolatile?(text)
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
            input.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak self] buffer, time in
                if self?.suppressMic == true { return }
                if let inputs = try? converter.convert(buffer, at: time) {
                    for item in inputs { continuation.yield(item) }
                }
            }
            engine.prepare()
            try engine.start()
            audioEngine = engine
            isRunning = true
            status = isRecordMode ? "記錄中（\(source.displayName)，本機）" : "聆聽中（\(source.displayName)→\(target.displayName)，本機）"
        } catch {
            status = "啟動失敗：\(error.localizedDescription)"
        }
    }

    func translatePartial(_ text: String) async -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count >= 5, let session else { return nil }
        return try? await session.translate(trimmed).targetText
    }

    private func translate(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        guard let session else {
            onCommitPair?(trimmed, "")
            return
        }
        do {
            let response = try await session.translate(trimmed)
            translated += response.targetText
            onCommitPair?(trimmed, response.targetText)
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

extension InterpreterLanguage {
    var translationCode: String {
        switch self {
        case .english: return "en"
        case .korean: return "ko"
        case .japanese: return "ja"
        case .traditionalChinese: return "zh-Hant"
        }
    }
}

@MainActor
final class AppleLocalInterpreter: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var livePartialText = ""
    @Published private(set) var statusText = ""
    @Published private(set) var liveOutputText = ""
    private var previewTask: Task<Void, Never>?
    private let synthesizer = AVSpeechSynthesizer()
    private var targetLanguage: InterpreterLanguage = .traditionalChinese
    var onCommitPair: ((String, String) -> Void)?
    var onError: ((String) -> Void)?
    private var engine: AnyObject?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func speak(_ text: String) {
        guard #available(iOS 27, *),
              let engine = engine as? AppleLiveTranslateEngine else { return }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let onBuiltInSpeaker = outputs.contains {
            $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
        }
        engine.suppressMic = onBuiltInSpeaker
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: targetLanguage.rawValue)
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        synthesizer.speak(utterance)
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        guard #available(iOS 27, *),
              let engine = engine as? AppleLiveTranslateEngine else { return }
        if !synthesizer.isSpeaking { engine.suppressMic = false }
    }

    func start(source: InterpreterLanguage, target: InterpreterLanguage) async {
        targetLanguage = target
        guard #available(iOS 27, *) else {
            onError?("【entity-Apple¦canonical_name=Apple】 本機同傳需要 iOS 27 / macOS 27")
            return
        }
        let engine = AppleLiveTranslateEngine()
        engine.onCommitPair = { [weak self] src, tgt in self?.onCommitPair?(src, tgt) }
        engine.onError = { [weak self] msg in self?.onError?(msg) }
        engine.onVolatile = { [weak self, weak engine] text in
            guard let self else { return }
            self.livePartialText = text
            if text.isEmpty { self.liveOutputText = ""; return }
            self.previewTask?.cancel()
            self.previewTask = Task { [weak self, weak engine] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard !Task.isCancelled, let self, let engine else { return }
                if let preview = await engine.translatePartial(text) {
                    self.liveOutputText = preview
                }
            }
        }
        self.engine = engine
        await engine.start(source: source, target: target)
        isRunning = engine.isRunning
        statusText = engine.status
        if !isRunning { onError?(engine.status) }
    }

    func stop() {
        guard #available(iOS 27, *), let engine = engine as? AppleLiveTranslateEngine else { return }
        synthesizer.stopSpeaking(at: .immediate)
        Task { await engine.stop() }
        isRunning = false
        livePartialText = ""
        liveOutputText = ""
        previewTask?.cancel()
        statusText = "已停止"
    }
}
