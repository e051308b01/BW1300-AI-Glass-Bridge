import Foundation
import AVFoundation
import Speech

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
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
        routeMode = .none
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
/// By default uses split-route audio: iPhone mic captures ambient/TV/interlocutor speech cleanly,
/// while translated speech plays privately into BW1300 glasses speakers over stereo A2DP (no HFP beeps).
@MainActor
final class LiveInterpreterEngine: NSObject, ObservableObject {
    @Published var isRunning = false
    @Published var isSpeaking = false
    @Published var livePartialText = ""
    @Published var statusText = "點擊下方 ▶ 開始同聲傳譯"
    /// True (Recommended): iPhone mic input + BW1300 A2DP stereo output (zero HFP chimes & zero echo).
    /// False: BW1300 Bluetooth mic input + glasses speaker output (useful when speaking directly into glasses).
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
    private var consecutiveErrors: Int = 0
    private var audioSessionConfigured = false
    private var pendingSpeechQueue: [(text: String, voiceCode: String)] = []

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func start(sourceLanguage: InterpreterLanguage) async throws {
        stop(deactivateAudioSession: false)

        let speechAllowed = await requestSpeechAuth()
        guard speechAllowed else { throw VoiceAssistantError.speechPermissionDenied }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else { throw VoiceAssistantError.micPermissionDenied }

        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: sourceLanguage.speechLocale)),
              recognizer.isAvailable else {
            throw NSError(
                domain: "BW1300LiveInterpreter",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "目前無法使用「\(sourceLanguage.displayName)」語音辨識引擎，請確認網路或 iOS 語音語言設定。"]
            )
        }

        try configureLiveAudioSession()

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        let router = bufferRouter
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            router.append(buffer)
        }

        audioEngine.prepare()
        try audioEngine.start()

        activeLanguage = sourceLanguage
        activeRecognizer = recognizer
        consecutiveErrors = 0
        isRunning = true
        livePartialText = ""
        statusText = usePhoneMicWithGlassesA2DP
            ? "聆聽\(sourceLanguage.displayName)中（手機收音 → 眼鏡耳機）"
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

        livePartialText = ""
        statusText = "已暫停，點擊 ▶ 繼續同聲傳譯"

        if deactivateAudioSession {
            stopSpeaking()
            if audioSessionConfigured {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
                audioSessionConfigured = false
            }
        }
    }

    /// Enqueues translated text for sequential earphone playback, keeping queue short so it stays live.
    func enqueueSpeak(_ text: String, language: InterpreterLanguage) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else { return }

        if !audioSessionConfigured {
            try? configurePlaybackOnlyAudioSession()
        }

        if isSpeaking || synthesizer.isSpeaking {
            pendingSpeechQueue.append((text: cleaned, voiceCode: language.ttsVoiceCode))
            // Keep at most 3 queued sentences so playback never falls minutes behind fast dialogue.
            while pendingSpeechQueue.count > 3 {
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
            try? configurePlaybackOnlyAudioSession()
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

    // MARK: - Rolling Recognition Cycle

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

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        recognitionRequest = request
        bufferRouter.setRequest(request)

        // Apple caps single SFSpeechRecognitionTask sessions near 60s; roll over cleanly at 48s.
        maxCycleTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 48_000_000_000)
            guard let self = self, !Task.isCancelled, self.isRunning, self.cycleID == myCycle else { return }
            self.commitAndRollover(cycle: myCycle)
        }

        recognitionTask = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor [weak self] in
                guard let self = self, self.isRunning, self.cycleID == myCycle else { return }

                if let result = result {
                    self.consecutiveErrors = 0
                    let text = result.bestTranscription.formattedString
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty {
                        self.livePartialText = text
                        if result.isFinal || self.shouldCommitEarly(text, language: self.activeLanguage) {
                            self.commitAndRollover(cycle: myCycle)
                            return
                        }
                        self.scheduleSilenceCommit(cycle: myCycle)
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

                    // Normal silence timeouts (e.g. kAFAssistantErrorDomain 1110/203/216/301) are expected
                    // during quiet scenes in a movie or pauses in conversation — keep listening smoothly!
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
                        try? await Task.sleep(nanoseconds: 350_000_000)
                        guard let self = self, !Task.isCancelled, self.isRunning, self.cycleID == restartToken else { return }
                        self.beginRecognitionCycle()
                    }
                }
            }
        }
    }

    private func scheduleSilenceCommit(cycle: Int) {
        silenceCommitTask?.cancel()
        silenceCommitTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_150_000_000)
            guard let self = self, !Task.isCancelled, self.isRunning, self.cycleID == cycle else { return }
            self.commitAndRollover(cycle: cycle)
        }
    }

    private func commitAndRollover(cycle: Int) {
        guard isRunning, cycleID == cycle else { return }
        let committed = livePartialText.trimmingCharacters(in: .whitespacesAndNewlines)
        livePartialText = ""
        beginRecognitionCycle()
        if !committed.isEmpty {
            onCommitSentence?(committed)
        }
    }

    private func shouldCommitEarly(_ text: String, language: InterpreterLanguage) -> Bool {
        let sentenceEnders: Set<Character> = [".", "?", "!", ";", ",", "。", "？", "！", "，", "、"]
        let endsWithPunctuation = text.last.map { sentenceEnders.contains($0) } ?? false
        if language.isCJK {
            if text.count >= 26 && endsWithPunctuation { return true }
            return text.count >= 46
        } else {
            let wordCount = text.split(whereSeparator: \.isWhitespace).count
            if wordCount >= 16 && endsWithPunctuation { return true }
            return wordCount >= 30
        }
    }

    // MARK: - Audio Session & TTS Helpers

    private func configureLiveAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        let options: AVAudioSession.CategoryOptions = usePhoneMicWithGlassesA2DP
            // Deliberately omit .allowBluetooth (HFP): keeps crisp iPhone mic + stereo glasses A2DP output!
            ? [.allowBluetoothA2DP, .defaultToSpeaker]
            : [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
        try session.setCategory(.playAndRecord, mode: .default, options: options)
        try session.setActive(true)
        audioSessionConfigured = true
    }

    private func configurePlaybackOnlyAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio, options: [.mixWithOthers])
        try session.setActive(true)
        audioSessionConfigured = true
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
