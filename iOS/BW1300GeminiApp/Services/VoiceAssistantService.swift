import Foundation
import AVFoundation
import Speech
import Network

enum VoiceAssistantError: Error, LocalizedError {
    case speechPermissionDenied
    case micPermissionDenied
    case recognizerUnavailable

    var errorDescription: String? {
        switch self {
        case .speechPermissionDenied:
            return "尚未授權語音辨識權限，請至 iOS「設定」開啟。"
        case .micPermissionDenied:
            return "尚未授權麥克風權限，請至 iOS「設定」開啟。"
        case .recognizerUnavailable:
            return "目前無法使用繁體中文語音辨識引擎。"
        }
    }
}

/// Bluetooth-aware voice input (SFSpeechRecognizer) and TTS playback (AVSpeechSynthesizer).
/// Avoids redundant AVAudioSession category switches that cause BW1300 Bluetooth HFP chimes/beeps.
@MainActor
final class VoiceAssistantService: NSObject, ObservableObject {
    private enum AudioRouteMode {
        case none
        case playbackA2DP
        case voiceBidirectional
        case liveStreamMicOnly
    }

    @Published var isListening = false
    @Published var isSpeaking = false
    @Published var liveTranscript = ""
    @Published var statusText = ""

    /// Called automatically after ~2.2s of silence when `startListening(autoSendOnSilence: true)` is active.
    var onAutoCommitTranscript: (@MainActor (String) -> Void)?
    /// Called when TTS finishes reading a reply aloud (used for continuous hands-free loop).
    var onFinishSpeaking: (@MainActor () -> Void)?

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-TW"))
    private let synthesizer = AVSpeechSynthesizer()
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceTimerTask: Task<Void, Never>?
    private var autoSendEnabled = false
    private var routeMode: AudioRouteMode = .none

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    private func ensureAudioRoute(_ target: AudioRouteMode) throws {
        guard routeMode != target else { return }
        let session = AVAudioSession.sharedInstance()
        switch target {
        case .playbackA2DP:
            // Pure A2DP playback — crisp speaker quality, zero Bluetooth HFP call-mode beeps!
            try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
            try session.setActive(true)
        case .voiceBidirectional:
            // Configure once for mic + speaker so we don't trigger repeated HFP connect/disconnect chimes.
            try session.setCategory(
                .playAndRecord,
                mode: .default,
                options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            )
            try session.setActive(true)
        case .liveStreamMicOnly:
            // Pure `.record` uses ONLY iPhone's built-in microphone without touching Bluetooth A2DP/HFP,
            // preventing AURemoteIO error 1852797029 ('nope') and BW1300 Wi-Fi/camera dropouts!
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            try session.setCategory(.record, mode: .measurement, options: [])
            try session.setActive(true)
        case .none:
            break
        }
        routeMode = target
    }

    private var silenceSeconds: Double = 2.2

    func startListening(
        autoSendOnSilence: Bool = false,
        preferOnDevice: Bool = false,
        silenceSeconds: Double = 2.2,
        avoidBluetoothHFP: Bool = false
    ) async throws {
        let wasSpeaking = synthesizer.isSpeaking || isSpeaking
        stopSpeaking()
        stopListening()

        // Allow Apple's TTS AudioQueue to finish releasing hardware before AURemoteIO starts
        if wasSpeaking {
            try? await Task.sleep(nanoseconds: 180_000_000)
        }

        let speechAllowed = await requestSpeechAuth()
        guard speechAllowed else { throw VoiceAssistantError.speechPermissionDenied }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else { throw VoiceAssistantError.micPermissionDenied }

        guard let recognizer = recognizer, recognizer.isAvailable else {
            throw VoiceAssistantError.recognizerUnavailable
        }

        let targetRoute: AudioRouteMode = avoidBluetoothHFP ? .liveStreamMicOnly : .voiceBidirectional
        if avoidBluetoothHFP {
            // Run AVAudioSession activation off MainActor so the live video HUD never stalls
            try await Task.detached(priority: .userInitiated) {
                let session = AVAudioSession.sharedInstance()
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try session.setCategory(.record, mode: .measurement, options: [])
                try session.setActive(true)
            }.value
            routeMode = .liveStreamMicOnly
        } else {
            try ensureAudioRoute(targetRoute)
        }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        if preferOnDevice && recognizer.supportsOnDeviceRecognition {
            request.requiresOnDeviceRecognition = true
        }

        // Always reset AVAudioEngine after an AVAudioSession category switch so inputNode gets a fresh valid format.
        func prepareAndStartEngine() throws {
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.reset()

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw VoiceAssistantError.recognizerUnavailable
            }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
                request?.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
        }

        do {
            try prepareAndStartEngine()
        } catch {
            // Safe fallback: deactivate and retry with standard `.record` default mode
            try await Task.detached(priority: .userInitiated) {
                let session = AVAudioSession.sharedInstance()
                try? session.setActive(false, options: .notifyOthersOnDeactivation)
                try session.setCategory(.record, mode: .default, options: [])
                try session.setActive(true)
            }.value
            routeMode = .liveStreamMicOnly
            try prepareAndStartEngine()
        }

        recognitionRequest = request
        autoSendEnabled = autoSendOnSilence
        self.silenceSeconds = max(1.0, silenceSeconds)
        liveTranscript = ""
        isListening = true
        if avoidBluetoothHFP {
            statusText = autoSendOnSilence
                ? "手機收音聆聽中（停頓即自動送出，不干擾眼鏡）..."
                : "正在聆聽（手機收音＋眼鏡耳機播報）..."
        } else if preferOnDevice {
            statusText = autoSendOnSilence
                ? "即時語音提問聆聽中（離線辨識，停頓即自動送出）..."
                : "正在離線聆聽（支援眼鏡藍牙麥克風）..."
        } else {
            statusText = autoSendOnSilence
                ? "口袋連聊聆聽中（說完停頓 2 秒自動送出）..."
                : "正在聆聽（支援眼鏡藍牙麥克風）..."
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self = self else { return }
                if let result = result {
                    let text = result.bestTranscription.formattedString
                    self.liveTranscript = text
                    if self.autoSendEnabled, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        self.scheduleSilenceAutoCommit()
                    }
                    if result.isFinal {
                        let committed = self.stopListening()
                        if self.autoSendEnabled, !committed.isEmpty {
                            self.onAutoCommitTranscript?(committed)
                        }
                    }
                }
                if error != nil, self.isListening {
                    let committed = self.stopListening()
                    if self.autoSendEnabled, !committed.isEmpty {
                        self.onAutoCommitTranscript?(committed)
                    }
                }
            }
        }
    }

    private func scheduleSilenceAutoCommit() {
        silenceTimerTask?.cancel()
        let delayNs = UInt64(silenceSeconds * 1_000_000_000)
        silenceTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self = self, !Task.isCancelled, self.isListening, self.autoSendEnabled else { return }
            let committed = self.stopListening()
            if !committed.isEmpty {
                self.onAutoCommitTranscript?(committed)
            }
        }
    }

    @discardableResult
    func stopListening() -> String {
        silenceTimerTask?.cancel()
        silenceTimerTask = nil
        if audioEngine.isRunning {
            audioEngine.stop()
            audioEngine.inputNode.removeTap(onBus: 0)
        }
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil
        isListening = false
        statusText = ""
        // When exiting pure `.record` mode, immediately reset route so subsequent TTS speaks cleanly over A2DP!
        if routeMode == .liveStreamMicOnly {
            routeMode = .none
            Task.detached(priority: .utility) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
        return liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func speak(_ text: String, pitchMultiplier: Float = 1.0) {
        let cleaned = text
            .replacingOccurrences(of: "**", with: "")
            .replacingOccurrences(of: "__", with: "")
            .replacingOccurrences(of: "`", with: "")
            .replacingOccurrences(of: "#", with: "")
            .replacingOccurrences(of: "* ", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        stopSpeaking()

        // If already in voiceBidirectional mode (e.g. pocket continuous chat), stay in the same route
        // without re-configuring AVAudioSession so Bluetooth HFP never plays a reconnect beep!
        if routeMode == .none {
            try? ensureAudioRoute(.playbackA2DP)
        }

        let utterance = AVSpeechUtterance(string: cleaned)
        utterance.voice = AVSpeechSynthesisVoice(language: "zh-TW")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate
        utterance.pitchMultiplier = min(2.0, max(0.5, pitchMultiplier))
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stopSpeaking() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    func resetAudioRoute() {
        stopListening()
        stopSpeaking()
        if routeMode != .none {
            routeMode = .none
            Task.detached(priority: .utility) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func requestSpeechAuth() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }
}

extension VoiceAssistantService: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
            self.onFinishSpeaking?()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}

// MARK: - Simultaneous Interpretation Engine (英 / 韓 / 日 ⇄ 繁中)

enum InterpreterLanguage: String, CaseIterable, Identifiable, Codable, Sendable {
    case english = "en-US"
    case korean = "ko-KR"
    case japanese = "ja-JP"
    case traditionalChinese = "zh-TW"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .english: return "英語"
        case .korean: return "韓語"
        case .japanese: return "日語"
        case .traditionalChinese: return "繁體中文"
        }
    }

    var shortName: String {
        switch self {
        case .english: return "英"
        case .korean: return "韓"
        case .japanese: return "日"
        case .traditionalChinese: return "繁中"
        }
    }

    var geminiName: String {
        switch self {
        case .english: return "English"
        case .korean: return "Korean"
        case .japanese: return "Japanese"
        case .traditionalChinese: return "Traditional Chinese (Taiwan)"
        }
    }

    var speechLocale: String { rawValue }
    var ttsVoiceCode: String { rawValue }

    var isCJK: Bool {
        switch self {
        case .english: return false
        case .korean, .japanese, .traditionalChinese: return true
        }
    }
}

struct InterpreterSegment: Identifiable, Equatable, Sendable {
    let id: UUID
    let sourceLanguage: InterpreterLanguage
    let targetLanguage: InterpreterLanguage
    let sourceText: String
    var translatedText: String?
    var isTranslating: Bool
    let timestamp: Date

    init(
        id: UUID = UUID(),
        sourceLanguage: InterpreterLanguage,
        targetLanguage: InterpreterLanguage,
        sourceText: String,
        translatedText: String? = nil,
        isTranslating: Bool = true,
        timestamp: Date = Date()
    ) {
        self.id = id
        self.sourceLanguage = sourceLanguage
        self.targetLanguage = targetLanguage
        self.sourceText = sourceText
        self.translatedText = translatedText
        self.isTranslating = isTranslating
        self.timestamp = timestamp
    }
}

/// Thread-safe audio buffer forwarder so AVAudioEngine can run continuously across
/// rolling SFSpeechRecognitionTask cycles without restarting hardware or triggering BT chimes.
private final class InterpreterAudioBufferRouter: @unchecked Sendable {
    private let lock = NSLock()
    private var activeRequest: SFSpeechAudioBufferRecognitionRequest?

    func setRequest(_ request: SFSpeechAudioBufferRecognitionRequest?) {
        lock.lock()
        activeRequest = request
        lock.unlock()
    }

    func append(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        let request = activeRequest
        lock.unlock()
        request?.append(buffer)
    }
}

enum InterpreterSpeechRate: String, CaseIterable, Identifiable, Codable, Sendable {
    case slow
    case normal
    case fast

    var id: String { rawValue }

    var label: String {
        switch self {
        case .slow: return "慢速"
        case .normal: return "標準"
        case .fast: return "快速"
        }
    }

    var rateMultiplier: Float {
        switch self {
        case .slow: return 0.86
        case .normal: return 1.02
        case .fast: return 1.18
        }
    }
}

/// Continuous live speech listener + non-blocking earphone TTS queue for simultaneous interpretation.
/// Uses far-field `.videoRecording` phone mic tuning (optimized for TV / room / interlocutor speech),
/// off-main-thread AVAudioSession activation (zero UI freeze!), and a zero-gap streaming delta cursor
/// so Japanese / Korean / English sentences commit rapidly without restarting `SFSpeechRecognitionTask`.
@MainActor
final class LiveInterpreterEngine: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var isStarting = false
    @Published var isSpeaking = false
    @Published var livePartialText = ""
    @Published var statusText = "點擊下方 ▶ 開始同聲傳譯"
    /// True (Recommended): Far-field iPhone mic (TV/room) + BW1300 A2DP stereo output (zero HFP beeps).
    /// False: BW1300 Bluetooth mic input + glasses speaker output.
    @Published var usePhoneMicWithGlassesA2DP = true
    @Published var speechRate: InterpreterSpeechRate = .normal

    var onCommitSentence: (@MainActor (String) -> Void)?
    var onEngineError: (@MainActor (String) -> Void)?

    private let audioEngine = AVAudioEngine()
    private let bufferRouter = InterpreterAudioBufferRouter()
    private let synthesizer = AVSpeechSynthesizer()

    private var activeLanguage: InterpreterLanguage = .english
    private var activeRecognizer: SFSpeechRecognizer?
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?
    private var silenceCommitTask: Task<Void, Never>?
    private var maxCycleTask: Task<Void, Never>?
    private var recoveryRestartTask: Task<Void, Never>?

    private var cycleID: Int = 0
    private var latestFullTranscript: String = ""
    private var committedCharCount: Int = 0
    private var consecutiveErrors: Int = 0
    private var audioSessionConfigured = false
    private var pendingSpeechQueue: [(text: String, voiceCode: String)] = []

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func start(sourceLanguage: InterpreterLanguage) async throws {
        guard !isStarting else { return }
        isStarting = true
        statusText = "正在啟動\(sourceLanguage.displayName)收音..."
        defer { isStarting = false }

        stop(deactivateAudioSession: false)

        let speechAllowed = await requestSpeechAuth()
        guard speechAllowed else {
            statusText = "需要語音辨識權限"
            throw VoiceAssistantError.speechPermissionDenied
        }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            statusText = "需要麥克風權限"
            throw VoiceAssistantError.micPermissionDenied
        }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: sourceLanguage.speechLocale)),
              recognizer.isAvailable else {
            statusText = "\(sourceLanguage.displayName)語音辨識引擎暫時不可用"
            throw NSError(
                domain: "BW1300LiveInterpreter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "目前無法使用「\(sourceLanguage.displayName)」語音辨識引擎，請確認網路或 iOS 語音語言設定。"]
            )
        }

        // Configure AVAudioSession OFF MainActor so UI never freezes during Bluetooth route negotiation!
        let useFarFieldPhoneMic = usePhoneMicWithGlassesA2DP
        try await configureLiveAudioSessionAsync(useFarFieldPhoneMic: useFarFieldPhoneMic, fallbackSpeakerOnly: false)

        func attachTapAndStartEngine() throws {
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.reset()

            let inputNode = audioEngine.inputNode
            let format = inputNode.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw VoiceAssistantError.recognizerUnavailable
            }
            let router = bufferRouter
            inputNode.installTap(onBus: 0, bufferSize: 2048, format: format) { buffer, _ in
                router.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
        }

        do {
            try attachTapAndStartEngine()
        } catch {
            // Safe fallback if Bluetooth A2DP + PlayAndRecord fails (`1852797029 / 'nope'`):
            // retry cleanly with pure far-field `.videoRecording` + `.defaultToSpeaker`!
            try await configureLiveAudioSessionAsync(useFarFieldPhoneMic: true, fallbackSpeakerOnly: true)
            try attachTapAndStartEngine()
        }

        activeLanguage = sourceLanguage
        activeRecognizer = recognizer
        consecutiveErrors = 0
        latestFullTranscript = ""
        committedCharCount = 0
        isRunning = true
        livePartialText = ""
        statusText = usePhoneMicWithGlassesA2DP
            ? "聆聽\(sourceLanguage.displayName)中（遠距電視收音 → 耳機播放）"
            : "聆聽\(sourceLanguage.displayName)中（眼鏡麥克風收音）"

        beginRecognitionCycle()
    }

    func stop(deactivateAudioSession: Bool = false) {
        isRunning = false
        cycleID += 1
        silenceCommitTask?.cancel()
        silenceCommitTask = nil
        maxCycleTask?.cancel()
        maxCycleTask = nil
        recoveryRestartTask?.cancel()
        recoveryRestartTask = nil

        bufferRouter.setRequest(nil)
        recognitionRequest?.endAudio()
        recognitionRequest = nil
        recognitionTask?.cancel()
        recognitionTask = nil

        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        audioEngine.reset()

        latestFullTranscript = ""
        committedCharCount = 0
        livePartialText = ""
        statusText = "已暫停，點擊 ▶ 繼續同聲傳譯"

        if deactivateAudioSession {
            stopSpeaking()
            if audioSessionConfigured {
                audioSessionConfigured = false
                Task.detached(priority: .utility) {
                    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                }
            }
        }
    }

    /// Enqueues translated text for sequential earphone playback, keeping queue short so it stays live.
    func enqueueSpeak(_ text: String, language: InterpreterLanguage) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if !audioSessionConfigured {
            configurePlaybackOnlyAudioSessionAsync()
        }

        if isSpeaking || synthesizer.isSpeaking {
            pendingSpeechQueue.append((text: cleaned, voiceCode: language.ttsVoiceCode))
            // Keep at most 2 queued sentences so fast TV dialogue never falls far behind.
            while pendingSpeechQueue.count > 2 {
                pendingSpeechQueue.removeFirst()
            }
        } else {
            speakImmediately(cleaned, voiceCode: language.ttsVoiceCode)
        }
    }

    /// Replays a single tapped translation immediately without leaving the current audio session broken.
    func replaySingle(_ text: String, language: InterpreterLanguage) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }
        stopSpeaking()
        if !audioSessionConfigured {
            configurePlaybackOnlyAudioSessionAsync()
        }
        speakImmediately(cleaned, voiceCode: language.ttsVoiceCode)
    }

    func stopSpeaking() {
        pendingSpeechQueue.removeAll()
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        isSpeaking = false
    }

    // MARK: - Zero-Gap Streaming Recognition Cycle (Delta Cursor — No Per-Sentence Restart!)

    private func beginRecognitionCycle() {
        guard isRunning, let recognizer = activeRecognizer else { return }

        silenceCommitTask?.cancel()
        silenceCommitTask = nil
        maxCycleTask?.cancel()
        maxCycleTask = nil
        recoveryRestartTask?.cancel()
        recoveryRestartTask = nil

        bufferRouter.setRequest(nil)
        recognitionRequest?.endAudio()
        recognitionTask?.cancel()

        cycleID += 1
        let myCycle = cycleID
        latestFullTranscript = ""
        committedCharCount = 0

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        request.taskHint = .dictation
        request.addsPunctuation = true
        recognitionRequest = request
        bufferRouter.setRequest(request)

        // Apple caps single SFSpeechRecognitionTask sessions near 60s; roll over cleanly at 48s.
        maxCycleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 48_000_000_000)
            guard let self = self, !Task.isCancelled, self.isRunning, self.cycleID == myCycle else { return }
            self.commitTailAndRollover(cycle: myCycle)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning, self.cycleID == myCycle else { return }

                if let result = result {
                    self.consecutiveErrors = 0
                    let fullText = result.bestTranscription.formattedString
                    self.latestFullTranscript = fullText

                    let tail = self.extractUncommittedTail(from: fullText)
                    if !tail.isEmpty {
                        self.livePartialText = tail
                        if result.isFinal {
                            self.commitTailAndRollover(cycle: myCycle)
                            return
                        }
                        if self.shouldCommitTailEarly(tail, language: self.activeLanguage) {
                            // Advance delta cursor WITHOUT restarting SFSpeechRecognitionTask!
                            // Eliminates the 1.5s JP/KR cold-start deadzone between TV sentences!
                            self.commitTailInPlace(cycle: myCycle)
                            return
                        }
                        self.scheduleSilenceCommitInPlace(cycle: myCycle)
                    } else if result.isFinal {
                        self.beginRecognitionCycle()
                        return
                    }
                }

                if let error = error {
                    guard self.isRunning, self.cycleID == myCycle else { return }
                    let pending = self.livePartialText.trimmingCharacters(in: .whitespacesAndNewlines)
                    self.livePartialText = ""
                    if !pending.isEmpty {
                        self.onCommitSentence?(pending)
                    }

                    let nsError = error as NSError
                    let isNormalSilenceOrCancel = [1110, 203, 209, 216, 301].contains(nsError.code)
                        || nsError.localizedDescription.localizedCaseInsensitiveContains("no speech")
                    if !isNormalSilenceOrCancel {
                        self.consecutiveErrors += 1
                        if self.consecutiveErrors >= 6 {
                            self.stop(deactivateAudioSession: false)
                            self.onEngineError?("語音辨識暫時中斷：\(error.localizedDescription)")
                            return
                        }
                    }

                    self.cycleID += 1
                    let restartToken = self.cycleID
                    self.recoveryRestartTask?.cancel()
                    self.recoveryRestartTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 250_000_000)
                        guard let self = self, !Task.isCancelled, self.isRunning, self.cycleID == restartToken else { return }
                        self.beginRecognitionCycle()
                    }
                }
            }
        }
    }

    private func extractUncommittedTail(from fullText: String) -> String {
        if fullText.count < committedCharCount {
            // Apple recognizer occasionally normalizes/shortens earlier kanji/hangul slightly
            committedCharCount = max(0, fullText.count - livePartialText.count)
        }
        guard committedCharCount < fullText.count else { return "" }
        let startIdx = fullText.index(fullText.startIndex, offsetBy: committedCharCount)
        return String(fullText[startIdx...])
            .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: ".,、，。")))
    }

    private func scheduleSilenceCommitInPlace(cycle: Int) {
        silenceCommitTask?.cancel()
        // Crisp 0.72s pause trigger for JP/KR/ZH and 0.85s for English — feels genuinely simultaneous!
        let delayNs: UInt64 = activeLanguage.isCJK ? 720_000_000 : 850_000_000
        silenceCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: delayNs)
            guard let self = self, !Task.isCancelled, self.isRunning, self.cycleID == cycle else { return }
            self.commitTailInPlace(cycle: cycle)
        }
    }

    /// Commits only the newly spoken tail and advances the cursor WITHOUT interrupting the active STT session!
    private func commitTailInPlace(cycle: Int) {
        guard isRunning, cycleID == cycle else { return }
        silenceCommitTask?.cancel()
        silenceCommitTask = nil
        let committed = livePartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        committedCharCount = latestFullTranscript.count
        livePartialText = ""
        if !committed.isEmpty {
            onCommitSentence?(committed)
        }
    }

    /// Commits remaining tail and rolls over the SFSpeechRecognitionTask cleanly at the 48s Apple cap.
    private func commitTailAndRollover(cycle: Int) {
        guard isRunning, cycleID == cycle else { return }
        let committed = livePartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        livePartialText = ""
        beginRecognitionCycle()
        if !committed.isEmpty {
            onCommitSentence?(committed)
        }
    }

    private func shouldCommitTailEarly(_ tail: String, language: InterpreterLanguage) -> Bool {
        let strongEnders: Set<Character> = [".", "?", "!", "。", "？", "！"]
        let clauseEnders: Set<Character> = [",", ";", "，", "、"]
        let lastChar = tail.last
        let endsStrong = lastChar.map { strongEnders.contains($0) } ?? false
        let endsClause = lastChar.map { clauseEnders.contains($0) } ?? false

        if language.isCJK {
            // Fast JP/KR/ZH TV streaming thresholds (down from 46 chars!)
            if endsStrong && tail.count >= 6 { return true }
            if endsClause && tail.count >= 12 { return true }
            return tail.count >= 22
        } else {
            let wordCount = tail.split(whereSeparator: \.isWhitespace).count
            if endsStrong && wordCount >= 4 { return true }
            if endsClause && wordCount >= 9 { return true }
            return wordCount >= 15
        }
    }

    // MARK: - Non-Blocking Audio Session & TTS Helpers

    private func configureLiveAudioSessionAsync(useFarFieldPhoneMic: Bool, fallbackSpeakerOnly: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            if fallbackSpeakerOnly {
                try session.setCategory(.playAndRecord, mode: .videoRecording, options: [.defaultToSpeaker])
            } else if useFarFieldPhoneMic {
                // `.videoRecording` activates iPhone's far-field ambient mic array (huge improvement for TV!),
                // paired with `.allowBluetoothA2DP` (no HFP call mode) so glasses play stereo translations cleanly.
                try session.setCategory(
                    .playAndRecord,
                    mode: .videoRecording,
                    options: [.allowBluetoothA2DP, .defaultToSpeaker]
                )
            } else {
                try session.setCategory(
                    .playAndRecord,
                    mode: .default,
                    options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
                )
            }
            try session.setActive(true)
        }.value
        audioSessionConfigured = true
    }

    private func configurePlaybackOnlyAudioSessionAsync() {
        audioSessionConfigured = true
        Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
            try? session.setActive(true)
        }
    }

    private func speakImmediately(_ text: String, voiceCode: String) {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: voiceCode)
        utterance.rate = min(
            AVSpeechUtteranceMaximumSpeechRate,
            max(AVSpeechUtteranceMinimumSpeechRate, AVSpeechUtteranceDefaultSpeechRate * speechRate.rateMultiplier)
        )
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    private func speakNextInQueue() {
        guard !pendingSpeechQueue.isEmpty else {
            isSpeaking = false
            return
        }
        let next = pendingSpeechQueue.removeFirst()
        speakImmediately(next.text, voiceCode: next.voiceCode)
    }

    private func requestSpeechAuth() async -> Bool {
        await withCheckedContinuation { cont in
            SFSpeechRecognizer.requestAuthorization { status in
                cont.resume(returning: status == .authorized)
            }
        }
    }
}

extension LiveInterpreterEngine: AVSpeechSynthesizerDelegate {
    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.speakNextInQueue()
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            if self.pendingSpeechQueue.isEmpty {
                self.isSpeaking = false
            }
        }
    }
}

// MARK: - Gemini Live Real-Time Bidirectional Voice Engine (Stage 1: Audio-Only, Free-Tier Friendly)

enum GeminiLiveVoicePreset: String, CaseIterable, Identifiable {
    case aoede = "Aoede"
    case kore = "Kore"
    case puck = "Puck"
    case fenrir = "Fenrir"
    case charon = "Charon"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .aoede: return "Aoede・自然女聲"
        case .kore: return "Kore・清晰知性"
        case .puck: return "Puck・輕快活潑"
        case .fenrir: return "Fenrir・沉穩男聲"
        case .charon: return "Charon・低沉磁性"
        }
    }

    var shortName: String { rawValue }
}

/// Thread-safe audio resampler + 100ms chunker running on the AVAudioEngine tap thread.
/// Converts hardware mic buffers (48kHz/44.1kHz/24kHz/16kHz) to raw 16kHz 16-bit mono little-endian PCM.
private final class LiveAudioResampler {
    private let lock = NSLock()
    private let targetFormat = AVAudioFormat(
        commonFormat: .pcmFormatInt16,
        sampleRate: 16_000,
        channels: 1,
        interleaved: true
    )!
    private var converter: AVAudioConverter?
    private var pendingPCM = Data()
    private var muted = false
    private var sendingEnabled = false
    /// 100 ms of 16 kHz mono Int16 PCM = 1600 samples * 2 bytes = 3200 bytes.
    private let chunkByteThreshold = 3200

    func configure(from inputFormat: AVAudioFormat) {
        lock.lock()
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        pendingPCM.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    func setMuted(_ isMuted: Bool) {
        lock.lock()
        muted = isMuted
        if isMuted {
            pendingPCM.removeAll(keepingCapacity: true)
        }
        lock.unlock()
    }

    func setSendingEnabled(_ enabled: Bool) {
        lock.lock()
        sendingEnabled = enabled
        if !enabled {
            pendingPCM.removeAll(keepingCapacity: true)
        }
        lock.unlock()
    }

    func reset() {
        lock.lock()
        converter = nil
        pendingPCM.removeAll(keepingCapacity: false)
        sendingEnabled = false
        lock.unlock()
    }

    func process(buffer: AVAudioPCMBuffer) -> (chunk: Data?, level: Float) {
        lock.lock()
        defer { lock.unlock() }

        guard sendingEnabled, !muted, let converter, buffer.frameLength > 0 else {
            return (nil, 0)
        }

        let ratio = targetFormat.sampleRate / max(8_000, buffer.format.sampleRate)
        let outCapacity = max(64, AVAudioFrameCount(ceil(Double(buffer.frameLength) * ratio)) + 16)
        guard let outBuffer = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: outCapacity) else {
            return (nil, 0)
        }

        var hasSupplied = false
        var convError: NSError?
        let status = converter.convert(to: outBuffer, error: &convError) { _, outStatus in
            if hasSupplied {
                outStatus.pointee = .noDataNow
                return nil
            }
            hasSupplied = true
            outStatus.pointee = .haveData
            return buffer
        }

        guard status != .error, convError == nil, outBuffer.frameLength > 0,
              let int16Ptr = outBuffer.int16ChannelData?[0] else {
            return (nil, 0)
        }

        let sampleCount = Int(outBuffer.frameLength)
        var sumSquares: Double = 0
        for i in 0..<sampleCount {
            let s = Double(int16Ptr[i])
            sumSquares += s * s
        }
        let rms = sqrt(sumSquares / Double(max(1, sampleCount))) / 32768.0
        let level = Float(min(1.0, max(0.0, rms * 5.5)))

        pendingPCM.append(UnsafeBufferPointer(start: int16Ptr, count: sampleCount))

        if pendingPCM.count >= chunkByteThreshold {
            let chunk = pendingPCM
            pendingPCM.removeAll(keepingCapacity: true)
            return (chunk, level)
        }
        return (nil, level)
    }
}

private final class LiveURLSessionDelegate: NSObject, URLSessionWebSocketDelegate {
    var onOpen: (() -> Void)?
    var onClose: ((URLSessionWebSocketTask.CloseCode, Data?) -> Void)?
    var onCompleteWithError: ((Error) -> Void)?

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didOpenWithProtocol protocol: String?
    ) {
        onOpen?()
    }

    func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        onClose?(closeCode, reason)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            onCompleteWithError?(error)
        }
    }
}

/// Real-time full-duplex audio conversation engine backed by Google Gemini Live API (`BidiGenerateContent` WebSocket).
/// Uses standard `URLSessionWebSocketTask` on normal Wi-Fi/5G and `NWConnection` (.cellular) when on glasses Wi-Fi.
@MainActor
final class GeminiLiveVoiceEngine: ObservableObject {
    static let defaultModel = "gemini-live-1"

    @Published var isConnecting = false
    @Published var isConnected = false
    @Published var isMicMuted = false
    @Published var isModelSpeaking = false
    @Published var micLevel: Float = 0
    @Published var statusText = "點擊下方按鈕，直接開口與 Gemini 即時聊天"
    @Published var liveUserTranscript = ""
    @Published var liveModelTranscript = ""
    @Published var lastErrorMessage: String?
    @Published var selectedVoice: GeminiLiveVoicePreset {
        didSet {
            UserDefaults.standard.set(selectedVoice.rawValue, forKey: "bw1300.ios.liveVoicePreset")
        }
    }

    /// Invoked whenever a Live turn completes (or is interrupted) so transcripts are saved into voice chat history.
    var onCompleteTurn: (@MainActor (_ userText: String, _ modelText: String) -> Void)?

    private let wsQueue = DispatchQueue(label: "bw1300.gemini.live.ws", qos: .userInitiated)
    private let audioEngine = AVAudioEngine()
    private let playerNode = AVAudioPlayerNode()
    private let resampler = LiveAudioResampler()
    private let playbackFormat24k = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )!

    private var urlSession: URLSession?
    private var urlSessionDelegate: LiveURLSessionDelegate?
    private var wsTask: URLSessionWebSocketTask?
    private var nwConnection: NWConnection?
    private var sessionID: Int = 0
    private var setupCompleted = false
    private var audioGraphAttached = false
    private var audioSessionActive = false
    private var pendingPlaybackBuffers = 0
    private var resumptionHandle: String?
    private var reconnectAttempts = 0
    private var routeRebuildTask: Task<Void, Never>?
    private var setupTimeoutTask: Task<Void, Never>?
    private var routeObserver: NSObjectProtocol?
    private var lastLevelUpdateAt: TimeInterval = 0

    private var activeAPIKey = ""
    private var activeModel = GeminiLiveVoiceEngine.defaultModel
    private var activeSystemPrompt = ""
    private var activePreferCellular = false
    private var activeEnableGoogleSearch = true

    init() {
        let saved = UserDefaults.standard.string(forKey: "bw1300.ios.liveVoicePreset")
        self.selectedVoice = saved.flatMap(GeminiLiveVoicePreset.init(rawValue:)) ?? .aoede
        routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt ?? 0
            Task { @MainActor [weak self] in
                self?.handleAudioRouteChange(reasonRaw: reasonRaw)
            }
        }
    }

    deinit {
        if let routeObserver {
            NotificationCenter.default.removeObserver(routeObserver)
        }
    }

    // MARK: - Public Controls

    func connect(
        apiKey: String,
        model: String = GeminiLiveVoiceEngine.defaultModel,
        systemPrompt: String,
        preferCellular: Bool,
        enableGoogleSearch: Bool = true
    ) async {
        guard !isConnecting, !isConnected else { return }

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            lastErrorMessage = "尚未設定 Gemini API Key，請先到「設定」頁輸入。"
            return
        }

        lastErrorMessage = nil
        isConnecting = true
        statusText = "正在確認麥克風權限..."

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else {
            isConnecting = false
            statusText = "需要麥克風權限才能即時通話"
            lastErrorMessage = VoiceAssistantError.micPermissionDenied.localizedDescription
            return
        }

        activeAPIKey = trimmedKey
        activeModel = model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? Self.defaultModel
            : model.trimmingCharacters(in: .whitespacesAndNewlines)
        activeSystemPrompt = systemPrompt
        activePreferCellular = preferCellular
        activeEnableGoogleSearch = enableGoogleSearch
        reconnectAttempts = 0

        await openConnection(resumingWith: resumptionHandle, forceStandardSession: false)
    }

    func disconnect(userInitiated: Bool = true, clearHistoryHandle: Bool = true) {
        sessionID += 1
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        routeRebuildTask?.cancel()
        routeRebuildTask = nil

        flushPendingTranscripts()

        resampler.reset()
        teardownAudioEngine(deactivateSession: true)
        closeActiveTransport()

        setupCompleted = false
        isConnecting = false
        isConnected = false
        isModelSpeaking = false
        isMicMuted = false
        micLevel = 0
        pendingPlaybackBuffers = 0

        if userInitiated {
            statusText = "已結束即時對話，點擊下方按鈕可隨時再開始"
        }
        if clearHistoryHandle {
            resumptionHandle = nil
        }
    }

    func toggleMute() {
        guard isConnected else { return }
        isMicMuted.toggle()
        resampler.setMuted(isMicMuted)
        if isMicMuted {
            micLevel = 0
            statusText = "麥克風已靜音（閒置逾 2 分鐘將自動斷線）"
        } else {
            statusText = activeEnableGoogleSearch ? "已連線・Google 搜尋已開啟" : "已連線・可直接說話"
        }
    }

    func interruptModelPlayback() {
        pendingPlaybackBuffers = 0
        isModelSpeaking = false
        if playerNode.isPlaying {
            playerNode.stop()
        }
        if audioEngine.isRunning {
            playerNode.play()
        }
    }

    func sendText(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard isConnected, setupCompleted, !trimmed.isEmpty else { return }
        interruptModelPlayback()
        if !liveUserTranscript.isEmpty {
            liveUserTranscript += " "
        }
        liveUserTranscript += trimmed
        let payload: [String: Any] = [
            "realtimeInput": [
                "text": trimmed
            ]
        ]
        sendJSON(payload)
    }

    func resetSessionMemory() {
        resumptionHandle = nil
        liveUserTranscript = ""
        liveModelTranscript = ""
    }

    // MARK: - WebSocket Connection Lifecycle

    private func openConnection(resumingWith handle: String?, forceStandardSession: Bool) async {
        sessionID += 1
        let sid = sessionID
        setupCompleted = false
        isConnecting = true
        statusText = handle == nil ? "正在連線 Gemini Live..." : "正在無縫續接 Gemini Live..."

        // Configure audio session off MainActor first so it's ready as soon as setupComplete arrives.
        do {
            try await configureVoiceChatAudioSessionAsync(fallbackSpeakerOnly: false)
        } catch {
            do {
                try await configureVoiceChatAudioSessionAsync(fallbackSpeakerOnly: true)
            } catch {
                guard sid == sessionID else { return }
                isConnecting = false
                lastErrorMessage = "無法啟動音訊裝置：\(error.localizedDescription)"
                statusText = "音訊啟動失敗"
                return
            }
        }

        guard sid == sessionID else { return }

        guard let encodedKey = activeAPIKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(encodedKey)") else {
            isConnecting = false
            lastErrorMessage = "API Key 格式無法建立連線網址。"
            return
        }

        setupTimeoutTask?.cancel()
        setupTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 14_000_000_000)
            guard !Task.isCancelled, let self, self.sessionID == sid, !self.setupCompleted else { return }
            self.handleConnectionFailure(
                sid: sid,
                message: "連線 Gemini Live 逾時（14 秒），請確認行動網路或 Wi-Fi 暢通後再試。",
                allowAutoResume: false
            )
        }

        if activePreferCellular && !forceStandardSession {
            openCellularNWWebSocket(url: url, sid: sid, handle: handle)
        } else {
            openStandardURLSessionWebSocket(url: url, sid: sid, handle: handle)
        }
    }

    private func openStandardURLSessionWebSocket(url: URL, sid: Int, handle: String?) {
        closeActiveTransport()

        let delegate = LiveURLSessionDelegate()
        delegate.onOpen = { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                self.statusText = "已建立通道，正在初始化語音模型..."
                self.sendSetupMessage(resumptionHandle: handle)
            }
        }
        delegate.onClose = { [weak self] closeCode, reasonData in
            let reason = Self.decodeCloseReason(reasonData)
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                self.handleServerClose(sid: sid, codeDesc: "\(closeCode.rawValue)", reason: reason)
            }
        }
        delegate.onCompleteWithError = { [weak self] error in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                let nsErr = error as NSError
                if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
                self.handleConnectionFailure(
                    sid: sid,
                    message: "網路連線失敗：\(error.localizedDescription)",
                    allowAutoResume: self.setupCompleted
                )
            }
        }

        let config = URLSessionConfiguration.default
        config.waitsForConnectivity = false
        config.timeoutIntervalForRequest = 14
        let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
        let task = session.webSocketTask(with: url)
        task.maximumMessageSize = 16 * 1024 * 1024

        self.urlSessionDelegate = delegate
        self.urlSession = session
        self.wsTask = task

        task.resume()
        receiveNextURLSessionMessage(on: task, sid: sid)
    }

    private func receiveNextURLSessionMessage(on task: URLSessionWebSocketTask, sid: Int) {
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let payloadData: Data?
                switch message {
                case .string(let text):
                    payloadData = text.data(using: .utf8)
                case .data(let data):
                    payloadData = data
                @unknown default:
                    payloadData = nil
                }
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.wsTask === task else { return }
                    if let payloadData, !payloadData.isEmpty {
                        self.handleServerJSON(payloadData, sid: sid)
                    }
                    if self.sessionID == sid, self.wsTask === task {
                        self.receiveNextURLSessionMessage(on: task, sid: sid)
                    }
                }
            case .failure(let error):
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.wsTask === task else { return }
                    let nsErr = error as NSError
                    if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
                    // Give delegate's didCloseWith a tiny moment to surface the exact server close reason if present.
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard self.sessionID == sid, self.wsTask === task else { return }
                    self.handleConnectionFailure(
                        sid: sid,
                        message: "即時語音連線中斷：\(error.localizedDescription)",
                        allowAutoResume: self.setupCompleted
                    )
                }
            }
        }
    }

    private func openCellularNWWebSocket(url: URL, sid: Int, handle: String?) {
        closeActiveTransport()

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 16 * 1024 * 1024

        let params = NWParameters.tls
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        params.requiredInterfaceType = .cellular

        let conn = NWConnection(to: .url(url), using: params)
        self.nwConnection = conn

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                switch state {
                case .ready:
                    self.statusText = "已建立行動通道，正在初始化語音模型..."
                    self.sendSetupMessage(resumptionHandle: handle)
                    self.receiveNextNWMessage(on: conn, sid: sid)
                case .waiting:
                    // Cellular unavailable or blocked -> fall back immediately to standard URLSession WebSocket!
                    self.statusText = "行動通道不可用，自動改用系統網路連線..."
                    self.openStandardURLSessionWebSocket(url: url, sid: sid, handle: handle)
                case .failed:
                    if !self.setupCompleted {
                        self.statusText = "改用系統網路連線..."
                        self.openStandardURLSessionWebSocket(url: url, sid: sid, handle: handle)
                    } else {
                        self.handleConnectionFailure(
                            sid: sid,
                            message: "行動網路即時語音連線中斷。",
                            allowAutoResume: true
                        )
                    }
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }

        conn.start(queue: wsQueue)
    }

    private func sendSetupMessage(resumptionHandle: String?) {
        let modelPath = activeModel.hasPrefix("models/") ? activeModel : "models/\(activeModel)"
        var resumptionDict: [String: Any] = [:]
        if let handle = resumptionHandle, !handle.isEmpty {
            resumptionDict["handle"] = handle
        }

        var setupBody: [String: Any] = [
            "model": modelPath,
            "generationConfig": [
                "responseModalities": ["AUDIO"],
                "speechConfig": [
                    "voiceConfig": [
                        "prebuiltVoiceConfig": [
                            "voiceName": selectedVoice.rawValue
                        ]
                    ]
                ]
            ],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "contextWindowCompression": [
                "slidingWindow": [String: Any]()
            ],
            "sessionResumption": resumptionDict,
            "systemInstruction": [
                "parts": [
                    ["text": activeSystemPrompt]
                ]
            ]
        ]
        if activeEnableGoogleSearch {
            setupBody["tools"] = [
                ["googleSearch": [String: Any]()]
            ]
        }
        sendJSON(["setup": setupBody])
    }

    private func receiveNextNWMessage(on conn: NWConnection, sid: Int) {
        conn.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let error {
                Task { @MainActor in
                    guard self.sessionID == sid else { return }
                    self.handleConnectionFailure(
                        sid: sid,
                        message: "即時語音連線中斷：\(error.localizedDescription)",
                        allowAutoResume: self.setupCompleted
                    )
                }
                return
            }

            let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if wsMeta?.opcode == .close {
                let codeDesc = wsMeta.map { Self.describeCloseCode($0.closeCode) } ?? "closed"
                let reason = Self.decodeCloseReason(data)
                Task { @MainActor in
                    guard self.sessionID == sid else { return }
                    self.handleServerClose(sid: sid, codeDesc: codeDesc, reason: reason)
                }
                return
            }

            if let data, !data.isEmpty,
               (wsMeta == nil || wsMeta?.opcode == .text || wsMeta?.opcode == .binary) {
                Task { @MainActor in
                    guard self.sessionID == sid else { return }
                    self.handleServerJSON(data, sid: sid)
                }
            }

            Task { @MainActor in
                guard self.sessionID == sid, self.nwConnection === conn else { return }
                self.receiveNextNWMessage(on: conn, sid: sid)
            }
        }
    }

    private func handleServerJSON(_ data: Data, sid: Int) {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return
        }

        if root["setupComplete"] != nil {
            setupTimeoutTask?.cancel()
            setupTimeoutTask = nil
            setupCompleted = true
            isConnecting = false
            isConnected = true
            reconnectAttempts = 0
            do {
                try startAudioEngineGraph()
                resampler.setMuted(isMicMuted)
                resampler.setSendingEnabled(true)
                statusText = activeEnableGoogleSearch ? "已連線・Google 搜尋已開啟" : "已連線・可直接說話"
            } catch {
                // Retry once with speaker-only `.voiceChat` if Bluetooth route failed (`1852797029`).
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid else { return }
                    do {
                        try await self.configureVoiceChatAudioSessionAsync(fallbackSpeakerOnly: true)
                        guard self.sessionID == sid else { return }
                        try self.startAudioEngineGraph()
                        self.resampler.setMuted(self.isMicMuted)
                        self.resampler.setSendingEnabled(true)
                        self.statusText = "已連線（手機揚聲器）・直接開口說話"
                    } catch {
                        self.handleConnectionFailure(
                            sid: sid,
                            message: "麥克風與播音引擎啟動失敗：\(error.localizedDescription)",
                            allowAutoResume: false
                        )
                    }
                }
            }
            return
        }

        if let update = root["sessionResumptionUpdate"] as? [String: Any],
           let resumable = update["resumable"] as? Bool, resumable,
           let newHandle = update["newHandle"] as? String, !newHandle.isEmpty {
            resumptionHandle = newHandle
        }

        if root["goAway"] != nil {
            statusText = "連線即將刷新，自動續接中..."
            attemptAutoResume(sid: sid)
            return
        }

        if let serverContent = root["serverContent"] as? [String: Any] {
            if let interrupted = serverContent["interrupted"] as? Bool, interrupted {
                interruptModelPlayback()
                flushPendingTranscripts()
            }

            if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
               let chunk = inputTrans["text"] as? String, !chunk.isEmpty {
                liveUserTranscript += chunk
            }

            if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
               let chunk = outputTrans["text"] as? String, !chunk.isEmpty {
                liveModelTranscript += chunk
            }

            if let modelTurn = serverContent["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let inlineData = part["inlineData"] as? [String: Any],
                       let mime = inlineData["mimeType"] as? String,
                       mime.lowercased().hasPrefix("audio/"),
                       let b64 = inlineData["data"] as? String,
                       let pcmData = Data(base64Encoded: b64) {
                        schedulePCM24kPlayback(pcmData)
                    }
                }
            }

            if let turnComplete = serverContent["turnComplete"] as? Bool, turnComplete {
                flushPendingTranscripts()
            }
        }
    }

    private func handleServerClose(sid: Int, codeDesc: String, reason: String) {
        let lower = reason.lowercased()
        let friendly: String
        if lower.contains("inactivity") {
            friendly = "因超過 2 分鐘未說話，Gemini Live 已自動休眠斷線，點按鈕即可重新開始。"
        } else if lower.contains("quota") || lower.contains("resource_exhausted") || lower.contains("429") || lower.contains("rate") {
            friendly = "免費方案目前達到即時語音配額上限，請稍候片刻再試，或暫時切換到「傳統問答」模式。"
        } else if lower.contains("api key") || lower.contains("permission") || lower.contains("unauthorized") {
            friendly = "API Key 驗證未通過或尚未支援 \(activeModel)：\(reason)"
        } else if lower.contains("not found") || lower.contains("unsupported") {
            friendly = "模型 \(activeModel) 目前不可用（\(reason)）。"
        } else if !reason.isEmpty {
            friendly = "Gemini Live 已關閉連線（\(codeDesc)）：\(reason)"
        } else {
            friendly = "Gemini Live 連線已結束（\(codeDesc)）。"
        }

        let canResume = setupCompleted && !lower.contains("inactivity") && !lower.contains("quota") && !lower.contains("api key") && !lower.contains("not found")
        handleConnectionFailure(sid: sid, message: friendly, allowAutoResume: canResume)
    }

    private func handleConnectionFailure(sid: Int, message: String, allowAutoResume: Bool) {
        guard sid == sessionID else { return }

        if allowAutoResume, resumptionHandle != nil, reconnectAttempts < 2 {
            attemptAutoResume(sid: sid)
            return
        }

        disconnect(userInitiated: false, clearHistoryHandle: !allowAutoResume)
        lastErrorMessage = message
        statusText = "連線已中斷"
    }

    private func attemptAutoResume(sid: Int) {
        guard sid == sessionID, let handle = resumptionHandle, reconnectAttempts < 2 else { return }
        reconnectAttempts += 1
        let attempt = reconnectAttempts

        resampler.setSendingEnabled(false)
        closeActiveTransport()
        setupCompleted = false
        isConnected = false
        isConnecting = true
        statusText = "正在自動續接對話（第 \(attempt) 次）..."

        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(attempt) * 800_000_000)
            guard let self, self.isConnecting else { return }
            await self.openConnection(resumingWith: handle, forceStandardSession: false)
        }
    }

    private func flushPendingTranscripts() {
        let userText = liveUserTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        let modelText = liveModelTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
        liveUserTranscript = ""
        liveModelTranscript = ""
        if !userText.isEmpty || !modelText.isEmpty {
            onCompleteTurn?(userText, modelText)
        }
    }

    private func sendAudioChunk(_ pcm16k: Data) {
        guard setupCompleted else { return }
        let payload: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "mimeType": "audio/pcm;rate=16000",
                    "data": pcm16k.base64EncodedString()
                ]
            ]
        ]
        sendJSON(payload)
    }

    private func sendJSON(_ object: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        if let task = wsTask, let jsonString = String(data: data, encoding: .utf8) {
            task.send(.string(jsonString)) { _ in }
        } else if let conn = nwConnection {
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "liveJSON", metadata: [meta])
            conn.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
        }
    }

    private func closeActiveTransport() {
        if let task = wsTask {
            wsTask = nil
            task.cancel(with: .normalClosure, reason: nil)
        }
        if let session = urlSession {
            urlSession = nil
            session.invalidateAndCancel()
        }
        urlSessionDelegate = nil

        if let conn = nwConnection {
            nwConnection = nil
            let meta = NWProtocolWebSocket.Metadata(opcode: .close)
            meta.closeCode = .protocolCode(.normalClosure)
            let context = NWConnection.ContentContext(identifier: "liveClose", metadata: [meta])
            conn.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }
    }

    private nonisolated static func decodeCloseReason(_ data: Data?) -> String {
        guard let data, !data.isEmpty else { return "" }
        if let s = String(data: data, encoding: .utf8) {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if data.count > 2, let s = String(data: data.dropFirst(2), encoding: .utf8) {
            return s.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return ""
    }

    private nonisolated static func describeCloseCode(_ code: NWProtocolWebSocket.CloseCode) -> String {
        switch code {
        case .protocolCode(let defined):
            return "\(defined)"
        case .applicationCode(let raw):
            return "\(raw)"
        case .privateCode(let raw):
            return "\(raw)"
        @unknown default:
            return "unknown"
        }
    }

    // MARK: - Full-Duplex Audio Engine (16kHz Mic Tap + 24kHz PlayerNode)

    private func configureVoiceChatAudioSessionAsync(fallbackSpeakerOnly: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            let options: AVAudioSession.CategoryOptions = fallbackSpeakerOnly
                ? [.defaultToSpeaker]
                : [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            // `.voiceChat` enables Apple's hardware Acoustic Echo Cancellation (AEC) so speaker audio doesn't self-interrupt.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
            try? session.setPreferredSampleRate(24_000)
            try? session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
        }.value
        audioSessionActive = true
    }

    private func startAudioEngineGraph() throws {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        if playerNode.isPlaying {
            playerNode.stop()
        }
        if audioGraphAttached {
            audioEngine.detach(playerNode)
            audioGraphAttached = false
        }
        audioEngine.reset()

        audioEngine.attach(playerNode)
        audioEngine.connect(playerNode, to: audioEngine.mainMixerNode, format: playbackFormat24k)
        audioGraphAttached = true

        let inputNode = audioEngine.inputNode
        let inputFormat = inputNode.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            throw NSError(
                domain: "BW1300GeminiLive",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "找不到可用的麥克風輸入格式，請重新開啟即時對話。"]
            )
        }

        resampler.configure(from: inputFormat)
        let localResampler = resampler
        let sid = sessionID

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: inputFormat) { [weak self] buffer, _ in
            let (chunk, level) = localResampler.process(buffer: buffer)
            if let chunk {
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.isConnected else { return }
                    self.sendAudioChunk(chunk)
                    let now = Date().timeIntervalSinceReferenceDate
                    if now - self.lastLevelUpdateAt > 0.08 {
                        self.lastLevelUpdateAt = now
                        self.micLevel = level
                    }
                }
            } else if level > 0.01 {
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.isConnected else { return }
                    let now = Date().timeIntervalSinceReferenceDate
                    if now - self.lastLevelUpdateAt > 0.08 {
                        self.lastLevelUpdateAt = now
                        self.micLevel = level
                    }
                }
            }
        }

        audioEngine.prepare()
        try audioEngine.start()
        playerNode.play()
    }

    private func teardownAudioEngine(deactivateSession: Bool) {
        if playerNode.isPlaying {
            playerNode.stop()
        }
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        if audioGraphAttached {
            audioEngine.detach(playerNode)
            audioGraphAttached = false
        }
        audioEngine.reset()

        if deactivateSession && audioSessionActive {
            audioSessionActive = false
            Task.detached(priority: .utility) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
            }
        }
    }

    private func schedulePCM24kPlayback(_ pcm16Data: Data) {
        let sampleCount = pcm16Data.count / 2
        guard sampleCount > 0, audioEngine.isRunning else { return }
        guard let buffer = AVAudioPCMBuffer(
            pcmFormat: playbackFormat24k,
            frameCapacity: AVAudioFrameCount(sampleCount)
        ), let floatChannel = buffer.floatChannelData?[0] else {
            return
        }

        buffer.frameLength = AVAudioFrameCount(sampleCount)
        pcm16Data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                let sample = Int16(bitPattern: lo | (hi << 8))
                floatChannel[i] = Float(sample) / 32768.0
            }
        }

        if !playerNode.isPlaying {
            playerNode.play()
        }
        pendingPlaybackBuffers += 1
        isModelSpeaking = true

        let sid = sessionID
        playerNode.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                self.pendingPlaybackBuffers = max(0, self.pendingPlaybackBuffers - 1)
                if self.pendingPlaybackBuffers == 0 {
                    self.isModelSpeaking = false
                }
            }
        }
    }

    private func handleAudioRouteChange(reasonRaw: UInt) {
        guard isConnected, setupCompleted else { return }
        guard let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange:
            routeRebuildTask?.cancel()
            let sid = sessionID
            routeRebuildTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self, self.sessionID == sid, self.isConnected else { return }
                do {
                    self.resampler.setSendingEnabled(false)
                    try self.startAudioEngineGraph()
                    self.resampler.setMuted(self.isMicMuted)
                    self.resampler.setSendingEnabled(true)
                } catch {
                    self.lastErrorMessage = "切換耳機後重啟音訊失敗，請重新開啟即時對話。"
                    self.disconnect(userInitiated: false, clearHistoryHandle: false)
                }
            }
        default:
            break
        }
    }
}
