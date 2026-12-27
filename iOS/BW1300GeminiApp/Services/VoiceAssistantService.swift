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
            let outputFormat = inputNode.outputFormat(forBus: 0)
            let hwFormat = inputNode.inputFormat(forBus: 0)
            guard outputFormat.sampleRate > 0 || hwFormat.sampleRate > 0 else {
                throw VoiceAssistantError.recognizerUnavailable
            }
            inputNode.installTap(onBus: 0, bufferSize: 1024, format: nil) { [weak request] buffer, _ in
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

    /// Official BCP-47 target code accepted by `gemini-4-live-translate`.
    var liveBCP47Code: String {
        switch self {
        case .english: return "en"
        case .korean: return "ko"
        case .japanese: return "ja"
        case .traditionalChinese: return "zh-Hant"
        }
    }

    var isCJK: Bool {
        switch self {
        case .english: return false
        case .korean, .japanese, .traditionalChinese: return true
        }
    }
}

enum InterpreterEngineMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case geminiLiveTranslate
    case legacySpeech

    var id: String { rawValue }

    var label: String {
        switch self {
        case .geminiLiveTranslate: return "Gemini Live 直譯（推薦）"
        case .legacySpeech: return "系統辨識（備援）"
        }
    }

    var shortLabel: String {
        switch self {
        case .geminiLiveTranslate: return "Live 直譯"
        case .legacySpeech: return "備援辨識"
        }
    }
}

enum InterpreterHeadsetMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case airPods
    case glasses
    case speaker

    var id: String { rawValue }

    var label: String {
        switch self {
        case .airPods: return "AirPods"
        case .glasses: return "眼鏡耳機"
        case .speaker: return "手機喇叭"
        }
    }

    var shortLabel: String {
        switch self {
        case .airPods: return "AirPods"
        case .glasses: return "眼鏡"
        case .speaker: return "喇叭"
        }
    }

    var symbol: String {
        switch self {
        case .airPods: return "airpodspro"
        case .glasses: return "eyeglasses"
        case .speaker: return "speaker.wave.2.fill"
        }
    }

    var micSummary: String {
        switch self {
        case .airPods: return "iPhone 遠距收音 → AirPods"
        case .glasses: return "iPhone 遠距收音 → 眼鏡耳機"
        case .speaker: return "iPhone 收音＋防回音喇叭"
        }
    }
}

enum InterpreterVoiceStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case voiceReplication
    case aoede = "Aoede"
    case kore = "Kore"
    case puck = "Puck"
    case fenrir = "Fenrir"

    var id: String { rawValue }

    var label: String {
        switch self {
        case .voiceReplication: return "原聲複刻（自動）"
        case .aoede: return "Aoede・自然女聲"
        case .kore: return "Kore・清晰知性"
        case .puck: return "Puck・輕快活潑"
        case .fenrir: return "Fenrir・沉穩男聲"
        }
    }

    var shortLabel: String {
        switch self {
        case .voiceReplication: return "原聲複刻"
        case .aoede: return "Aoede"
        case .kore: return "Kore"
        case .puck: return "Puck"
        case .fenrir: return "Fenrir"
        }
    }

    var prebuiltVoiceName: String? {
        switch self {
        case .voiceReplication: return nil
        default: return rawValue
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
    /// True (Recommended): Far-field iPhone mic (TV/room) + Bluetooth A2DP stereo output (AirPods / glasses, zero HFP beeps).
    /// False: Bluetooth headset HFP mic input + headset speaker output.
    @Published var usePhoneMicWithGlassesA2DP = true
    @Published var headsetMode: InterpreterHeadsetMode = .airPods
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

    func start(sourceLanguage: InterpreterLanguage, headsetMode: InterpreterHeadsetMode? = nil) async throws {
        guard !isStarting else { return }
        if let headsetMode {
            self.headsetMode = headsetMode
        }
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
        let activeHeadset = self.headsetMode
        try await configureLiveAudioSessionAsync(
            useFarFieldPhoneMic: useFarFieldPhoneMic,
            headsetMode: activeHeadset,
            fallbackSpeakerOnly: activeHeadset == .speaker
        )

        func attachTapAndStartEngine() throws {
            if audioEngine.isRunning {
                audioEngine.stop()
            }
            audioEngine.inputNode.removeTap(onBus: 0)
            audioEngine.reset()

            let inputNode = audioEngine.inputNode
            let outputFormat = inputNode.outputFormat(forBus: 0)
            let hwFormat = inputNode.inputFormat(forBus: 0)
            guard outputFormat.sampleRate > 0 || hwFormat.sampleRate > 0 else {
                throw VoiceAssistantError.recognizerUnavailable
            }
            let router = bufferRouter
            inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { buffer, _ in
                router.append(buffer)
            }
            audioEngine.prepare()
            try audioEngine.start()
        }

        do {
            try attachTapAndStartEngine()
        } catch {
            // Safe fallback if Bluetooth A2DP + PlayAndRecord fails (`1852797029 / 'nope'`):
            // retry cleanly with pure far-field `.voiceChat` + `.defaultToSpeaker`!
            try await configureLiveAudioSessionAsync(useFarFieldPhoneMic: true, headsetMode: .speaker, fallbackSpeakerOnly: true)
            try attachTapAndStartEngine()
        }

        activeLanguage = sourceLanguage
        activeRecognizer = recognizer
        consecutiveErrors = 0
        latestFullTranscript = ""
        committedCharCount = 0
        isRunning = true
        livePartialText = ""
        statusText = "聆聽\(sourceLanguage.displayName)中（\(activeHeadset.micSummary)）"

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

    private func configureLiveAudioSessionAsync(
        useFarFieldPhoneMic: Bool,
        headsetMode: InterpreterHeadsetMode,
        fallbackSpeakerOnly: Bool
    ) async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            if fallbackSpeakerOnly || headsetMode == .speaker {
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
                try? session.overrideOutputAudioPort(.speaker)
                if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try? session.setPreferredInput(builtInMic)
                }
            } else if useFarFieldPhoneMic {
                // `.videoRecording` activates iPhone's far-field ambient mic array (huge improvement for TV!),
                // paired with `.allowBluetoothA2DP` (no HFP call mode) so AirPods / glasses play stereo cleanly.
                try session.setCategory(
                    .playAndRecord,
                    mode: .videoRecording,
                    options: [.allowBluetoothA2DP, .defaultToSpeaker]
                )
                try? session.overrideOutputAudioPort(.none)
                if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try? session.setPreferredInput(builtInMic)
                }
            } else {
                try session.setCategory(
                    .playAndRecord,
                    mode: .default,
                    options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
                )
                try? session.overrideOutputAudioPort(.none)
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
    private var configuredSampleRate: Double = 0
    private var configuredChannels: AVAudioChannelCount = 0
    private var configuredCommonFormat: AVAudioCommonFormat = .otherFormat
    private var configuredInterleaved: Bool = false
    private var pendingPCM = Data()
    private var muted = false
    private var sendingEnabled = false
    /// 100 ms of 16 kHz mono Int16 PCM = 1600 samples * 2 bytes = 3200 bytes.
    private let chunkByteThreshold = 3200

    func configure(from inputFormat: AVAudioFormat) {
        lock.lock()
        configureLocked(from: inputFormat)
        lock.unlock()
    }

    func clearConverter() {
        lock.lock()
        converter = nil
        configuredSampleRate = 0
        configuredChannels = 0
        configuredCommonFormat = .otherFormat
        configuredInterleaved = false
        pendingPCM.removeAll(keepingCapacity: true)
        lock.unlock()
    }

    private func configureLocked(from inputFormat: AVAudioFormat) {
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0 else {
            converter = nil
            configuredSampleRate = 0
            configuredChannels = 0
            return
        }
        converter = AVAudioConverter(from: inputFormat, to: targetFormat)
        configuredSampleRate = inputFormat.sampleRate
        configuredChannels = inputFormat.channelCount
        configuredCommonFormat = inputFormat.commonFormat
        configuredInterleaved = inputFormat.isInterleaved
        pendingPCM.removeAll(keepingCapacity: true)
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
        configuredSampleRate = 0
        configuredChannels = 0
        configuredCommonFormat = .otherFormat
        configuredInterleaved = false
        pendingPCM.removeAll(keepingCapacity: false)
        sendingEnabled = false
        lock.unlock()
    }

    func process(buffer: AVAudioPCMBuffer) -> (chunk: Data?, level: Float) {
        lock.lock()
        defer { lock.unlock() }

        guard sendingEnabled, !muted, buffer.frameLength > 0 else {
            return (nil, 0)
        }

        let fmt = buffer.format
        if converter == nil
            || configuredSampleRate != fmt.sampleRate
            || configuredChannels != fmt.channelCount
            || configuredCommonFormat != fmt.commonFormat
            || configuredInterleaved != fmt.isInterleaved
        {
            configureLocked(from: fmt)
        }

        guard let converter else {
            return (nil, 0)
        }

        let ratio = targetFormat.sampleRate / max(8_000, fmt.sampleRate)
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

/// Lock-protected 20-second Float32 ring buffer at 24 kHz with 360 ms initial pre-buffer,
/// fast 100 ms mid-turn resume cushion, and click-free fading.
/// Fed on background network receive threads and drained on CoreAudio's real-time `AVAudioSourceNode` render thread.
private final class LivePCMPlaybackBuffer {
    private let lock = NSLock()
    private let capacity: Int = 24_000 * 20 // 20 seconds @ 24 kHz
    private let initialPrebufferSamples: Int = 8_640 // 360 ms initial jitter cushion @ 24 kHz
    private let resumePrebufferSamples: Int = 2_400 // 100 ms fast mid-sentence resume @ 24 kHz
    private var ring: [Float]
    private var readIndex: Int = 0
    private var writeIndex: Int = 0
    private var count: Int = 0
    private var isPriming: Bool = true
    private var hasStartedCurrentTurn: Bool = false
    private var turnEnded: Bool = false
    private var wasOutputting: Bool = false

    init() {
        self.ring = [Float](repeating: 0, count: capacity)
    }

    var isAudiblyPlaying: Bool {
        lock.lock()
        let active = (!isPriming || turnEnded) && count > 0
        lock.unlock()
        return active
    }

    func enqueue(pcm16LittleEndian data: Data) {
        let sampleCount = data.count / 2
        guard sampleCount > 0 else { return }

        lock.lock()
        turnEnded = false
        data.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for i in 0..<sampleCount {
                if count == capacity {
                    // Drop oldest sample if 20s backlog is ever reached.
                    readIndex = (readIndex + 1) % capacity
                    count -= 1
                }
                let lo = UInt16(bytes[i * 2])
                let hi = UInt16(bytes[i * 2 + 1])
                let sample = Int16(bitPattern: lo | (hi << 8))
                ring[writeIndex] = Float(sample) / 32768.0
                writeIndex = (writeIndex + 1) % capacity
                count += 1
            }
        }
        if isPriming {
            let threshold = hasStartedCurrentTurn ? resumePrebufferSamples : initialPrebufferSamples
            if count >= threshold {
                isPriming = false
                hasStartedCurrentTurn = true
            }
        }
        lock.unlock()
    }

    func markTurnEnded() {
        lock.lock()
        turnEnded = true
        if count > 0 {
            isPriming = false
            hasStartedCurrentTurn = true
        } else {
            hasStartedCurrentTurn = false
        }
        lock.unlock()
    }

    func clear() {
        lock.lock()
        readIndex = 0
        writeIndex = 0
        count = 0
        isPriming = true
        hasStartedCurrentTurn = false
        turnEnded = false
        wasOutputting = false
        lock.unlock()
    }

    func render(into outPtr: UnsafeMutablePointer<Float>, frameCount: Int) {
        lock.lock()
        if (isPriming && !turnEnded) || count == 0 {
            if count == 0 {
                if turnEnded {
                    hasStartedCurrentTurn = false
                }
                isPriming = true
                turnEnded = false
                wasOutputting = false
            }
            lock.unlock()
            for i in 0..<frameCount {
                outPtr[i] = 0
            }
            return
        }

        let fadeLen = min(48, frameCount)
        let shouldFadeIn = !wasOutputting
        let available = min(frameCount, count)
        for i in 0..<available {
            var s = ring[readIndex]
            readIndex = (readIndex + 1) % capacity
            if shouldFadeIn && i < fadeLen {
                s *= Float(i) / Float(fadeLen)
            }
            outPtr[i] = s
        }
        count -= available

        if available < frameCount {
            // Soft fade-out on the tail of the drained audio to prevent any audible click/pop.
            let tailFade = min(48, available)
            if tailFade > 1 {
                for k in 0..<tailFade {
                    let idx = available - tailFade + k
                    let gain = Float(tailFade - 1 - k) / Float(tailFade)
                    outPtr[idx] *= gain
                }
            }
            for i in available..<frameCount {
                outPtr[i] = 0
            }
            if turnEnded {
                hasStartedCurrentTurn = false
            }
            isPriming = true
            turnEnded = false
            wasOutputting = false
        } else {
            wasOutputting = true
        }
        lock.unlock()
    }
}

/// Thread-safe handle for sending WebSocket frames off MainActor (directly from wsQueue).
private final class LiveTransportBox {
    private let lock = NSLock()
    private var wsTask: URLSessionWebSocketTask?
    private var nwConnection: NWConnection?
    private var readyToSendAudio = false

    func setURLSessionTask(_ task: URLSessionWebSocketTask?) {
        lock.lock()
        wsTask = task
        if task != nil { nwConnection = nil }
        lock.unlock()
    }

    func setNWConnection(_ conn: NWConnection?) {
        lock.lock()
        nwConnection = conn
        if conn != nil { wsTask = nil }
        lock.unlock()
    }

    func setReadyToSendAudio(_ ready: Bool) {
        lock.lock()
        readyToSendAudio = ready
        lock.unlock()
    }

    func clear() {
        lock.lock()
        wsTask = nil
        nwConnection = nil
        readyToSendAudio = false
        lock.unlock()
    }

    func sendAudioPCM16k(_ pcm16k: Data) {
        lock.lock()
        let allowed = readyToSendAudio
        let task = wsTask
        let conn = nwConnection
        lock.unlock()
        guard allowed, (task != nil || conn != nil) else { return }

        let payload: [String: Any] = [
            "realtimeInput": [
                "audio": [
                    "mimeType": "audio/pcm;rate=16000",
                    "data": pcm16k.base64EncodedString()
                ]
            ]
        ]
        sendJSON(payload, task: task, conn: conn)
    }

    func sendVideoJPEG(_ jpegData: Data) {
        lock.lock()
        let allowed = readyToSendAudio
        let task = wsTask
        let conn = nwConnection
        lock.unlock()
        guard allowed, !jpegData.isEmpty, (task != nil || conn != nil) else { return }

        let payload: [String: Any] = [
            "realtimeInput": [
                "video": [
                    "mimeType": "image/jpeg",
                    "data": jpegData.base64EncodedString()
                ]
            ]
        ]
        sendJSON(payload, task: task, conn: conn)
    }

    func sendJSONObject(_ object: [String: Any]) {
        lock.lock()
        let task = wsTask
        let conn = nwConnection
        lock.unlock()
        sendJSON(object, task: task, conn: conn)
    }

    private func sendJSON(_ object: [String: Any], task: URLSessionWebSocketTask?, conn: NWConnection?) {
        guard let data = try? JSONSerialization.data(withJSONObject: object) else { return }
        if let task, let jsonString = String(data: data, encoding: .utf8) {
            task.send(.string(jsonString)) { _ in }
        } else if let conn {
            let meta = NWProtocolWebSocket.Metadata(opcode: .text)
            let context = NWConnection.ContentContext(identifier: "liveJSON", metadata: [meta])
            conn.send(content: data, contentContext: context, isComplete: true, completion: .contentProcessed { _ in })
        }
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

/// Parsed lightweight UI events extracted off MainActor from incoming Gemini Live JSON messages.
private struct LiveServerParsedEvent {
    var isSetupComplete = false
    var resumptionHandle: String?
    var isGoAway = false
    var isInterrupted = false
    var isTurnComplete = false
    var inputTranscriptChunk: String?
    var outputTranscriptChunk: String?
    var receivedAudio = false
}

/// Real-time full-duplex audio conversation engine backed by Google Gemini Live API (`BidiGenerateContent` WebSocket).
/// Uses standard `URLSessionWebSocketTask` on normal Wi-Fi/5G and `NWConnection` (.cellular) when on glasses Wi-Fi,
/// with a real-time `AVAudioSourceNode` 240ms jitter ring buffer for click-free, stutter-free playback.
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
    /// Enabled by default because `gemini-live-1` supports Grounding with Google Search on Free & Paid tiers.
    @Published var liveGoogleSearchEnabled: Bool {
        didSet {
            UserDefaults.standard.set(liveGoogleSearchEnabled, forKey: "bw1300.ios.liveGoogleSearchEnabled")
        }
    }

    /// Invoked whenever a Live turn completes (or is interrupted) so transcripts are saved into voice chat history.
    var onCompleteTurn: (@MainActor (_ userText: String, _ modelText: String) -> Void)?

    private let wsQueue = DispatchQueue(label: "bw1300.gemini.live.ws", qos: .userInitiated)
    private let audioEngine = AVAudioEngine()
    private let resampler = LiveAudioResampler()
    private let playbackBuffer = LivePCMPlaybackBuffer()
    private let transportBox = LiveTransportBox()
    private let playbackFormat24k = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )!

    private var sourceNode: AVAudioSourceNode?
    private var urlSession: URLSession?
    private var urlSessionDelegate: LiveURLSessionDelegate?
    private var wsTask: URLSessionWebSocketTask?
    private var nwConnection: NWConnection?
    private var sessionID: Int = 0
    private var setupCompleted = false
    private var audioSessionActive = false
    private var resumptionHandle: String?
    private var reconnectAttempts = 0
    private var didFallbackWithoutSearch = false
    private var routeRebuildTask: Task<Void, Never>?
    private var setupTimeoutTask: Task<Void, Never>?
    private var speakingMonitorTask: Task<Void, Never>?
    private var routeObserver: NSObjectProtocol?
    private var lastLevelUpdateAt: TimeInterval = 0

    private var activeAPIKey = ""
    private var activeModel = GeminiLiveVoiceEngine.defaultModel
    private var activeSystemPrompt = ""
    private var activePreferCellular = false
    private var activeEnableGoogleSearch = true

    init() {
        let d = UserDefaults.standard
        let savedVoice = d.string(forKey: "bw1300.ios.liveVoicePreset")
        self.selectedVoice = savedVoice.flatMap(GeminiLiveVoicePreset.init(rawValue:)) ?? .aoede
        self.liveGoogleSearchEnabled = d.object(forKey: "bw1300.ios.liveGoogleSearchEnabled") as? Bool ?? true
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
        enableGoogleSearch: Bool? = nil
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
        activeEnableGoogleSearch = enableGoogleSearch ?? liveGoogleSearchEnabled
        reconnectAttempts = 0
        didFallbackWithoutSearch = false

        await openConnection(resumingWith: resumptionHandle, forceStandardSession: false)
    }

    func disconnect(userInitiated: Bool = true, clearHistoryHandle: Bool = true) {
        sessionID += 1
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        routeRebuildTask?.cancel()
        routeRebuildTask = nil
        speakingMonitorTask?.cancel()
        speakingMonitorTask = nil

        flushPendingTranscripts()

        resampler.reset()
        playbackBuffer.clear()
        teardownAudioEngine(deactivateSession: true)
        closeActiveTransport()

        setupCompleted = false
        isConnecting = false
        isConnected = false
        isModelSpeaking = false
        isMicMuted = false
        micLevel = 0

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
        playbackBuffer.clear()
        isModelSpeaking = false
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
        wsQueue.async { [transportBox] in
            transportBox.sendJSONObject(payload)
        }
    }

    func sendVideoFrameJPEG(_ jpegData: Data) {
        guard isConnected, setupCompleted, !jpegData.isEmpty else { return }
        wsQueue.async { [transportBox] in
            transportBox.sendVideoJPEG(jpegData)
        }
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
        self.transportBox.setURLSessionTask(task)

        task.resume()
        receiveNextURLSessionMessage(on: task, sid: sid)
    }

    private func receiveNextURLSessionMessage(on task: URLSessionWebSocketTask, sid: Int) {
        let localPlayback = playbackBuffer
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

                // Decode JSON & enqueue 24kHz PCM directly on this background thread (ZERO MainActor audio lag!).
                let event = payloadData.flatMap { Self.parseAndEnqueueOffMain($0, playbackBuffer: localPlayback) }

                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.wsTask === task else { return }
                    if let event {
                        self.applyParsedServerEvent(event, sid: sid)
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
        self.transportBox.setNWConnection(conn)

        conn.stateUpdateHandler = { [weak self] state in
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                switch state {
                case .ready:
                    self.statusText = "已建立行動通道，正在初始化語音模型..."
                    self.sendSetupMessage(resumptionHandle: handle)
                    self.receiveNextNWMessage(on: conn, sid: sid)
                case .waiting:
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
        let payload: [String: Any] = ["setup": setupBody]
        wsQueue.async { [transportBox] in
            transportBox.sendJSONObject(payload)
        }
    }

    private func receiveNextNWMessage(on conn: NWConnection, sid: Int) {
        let localPlayback = playbackBuffer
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

            let event: LiveServerParsedEvent? = {
                guard let data, !data.isEmpty,
                      (wsMeta == nil || wsMeta?.opcode == .text || wsMeta?.opcode == .binary) else { return nil }
                return Self.parseAndEnqueueOffMain(data, playbackBuffer: localPlayback)
            }()

            Task { @MainActor in
                guard self.sessionID == sid, self.nwConnection === conn else { return }
                if let event {
                    self.applyParsedServerEvent(event, sid: sid)
                }
                if self.sessionID == sid, self.nwConnection === conn {
                    self.receiveNextNWMessage(on: conn, sid: sid)
                }
            }
        }
    }

    /// Runs completely off MainActor so large Base64 PCM frames never block SwiftUI or audio scheduling.
    private nonisolated static func parseAndEnqueueOffMain(
        _ data: Data,
        playbackBuffer: LivePCMPlaybackBuffer
    ) -> LiveServerParsedEvent? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var event = LiveServerParsedEvent()

        if root["setupComplete"] != nil {
            event.isSetupComplete = true
            return event
        }

        if let update = root["sessionResumptionUpdate"] as? [String: Any],
           let resumable = update["resumable"] as? Bool, resumable,
           let newHandle = update["newHandle"] as? String, !newHandle.isEmpty {
            event.resumptionHandle = newHandle
        }

        if root["goAway"] != nil {
            event.isGoAway = true
        }

        if let serverContent = root["serverContent"] as? [String: Any] {
            if let interrupted = serverContent["interrupted"] as? Bool, interrupted {
                playbackBuffer.clear()
                event.isInterrupted = true
            }

            if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
               let chunk = inputTrans["text"] as? String, !chunk.isEmpty {
                event.inputTranscriptChunk = chunk
            }

            if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
               let chunk = outputTrans["text"] as? String, !chunk.isEmpty {
                event.outputTranscriptChunk = chunk
            }

            if let modelTurn = serverContent["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let inlineData = part["inlineData"] as? [String: Any],
                       let mime = inlineData["mimeType"] as? String,
                       mime.lowercased().hasPrefix("audio/"),
                       let b64 = inlineData["data"] as? String,
                       let pcmData = Data(base64Encoded: b64) {
                        playbackBuffer.enqueue(pcm16LittleEndian: pcmData)
                        event.receivedAudio = true
                    }
                }
            }

            let turnDone = (serverContent["turnComplete"] as? Bool) == true
            let genDone = (serverContent["generationComplete"] as? Bool) == true
            if turnDone || genDone {
                playbackBuffer.markTurnEnded()
            }
            if turnDone {
                event.isTurnComplete = true
            }
        }

        return event
    }

    private func applyParsedServerEvent(_ event: LiveServerParsedEvent, sid: Int) {
        if event.isSetupComplete {
            setupTimeoutTask?.cancel()
            setupTimeoutTask = nil
            setupCompleted = true
            isConnecting = false
            isConnected = true
            reconnectAttempts = 0
            transportBox.setReadyToSendAudio(true)
            do {
                try startAudioEngineGraph()
                resampler.setMuted(isMicMuted)
                resampler.setSendingEnabled(true)
                startSpeakingStateMonitor(sid: sid)
                statusText = activeEnableGoogleSearch ? "已連線・Google 搜尋已開啟" : "已連線・可直接說話"
            } catch {
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid else { return }
                    do {
                        try await self.configureVoiceChatAudioSessionAsync(fallbackSpeakerOnly: true)
                        guard self.sessionID == sid else { return }
                        try self.startAudioEngineGraph()
                        self.resampler.setMuted(self.isMicMuted)
                        self.resampler.setSendingEnabled(true)
                        self.startSpeakingStateMonitor(sid: sid)
                        self.statusText = self.activeEnableGoogleSearch
                            ? "已連線（揚聲器）・含搜尋"
                            : "已連線（揚聲器）・可直接說話"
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

        if let handle = event.resumptionHandle {
            resumptionHandle = handle
        }

        if event.isGoAway {
            statusText = "連線即將刷新，自動續接中..."
            attemptAutoResume(sid: sid)
            return
        }

        if event.isInterrupted {
            isModelSpeaking = false
            flushPendingTranscripts()
        }

        if let chunk = event.inputTranscriptChunk {
            liveUserTranscript += chunk
        }

        if let chunk = event.outputTranscriptChunk {
            liveModelTranscript += chunk
        }

        if event.receivedAudio && !isModelSpeaking {
            isModelSpeaking = true
        }

        if event.isTurnComplete {
            flushPendingTranscripts()
        }
    }

    private func startSpeakingStateMonitor(sid: Int) {
        speakingMonitorTask?.cancel()
        speakingMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self, self.sessionID == sid, self.isConnected else { break }
                let playing = self.playbackBuffer.isAudiblyPlaying
                if self.isModelSpeaking != playing {
                    self.isModelSpeaking = playing
                }
            }
        }
    }

    private func handleServerClose(sid: Int, codeDesc: String, reason: String) {
        // If setup was rejected while Google Search was enabled, automatically retry once without Search!
        if !setupCompleted && activeEnableGoogleSearch && !didFallbackWithoutSearch {
            didFallbackWithoutSearch = true
            activeEnableGoogleSearch = false
            statusText = "此金鑰不支援即時搜尋，自動改用純對話模式連線..."
            Task { @MainActor [weak self] in
                guard let self, self.sessionID == sid else { return }
                await self.openConnection(resumingWith: nil, forceStandardSession: false)
            }
            return
        }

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

    private func closeActiveTransport() {
        transportBox.clear()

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

    // MARK: - Full-Duplex Audio Engine (16kHz Mic Tap + Real-Time 24kHz AVAudioSourceNode Ring Buffer)

    private func configureVoiceChatAudioSessionAsync(fallbackSpeakerOnly: Bool) async throws {
        try await Task.detached(priority: .userInitiated) {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            let options: AVAudioSession.CategoryOptions = fallbackSpeakerOnly
                ? [.defaultToSpeaker]
                : [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
            // `.voiceChat` enables hardware AEC while letting AirPods/iPhone keep their native Bluetooth cadence.
            try session.setCategory(.playAndRecord, mode: .voiceChat, options: options)
            try session.setActive(true)
        }.value
        audioSessionActive = true
    }

    private func startAudioEngineGraph() throws {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        if let oldSource = sourceNode {
            audioEngine.detach(oldSource)
            sourceNode = nil
        }
        audioEngine.reset()

        let localPlayback = playbackBuffer
        let renderSource = AVAudioSourceNode(format: playbackFormat24k) { _, _, frameCount, audioBufferList -> OSStatus in
            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let first = ablPointer.first, let mData = first.mData else { return noErr }
            let outPtr = mData.assumingMemoryBound(to: Float.self)
            let frames = Int(frameCount)
            localPlayback.render(into: outPtr, frameCount: frames)
            if ablPointer.count > 1 {
                for idx in 1..<ablPointer.count {
                    if let otherData = ablPointer[idx].mData {
                        otherData.copyMemory(from: mData, byteCount: frames * MemoryLayout<Float>.size)
                    }
                }
            }
            return noErr
        }
        sourceNode = renderSource
        audioEngine.attach(renderSource)
        audioEngine.connect(renderSource, to: audioEngine.mainMixerNode, format: playbackFormat24k)

        let inputNode = audioEngine.inputNode
        let outputFormat = inputNode.outputFormat(forBus: 0)
        let hardwareFormat = inputNode.inputFormat(forBus: 0)
        guard outputFormat.sampleRate > 0 || hardwareFormat.sampleRate > 0 else {
            throw NSError(
                domain: "BW1300GeminiLive",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "找不到可用的麥克風輸入格式，請重新開啟即時對話。"]
            )
        }

        if outputFormat.sampleRate > 0, outputFormat.channelCount > 0 {
            resampler.configure(from: outputFormat)
        } else if hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 {
            resampler.configure(from: hardwareFormat)
        } else {
            resampler.clearConverter()
        }
        let localResampler = resampler
        let localTransport = transportBox
        let localWSQueue = wsQueue
        let sid = sessionID

        // Pass `format: nil` so CoreAudio binds to the bus's true live format even when AirPods/Bluetooth HFP
        // switches between 16 kHz / 24 kHz / 48 kHz; LiveAudioResampler dynamically adapts to each buffer's format.
        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            let (chunk, level) = localResampler.process(buffer: buffer)
            // Send audio chunk directly on wsQueue (NEVER blocking MainActor!).
            if let chunk {
                localWSQueue.async {
                    localTransport.sendAudioPCM16k(chunk)
                }
            }
            if level > 0.01 || chunk != nil {
                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.isConnected else { return }
                    let now = Date().timeIntervalSinceReferenceDate
                    if now - self.lastLevelUpdateAt > 0.12 {
                        self.lastLevelUpdateAt = now
                        self.micLevel = level
                    }
                }
            }
        }

        audioEngine.prepare()
        try audioEngine.start()
    }

    private func teardownAudioEngine(deactivateSession: Bool) {
        if audioEngine.isRunning {
            audioEngine.stop()
        }
        audioEngine.inputNode.removeTap(onBus: 0)
        if let oldSource = sourceNode {
            audioEngine.detach(oldSource)
            sourceNode = nil
        }
        audioEngine.reset()

        if deactivateSession && audioSessionActive {
            audioSessionActive = false
            Task.detached(priority: .utility) {
                try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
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

// MARK: - Gemini 4 Live Translate End-to-End Speech-to-Speech Interpreter (`gemini-4-live-translate`)

private final class LiveMuteBox: @unchecked Sendable {
    private let lock = NSLock()
    private var muted = false

    func setMuted(_ value: Bool) {
        lock.lock()
        muted = value
        lock.unlock()
    }

    var isMuted: Bool {
        lock.lock()
        let v = muted
        lock.unlock()
        return v
    }
}

/// Real-time end-to-end speech-to-speech simultaneous interpreter backed by `gemini-4-live-translate`.
/// Streams raw 16kHz PCM from iPhone's far-field mic directly to Gemini (skipping Apple SFSpeechRecognizer!)
/// and plays 24kHz natural translated speech straight into AirPods / BW1300 glasses (A2DP stereo) or iPhone speaker (AEC).
/// Works completely standalone — no smart glasses required.
@MainActor
final class GeminiLiveTranslateEngine: ObservableObject {
    static let defaultModel = "gemini-4-live-translate"

    @Published var isConnecting = false
    @Published var isRunning = false
    @Published var isModelSpeaking = false
    @Published var micLevel: Float = 0
    @Published var liveInputTranscript = ""
    @Published var liveOutputTranscript = ""
    @Published var statusText = "點擊下方 ▶ 開始即時直譯（自動辨識 70+ 語）"
    @Published var lastErrorMessage: String?

    /// Invoked whenever a translated utterance finishes (or pauses cleanly) so BridgeViewModel appends a bilingual card.
    var onCommitLivePair: (@MainActor (
        _ sourceText: String,
        _ translatedText: String,
        _ sourceLanguage: InterpreterLanguage,
        _ targetLanguage: InterpreterLanguage
    ) -> Void)?
    /// Invoked when an error occurs so BridgeViewModel can surface it or offer legacy fallback.
    var onEngineError: (@MainActor (_ message: String, _ suggestLegacyFallback: Bool) -> Void)?

    private let wsQueue = DispatchQueue(label: "bw1300.gemini.livetranslate.ws", qos: .userInitiated)
    private let audioEngine = AVAudioEngine()
    private var resampler = LiveAudioResampler()
    private var audioGraphFence: R42TranslateReceiveFence?
    private var inputTapInstalled = false
    private let playbackBuffer = LivePCMPlaybackBuffer()
    private let transportBox = LiveTransportBox()
    private let outputMuteBox = LiveMuteBox()
    private let playbackFormat24k = AVAudioFormat(
        commonFormat: .pcmFormatFloat32,
        sampleRate: 24_000,
        channels: 1,
        interleaved: false
    )!

    private var receiveFence: R42TranslateReceiveFence?
    private var sourceNode: AVAudioSourceNode?
    private var urlSession: URLSession?
    private var urlSessionDelegate: LiveURLSessionDelegate?
    private var wsTask: URLSessionWebSocketTask?
    private var nwConnection: NWConnection?
    private var sessionID: Int = 0
    private var setupCompleted = false
    private let audioSessionWork = R42AudioSessionWork()
    private var reconnectAttempts = 0
    private var reconnectTask: Task<Void, Never>?
    private var routeRebuildTask: Task<Void, Never>?
    private var setupTimeoutTask: Task<Void, Never>?
    private var speakingMonitorTask: Task<Void, Never>?
    private var segmentFlushTask: Task<Void, Never>?
    private var segmentFlushTicket = UUID()
    private var routeObserver: NSObjectProtocol?
    private var lastLevelUpdateAt: TimeInterval = 0

    private var activeAPIKey = ""
    private var activeRecordSourceLanguage: InterpreterLanguage = .traditionalChinese
    private var activeTargetLanguage: InterpreterLanguage = .traditionalChinese
    private var activeHeadsetMode: InterpreterHeadsetMode = .airPods
    private var activeVoiceStyle: InterpreterVoiceStyle = .voiceReplication
    private var activePreferCellular = false

    init() {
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

    func start(
        apiKey: String,
        recordSourceLanguage: InterpreterLanguage = .traditionalChinese,
        targetLanguage: InterpreterLanguage,
        headsetMode: InterpreterHeadsetMode,
        voiceStyle: InterpreterVoiceStyle,
        preferCellular: Bool,
        outputMuted: Bool
    ) async {
        guard !Task.isCancelled else { return }
        stop(deactivateAudioSession: false, userInitiated: false)
        let startSID = sessionID

        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            let msg = "尚未設定 Gemini API Key，請先到「設定」頁輸入後即可開始同聲傳譯。"
            lastErrorMessage = msg
            onEngineError?(msg, false)
            return
        }

        lastErrorMessage = nil
        isConnecting = true
        statusText = "正在確認麥克風權限..."

        let micAllowed = await AVAudioApplication.requestRecordPermission()

        // A stopped or superseded start must never revive the old session.
        guard sessionID == startSID else { return }

        guard !Task.isCancelled else {
            stop(deactivateAudioSession: false, userInitiated: true)
            return
        }

        guard micAllowed else {
            isConnecting = false
            let msg = VoiceAssistantError.micPermissionDenied.localizedDescription
            statusText = "需要麥克風權限"
            lastErrorMessage = msg
            onEngineError?(msg, false)
            return
        }

        activeAPIKey = trimmedKey
        activeRecordSourceLanguage = recordSourceLanguage
        activeTargetLanguage = targetLanguage
        activeHeadsetMode = headsetMode
        activeVoiceStyle = voiceStyle
        activePreferCellular = preferCellular
        outputMuteBox.setMuted(outputMuted)
        reconnectAttempts = 0

        await openConnection(forceStandardSession: false)
    }

    func stop(deactivateAudioSession: Bool = false, userInitiated: Bool = true) {
        sessionID += 1
        reconnectTask?.cancel()
        reconnectTask = nil
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil
        routeRebuildTask?.cancel()
        routeRebuildTask = nil
        speakingMonitorTask?.cancel()
        speakingMonitorTask = nil
        segmentFlushTask?.cancel()
        segmentFlushTask = nil

        commitPendingTranscripts()

        resampler.reset()
        playbackBuffer.clear()
        teardownAudioEngine(deactivateSession: deactivateAudioSession)
        closeActiveTransport()

        setupCompleted = false
        isConnecting = false
        isRunning = false
        isModelSpeaking = false
        micLevel = 0

        if userInitiated {
            statusText = "已暫停，點擊 ▶ 繼續即時直譯"
        }
    }

    func setOutputMuted(_ muted: Bool) {
        outputMuteBox.setMuted(muted)
        if muted {
            playbackBuffer.clear()
            isModelSpeaking = false
        }
    }

    // MARK: - WebSocket Lifecycle

    private func openConnection(forceStandardSession: Bool) async {
        sessionID += 1
        let sid = sessionID
        setupCompleted = false
        isConnecting = true
        statusText = "正在連線 Gemini Live 直譯..."

        do {
            try await configureInterpreterAudioSessionAsync(
                headsetMode: activeHeadsetMode,
                fallbackSpeakerOnly: activeHeadsetMode == .speaker
            )
        } catch {
            guard sid == sessionID else { return }
            if Task.isCancelled {
                stop(deactivateAudioSession: false, userInitiated: true)
                return
            }

            do {
                try await configureInterpreterAudioSessionAsync(headsetMode: .speaker, fallbackSpeakerOnly: true)
            } catch {
                guard sid == sessionID else { return }
                if Task.isCancelled {
                    stop(deactivateAudioSession: false, userInitiated: true)
                    return
                }
                isConnecting = false
                let msg = "無法啟動音訊裝置：\(error.localizedDescription)"
                lastErrorMessage = msg
                statusText = "音訊啟動失敗"
                onEngineError?(msg, false)
                return
            }
        }

        guard sid == sessionID else { return }
        if Task.isCancelled {
            stop(deactivateAudioSession: false, userInitiated: true)
            return
        }

        guard let encodedKey = activeAPIKey.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed),
              let url = URL(string: "wss://generativelanguage.googleapis.com/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent?key=\(encodedKey)") else {
            isConnecting = false
            let msg = "API Key 格式無法建立即時直譯連線。"
            lastErrorMessage = msg
            onEngineError?(msg, false)
            return
        }

        setupTimeoutTask?.cancel()
        setupTimeoutTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 14_000_000_000)
            guard !Task.isCancelled, let self, self.sessionID == sid, !self.setupCompleted else { return }
            self.handleFailure(
                sid: sid,
                message: "連線 Gemini Live 直譯逾時（14 秒），請確認網路暢通，或於右上角切回「備援辨識」。",
                allowAutoReconnect: false,
                suggestFallback: true
            )
        }

        if activePreferCellular && !forceStandardSession {
            openCellularNWWebSocket(url: url, sid: sid)
        } else {
            openStandardURLSessionWebSocket(url: url, sid: sid)
        }
    }

    private func ownsStandardTransport(
        sid: Int, delegate: LiveURLSessionDelegate
    ) -> Bool {
        sessionID == sid && urlSessionDelegate === delegate
    }

    private func ownsCellularTransport(
        sid: Int, connection: NWConnection
    ) -> Bool {
        sessionID == sid && nwConnection === connection
    }

    private func openStandardURLSessionWebSocket(url: URL, sid: Int) {
        closeActiveTransport()
        receiveFence = R42TranslateReceiveFence()

        let delegate = LiveURLSessionDelegate()
        delegate.onOpen = { [weak self, weak delegate] in
            Task { @MainActor [weak self, weak delegate] in
                guard let self, let delegate,
                      self.ownsStandardTransport(
                        sid: sid, delegate: delegate
                      ) else { return }
                self.statusText = "已建立通道，正在初始化直譯引擎..."
                self.sendTranslateSetupMessage()
            }
        }
        delegate.onClose = { [weak self, weak delegate] closeCode, reasonData in
            let reason = Self.decodeCloseReason(reasonData)
            Task { @MainActor [weak self, weak delegate] in
                guard let self, let delegate,
                      self.ownsStandardTransport(
                        sid: sid, delegate: delegate
                      ) else { return }
                self.handleServerClose(sid: sid, codeDesc: "\(closeCode.rawValue)", reason: reason)
            }
        }
        delegate.onCompleteWithError = { [weak self, weak delegate] error in
            Task { @MainActor [weak self, weak delegate] in
                guard let self, let delegate,
                      self.ownsStandardTransport(
                        sid: sid, delegate: delegate
                      ) else { return }
                let nsErr = error as NSError
                if nsErr.domain == NSURLErrorDomain && nsErr.code == NSURLErrorCancelled { return }
                self.handleFailure(
                    sid: sid,
                    message: "網路連線失敗：\(error.localizedDescription)",
                    allowAutoReconnect: self.setupCompleted,
                    suggestFallback: !self.setupCompleted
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
        self.transportBox.setURLSessionTask(task)

        task.resume()
        receiveNextURLSessionMessage(on: task, sid: sid)
    }

    private func receiveNextURLSessionMessage(on task: URLSessionWebSocketTask, sid: Int) {
        guard let fence = receiveFence else { return }
        let localPlayback = playbackBuffer
        let localMute = outputMuteBox
        task.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(let message):
                let payloadData: Data?
                switch message {
                case .string(let text): payloadData = text.data(using: .utf8)
                case .data(let data): payloadData = data
                @unknown default: payloadData = nil
                }

                let event = payloadData.flatMap {
                    Self.parseAndEnqueueOffMain($0, playbackBuffer: localPlayback, muteBox: localMute, fence: fence)
                }

                Task { @MainActor [weak self] in
                    guard let self, self.sessionID == sid, self.wsTask === task else { return }
                    if let event {
                        self.applyServerEvent(event, sid: sid)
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
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    guard self.sessionID == sid, self.wsTask === task else { return }
                    self.handleFailure(
                        sid: sid,
                        message: "即時直譯連線中斷：\(error.localizedDescription)",
                        allowAutoReconnect: self.setupCompleted,
                        suggestFallback: !self.setupCompleted
                    )
                }
            }
        }
    }

    private func openCellularNWWebSocket(url: URL, sid: Int) {
        closeActiveTransport()
        receiveFence = R42TranslateReceiveFence()

        let wsOptions = NWProtocolWebSocket.Options()
        wsOptions.autoReplyPing = true
        wsOptions.maximumMessageSize = 16 * 1024 * 1024

        let params = NWParameters.tls
        params.defaultProtocolStack.applicationProtocols.insert(wsOptions, at: 0)
        params.requiredInterfaceType = .cellular

        let conn = NWConnection(to: .url(url), using: params)
        self.nwConnection = conn
        self.transportBox.setNWConnection(conn)

        conn.stateUpdateHandler = { [weak self, weak conn] state in
            Task { @MainActor [weak self, weak conn] in
                guard let self, let conn,
                      self.ownsCellularTransport(
                        sid: sid, connection: conn
                      ) else { return }
                switch state {
                case .ready:
                    self.statusText = "已建立行動通道，正在初始化直譯引擎..."
                    self.sendTranslateSetupMessage()
                    self.receiveNextNWMessage(on: conn, sid: sid)
                case .waiting:
                    self.statusText = "改用系統網路連線..."
                    self.openStandardURLSessionWebSocket(url: url, sid: sid)
                case .failed:
                    if !self.setupCompleted {
                        self.openStandardURLSessionWebSocket(url: url, sid: sid)
                    } else {
                        self.handleFailure(
                            sid: sid,
                            message: "行動網路直譯連線中斷。",
                            allowAutoReconnect: true,
                            suggestFallback: false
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

    private func receiveNextNWMessage(on conn: NWConnection, sid: Int) {
        guard let fence = receiveFence else { return }
        let localPlayback = playbackBuffer
        let localMute = outputMuteBox
        conn.receiveMessage { [weak self] data, context, _, error in
            guard let self else { return }
            if let error {
                Task { @MainActor in
                    guard self.ownsCellularTransport(
                        sid: sid, connection: conn
                    ) else { return }
                    self.handleFailure(
                        sid: sid,
                        message: "即時直譯連線中斷：\(error.localizedDescription)",
                        allowAutoReconnect: self.setupCompleted,
                        suggestFallback: !self.setupCompleted
                    )
                }
                return
            }

            let wsMeta = context?.protocolMetadata(definition: NWProtocolWebSocket.definition) as? NWProtocolWebSocket.Metadata
            if wsMeta?.opcode == .close {
                let codeDesc = wsMeta.map { Self.describeCloseCode($0.closeCode) } ?? "closed"
                let reason = Self.decodeCloseReason(data)
                Task { @MainActor in
                    guard self.ownsCellularTransport(
                        sid: sid, connection: conn
                    ) else { return }
                    self.handleServerClose(sid: sid, codeDesc: codeDesc, reason: reason)
                }
                return
            }

            let event: LiveServerParsedEvent? = {
                guard let data, !data.isEmpty,
                      (wsMeta == nil || wsMeta?.opcode == .text || wsMeta?.opcode == .binary) else { return nil }
                return Self.parseAndEnqueueOffMain(data, playbackBuffer: localPlayback, muteBox: localMute, fence: fence)
            }()

            Task { @MainActor in
                guard self.sessionID == sid, self.nwConnection === conn else { return }
                if let event {
                    self.applyServerEvent(event, sid: sid)
                }
                if self.sessionID == sid, self.nwConnection === conn {
                    self.receiveNextNWMessage(on: conn, sid: sid)
                }
            }
        }
    }

    private func sendTranslateSetupMessage() {
        guard let fence = receiveFence else { return }
        var generationConfig: [String: Any] = [
            "responseModalities": ["AUDIO"],
            "translationConfig": [
                "targetLanguageCode": activeTargetLanguage.liveBCP47Code,
                "echoTargetLanguage": false
            ]
        ]
        if let voiceName = activeVoiceStyle.prebuiltVoiceName {
            generationConfig["speechConfig"] = [
                "voiceConfig": [
                    "prebuiltVoiceConfig": [
                        "voiceName": voiceName
                    ]
                ]
            ]
        }

        let setupBody: [String: Any] = [
            "model": "models/\(Self.defaultModel)",
            "systemInstruction": [
                "parts": [
                    ["text": Self.translationSystemInstruction(for: activeTargetLanguage)]
                ]
            ],
            "inputAudioTranscription": [String: Any](),
            "outputAudioTranscription": [String: Any](),
            "generationConfig": generationConfig
        ]

        let payload: [String: Any] = ["setup": setupBody]
        wsQueue.async { [transportBox, fence] in
            let _: Void? = fence.withActive {
                transportBox.sendJSONObject(payload)
            }
        }
    }

    private static func translationSystemInstruction(for target: InterpreterLanguage) -> String {
        switch target {
        case .traditionalChinese:
            return "Translate speech naturally and idiomatically into Traditional Chinese (Taiwan usage, 台灣日常口語與繁體中文用語). Keep brand names, product names, and proper nouns accurate."
        case .english:
            return "Translate speech naturally and idiomatically into clear spoken English. Keep proper nouns and brand names accurate."
        case .japanese:
            return "Translate speech naturally into polite, idiomatic spoken Japanese. Keep proper nouns and brand names accurate."
        case .korean:
            return "Translate speech naturally into polite, idiomatic spoken Korean. Keep proper nouns and brand names accurate."
        }
    }

    private nonisolated static func parseAndEnqueueOffMain(
        _ data: Data,
        playbackBuffer: LivePCMPlaybackBuffer,
        muteBox: LiveMuteBox,
        fence: R42TranslateReceiveFence
    ) -> LiveServerParsedEvent? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }

        var event = LiveServerParsedEvent()
        var pcmChunks: [Data] = []
        var shouldEndTurn = false
        if root["setupComplete"] != nil {
            event.isSetupComplete = true
            return fence.withActive { event }
        }
        if root["goAway"] != nil {
            event.isGoAway = true
        }

        if let serverContent = root["serverContent"] as? [String: Any] {
            if let interrupted = serverContent["interrupted"] as? Bool, interrupted {
                event.isInterrupted = true
            }

            if let inputTrans = serverContent["inputTranscription"] as? [String: Any],
               let chunk = inputTrans["text"] as? String, !chunk.isEmpty {
                event.inputTranscriptChunk = chunk
            }

            if let outputTrans = serverContent["outputTranscription"] as? [String: Any],
               let chunk = outputTrans["text"] as? String, !chunk.isEmpty {
                event.outputTranscriptChunk = chunk
            }

            if let modelTurn = serverContent["modelTurn"] as? [String: Any],
               let parts = modelTurn["parts"] as? [[String: Any]] {
                for part in parts {
                    if let inlineData = part["inlineData"] as? [String: Any],
                       let mime = inlineData["mimeType"] as? String,
                       mime.lowercased().hasPrefix("audio/"),
                       let b64 = inlineData["data"] as? String,
                       let pcmData = Data(base64Encoded: b64) {
                        pcmChunks.append(pcmData)
                    }
                }
            }

            let turnDone = (serverContent["turnComplete"] as? Bool) == true
            let genDone = (serverContent["generationComplete"] as? Bool) == true
            shouldEndTurn = turnDone || genDone
            if turnDone {
                event.isTurnComplete = true
            }
        }
        return fence.withActive {
            if event.isInterrupted {
                playbackBuffer.clear()
            }
            for pcmData in pcmChunks {
                if !muteBox.isMuted {
                    playbackBuffer.enqueue(pcm16LittleEndian: pcmData)
                    event.receivedAudio = true
                }
            }
            if shouldEndTurn {
                playbackBuffer.markTurnEnded()
            }
            return event
        }
    }

    private func applyServerEvent(_ event: LiveServerParsedEvent, sid: Int) {
        if event.isSetupComplete {
            setupTimeoutTask?.cancel()
            setupTimeoutTask = nil
            setupCompleted = true
            isConnecting = false
            isRunning = true
            reconnectAttempts = 0
            transportBox.setReadyToSendAudio(true)

            do {
                try startAudioEngineGraph()
                resampler.setMuted(false)
                resampler.setSendingEnabled(true)
                startSpeakingStateMonitor(sid: sid)
                statusText = "聆聽直譯中 · 自動偵測 70+ 語"
            } catch {
                guard let fallbackFence = receiveFence else { return }
                Task { @MainActor [weak self] in
                    guard !Task.isCancelled, let self,
                          self.sessionID == sid,
                          self.receiveFence === fallbackFence else { return }
                    do {
                        try await self.configureInterpreterAudioSessionAsync(headsetMode: .speaker, fallbackSpeakerOnly: true)
                        guard !Task.isCancelled,
                              self.sessionID == sid,
                              self.receiveFence === fallbackFence else { return }
                        try self.startAudioEngineGraph()
                        self.resampler.setMuted(false)
                        self.resampler.setSendingEnabled(true)
                        self.startSpeakingStateMonitor(sid: sid)
                        self.statusText = "聆聽直譯中 · 手機喇叭防回音"
                    } catch {
                        guard !Task.isCancelled,
                              self.sessionID == sid,
                              self.receiveFence === fallbackFence else { return }
                        self.handleFailure(
                            sid: sid,
                            message: "麥克風與播音引擎啟動失敗：\(error.localizedDescription)",
                            allowAutoReconnect: false,
                            suggestFallback: false
                        )
                    }
                }
            }
            return
        }

        applyTranscriptEvent(event, sid: sid)
    }

    private func applyTranscriptEvent(
        _ event: LiveServerParsedEvent,
        sid: Int
    ) {
        guard sid == sessionID,
              let eventFence = receiveFence else { return }

        if event.isInterrupted {
            isModelSpeaking = false
            commitPendingTranscripts()

            guard sid == sessionID,
                  receiveFence === eventFence else { return }
        }

        if let chunk = event.inputTranscriptChunk {
            liveInputTranscript += chunk
            scheduleDebouncedSegmentCommit(sid: sid)
        }

        if let chunk = event.outputTranscriptChunk {
            liveOutputTranscript += chunk
            scheduleDebouncedSegmentCommit(sid: sid)
        }

        if event.isGoAway {
            statusText = "單次連線已達 60 分鐘上限，自動無縫續接中..."
            attemptAutoReconnect(sid: sid)
            return
        }

        if event.receivedAudio &&
            !outputMuteBox.isMuted && !isModelSpeaking {
            isModelSpeaking = true
        }

        if event.isTurnComplete {
            commitPendingTranscripts()
        }
    }

    private func scheduleDebouncedSegmentCommit(sid: Int) {
        segmentFlushTask?.cancel()
        segmentFlushTask = nil
        segmentFlushTicket = UUID()

        guard sid == sessionID,
              let fence = receiveFence else { return }

        let ticket = segmentFlushTicket

        segmentFlushTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_300_000_000)
            guard !Task.isCancelled, let self else { return }

            self.flushDebouncedSegment(
                sid: sid, fence: fence, ticket: ticket
            )
        }
    }

    private func flushDebouncedSegment(
        sid: Int,
        fence: R42TranslateReceiveFence,
        ticket: UUID
    ) {
        guard sid == sessionID,
              receiveFence === fence,
              segmentFlushTicket == ticket,
              isRunning else { return }

        segmentFlushTask = nil

        if !liveOutputTranscript.trimmingCharacters(
            in: .whitespacesAndNewlines
        ).isEmpty {
            commitPendingTranscripts()
        }
    }

    func discardPendingTranscripts() {
        segmentFlushTask?.cancel()
        segmentFlushTask = nil
        segmentFlushTicket = UUID()

        if !liveInputTranscript.isEmpty {
            liveInputTranscript = ""
        }

        if !liveOutputTranscript.isEmpty {
            liveOutputTranscript = ""
        }
    }

    private func commitPendingTranscripts() {
        let src = liveInputTranscript.trimmingCharacters(
            in: .whitespacesAndNewlines
        )
        let tgt = liveOutputTranscript.trimmingCharacters(
            in: .whitespacesAndNewlines
        )

        let sourceLanguage = activeRecordSourceLanguage
        let targetLanguage = activeTargetLanguage

        discardPendingTranscripts()

        guard !src.isEmpty || !tgt.isEmpty else { return }

        onCommitLivePair?(
            src.isEmpty ? "（語音直譯）" : src,
            tgt,
            sourceLanguage,
            targetLanguage
        )
    }

    private func startSpeakingStateMonitor(sid: Int) {
        speakingMonitorTask?.cancel()
        speakingMonitorTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 120_000_000)
                guard !Task.isCancelled, let self, self.sessionID == sid, self.isRunning else { break }
                let playing = !self.outputMuteBox.isMuted && self.playbackBuffer.isAudiblyPlaying
                if self.isModelSpeaking != playing {
                    self.isModelSpeaking = playing
                }
            }
        }
    }

    private func handleServerClose(sid: Int, codeDesc: String, reason: String) {
        let lower = reason.lowercased()
        let friendly: String
        let suggestFallback: Bool
        if lower.contains("inactivity") {
            friendly = "超過 2 分鐘未收到語音，即時直譯已自動休眠，點 ▶ 即可繼續。"
            suggestFallback = false
        } else if lower.contains("quota") || lower.contains("resource_exhausted") || lower.contains("429") || lower.contains("rate") {
            friendly = "免費方案目前達到 Live 直譯配額上限，請稍候片刻再試，或點右上角切回「備援辨識」。"
            suggestFallback = true
        } else if lower.contains("not found") || lower.contains("unsupported") || lower.contains("permission") {
            friendly = "此 API Key 目前尚未開通 \(Self.defaultModel)（\(reason)），建議先切回右上角「備援辨識」。"
            suggestFallback = true
        } else if !reason.isEmpty {
            friendly = "即時直譯已關閉（\(codeDesc)）：\(reason)"
            suggestFallback = !setupCompleted
        } else {
            friendly = "即時直譯連線已結束（\(codeDesc)）。"
            suggestFallback = !setupCompleted
        }

        let canReconnect = setupCompleted && !lower.contains("inactivity") && !lower.contains("quota") && !lower.contains("not found")
        handleFailure(sid: sid, message: friendly, allowAutoReconnect: canReconnect, suggestFallback: suggestFallback)
    }

    private func handleFailure(sid: Int, message: String, allowAutoReconnect: Bool, suggestFallback: Bool) {
        guard sid == sessionID else { return }
        if allowAutoReconnect && reconnectAttempts < 2 {
            attemptAutoReconnect(sid: sid)
            return
        }
        stop(deactivateAudioSession: false, userInitiated: false)
        lastErrorMessage = message
        statusText = "直譯連線已中斷"
        onEngineError?(message, suggestFallback)
    }

    private func attemptAutoReconnect(sid: Int) {
        guard sid == sessionID, reconnectAttempts < 2 else { return }

        reconnectAttempts += 1
        let attempt = reconnectAttempts

        // Invalidate callbacks from the previous connection immediately.
        sessionID += 1
        let reconnectSID = sessionID

        reconnectTask?.cancel()
        setupTimeoutTask?.cancel()
        setupTimeoutTask = nil

        resampler.setSendingEnabled(false)
        closeActiveTransport()

        setupCompleted = false
        isRunning = false
        isConnecting = true
        statusText = "正在重新連線直譯引擎（第 \(attempt) 次）..."

        reconnectTask = Task { @MainActor [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(attempt) * 700_000_000
            )

            guard !Task.isCancelled,
                  let self,
                  self.sessionID == reconnectSID,
                  self.isConnecting else { return }

            await self.openConnection(forceStandardSession: false)

            // Do not clear a newer session's reconnect task.
            if self.sessionID == reconnectSID + 1 {
                self.reconnectTask = nil
            }
        }
    }

    private func closeActiveTransport() {
        audioSessionWork.cancelConfiguration()
        if audioGraphFence != nil || inputTapInstalled ||
            sourceNode != nil || audioEngine.isRunning {
            resetAudioGraph()
        }
        receiveFence?.invalidate()
        receiveFence = nil
        playbackBuffer.clear()
        transportBox.clear()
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
            let context = NWConnection.ContentContext(identifier: "liveTranslateClose", metadata: [meta])
            conn.send(content: nil, contentContext: context, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
        }

        commitPendingTranscripts()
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
        case .protocolCode(let defined): return "\(defined)"
        case .applicationCode(let raw): return "\(raw)"
        case .privateCode(let raw): return "\(raw)"
        @unknown default: return "unknown"
        }
    }

    // MARK: - Audio Engine (Far-Field iPhone Mic → AirPods/Glasses A2DP Stereo, or Speaker Hardware AEC)

    private func configureInterpreterAudioSessionAsync(
        headsetMode: InterpreterHeadsetMode,
        fallbackSpeakerOnly: Bool
    ) async throws {
        let sid = sessionID
        try Task.checkCancellation()

        try await audioSessionWork.configure {
            let session = AVAudioSession.sharedInstance()
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
            if fallbackSpeakerOnly || headsetMode == .speaker {
                // Hardware Acoustic Echo Cancellation (AEC) lets standalone iPhone speaker play translations
                // without feeding its own Chinese voice back into the microphone.
                try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.defaultToSpeaker])
                try? session.overrideOutputAudioPort(.speaker)
                if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try? session.setPreferredInput(builtInMic)
                }
            } else {
                // AirPods (default) or BW1300 glasses:
                // `.videoRecording` activates iPhone's far-field ambient microphone array (crystal clear for TV & room speech),
                // while `.allowBluetoothA2DP` (WITHOUT HFP!) delivers high-fidelity 24kHz stereo straight to the earbuds!
                try session.setCategory(
                    .playAndRecord,
                    mode: .videoRecording,
                    options: [.allowBluetoothA2DP, .defaultToSpeaker]
                )
                try? session.overrideOutputAudioPort(.none)
                if let builtInMic = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                    try? session.setPreferredInput(builtInMic)
                }
            }
            try session.setActive(true)
        }

        guard sid == sessionID else {
            throw CancellationError()
        }
        try Task.checkCancellation()
    }

    private func startAudioEngineGraph() throws {
        guard let fence = receiveFence else {
            throw NSError(
                domain: "BW1300GeminiLiveTranslate",
                code: 3,
                userInfo: [
                    NSLocalizedDescriptionKey:
                        "直譯連線已結束，請重新啟動。"
                ]
            )
        }
        resetAudioGraph()

        let graphFence = R42TranslateReceiveFence()
        audioGraphFence = graphFence
        let localResampler = LiveAudioResampler()
        resampler = localResampler
        lastLevelUpdateAt = 0

        var graphStarted = false
        defer {
            if !graphStarted {
                resetAudioGraph()
            }
        }

        let localPlayback = playbackBuffer
        let renderSource = AVAudioSourceNode(format: playbackFormat24k) { _, _, frameCount, audioBufferList -> OSStatus in
            let ablPointer = UnsafeMutableAudioBufferListPointer(audioBufferList)
            guard let first = ablPointer.first, let mData = first.mData else { return noErr }
            let outPtr = mData.assumingMemoryBound(to: Float.self)
            let frames = Int(frameCount)
            localPlayback.render(into: outPtr, frameCount: frames)
            if ablPointer.count > 1 {
                for idx in 1..<ablPointer.count {
                    if let otherData = ablPointer[idx].mData {
                        otherData.copyMemory(from: mData, byteCount: frames * MemoryLayout<Float>.size)
                    }
                }
            }
            return noErr
        }
        sourceNode = renderSource
        audioEngine.attach(renderSource)
        audioEngine.connect(renderSource, to: audioEngine.mainMixerNode, format: playbackFormat24k)

        let inputNode = audioEngine.inputNode
        let outputFormat = inputNode.outputFormat(forBus: 0)
        let hardwareFormat = inputNode.inputFormat(forBus: 0)
        guard
            (outputFormat.sampleRate > 0 && outputFormat.channelCount > 0) ||
            (hardwareFormat.sampleRate > 0 && hardwareFormat.channelCount > 0)
        else {
            throw NSError(
                domain: "BW1300GeminiLiveTranslate",
                code: 2,
                userInfo: [NSLocalizedDescriptionKey: "找不到可用的麥克風輸入格式，請重新啟動即時直譯。"]
            )
        }

        if outputFormat.sampleRate > 0, outputFormat.channelCount > 0 {
            resampler.configure(from: outputFormat)
        } else if hardwareFormat.sampleRate > 0, hardwareFormat.channelCount > 0 {
            resampler.configure(from: hardwareFormat)
        } else {
            resampler.clearConverter()
        }

        let localTransport = transportBox
        let localWSQueue = wsQueue
        let sid = sessionID

        inputNode.installTap(onBus: 0, bufferSize: 2048, format: nil) { [weak self] buffer, _ in
            let (chunk, level) = localResampler.process(buffer: buffer)
            if let chunk {
                localWSQueue.async {
                    let _: Void? = graphFence.withActive {
                        let _: Void? = fence.withActive {
                            localTransport.sendAudioPCM16k(chunk)
                        }
                    }
                }
            }
            if level > 0.01 || chunk != nil {
                Task { @MainActor [weak self] in
                    guard let self,
                          self.sessionID == sid,
                          self.audioGraphFence === graphFence,
                          self.isRunning else { return }
                    let now = Date().timeIntervalSinceReferenceDate
                    if now - self.lastLevelUpdateAt > 0.12 {
                        self.lastLevelUpdateAt = now
                        self.micLevel = level
                    }
                }
            }
        }

        inputTapInstalled = true
        audioEngine.prepare()
        try audioEngine.start()
        graphStarted = true
    }

    private func resetAudioGraph() {
        audioGraphFence?.invalidate()
        audioGraphFence = nil
        resampler.setSendingEnabled(false)

        if audioEngine.isRunning {
            audioEngine.stop()
        }

        if inputTapInstalled {
            audioEngine.inputNode.removeTap(onBus: 0)
            inputTapInstalled = false
        }

        if let oldSource = sourceNode {
            audioEngine.detach(oldSource)
            sourceNode = nil
        }

        audioEngine.reset()
    }

    private func teardownAudioEngine(deactivateSession: Bool) {
        resetAudioGraph()

        audioSessionWork.stop(deactivate: deactivateSession) {
            try AVAudioSession.sharedInstance().setActive(
                false, options: .notifyOthersOnDeactivation
            )
        }
    }

    private func handleAudioRouteChange(reasonRaw: UInt) {
        guard isRunning, setupCompleted else { return }
        guard let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw) else { return }
        switch reason {
        case .newDeviceAvailable, .oldDeviceUnavailable, .override, .routeConfigurationChange:
            routeRebuildTask?.cancel()
            let sid = sessionID
            routeRebuildTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 350_000_000)
                guard !Task.isCancelled, let self, self.sessionID == sid, self.isRunning else { return }
                do {
                    self.resampler.setSendingEnabled(false)
                    try self.startAudioEngineGraph()
                    self.resampler.setMuted(false)
                    self.resampler.setSendingEnabled(true)
                } catch {
                    self.handleFailure(
                        sid: sid,
                        message: "切換耳機後重啟音訊失敗，請重新點 ▶ 開始直譯。",
                        allowAutoReconnect: false,
                        suggestFallback: false
                    )
                }
            }
        default:
            break
        }
    }
}


/// Serialized AVAudioSession work owned only by the live translate engine.
private final class R42AudioSessionWork: @unchecked Sendable {
    private let queue = DispatchQueue(
        label: "bw1300.r42.translate.audio-session",
        qos: .userInitiated
    )
    private let lock = NSLock()
    private var generation: UInt64 = 0
    private var configuring = false

    // Accessed exclusively on queue.
    private var needsDeactivation = false

    private func nextTicket(configuring: Bool) -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        generation &+= 1
        self.configuring = configuring
        return generation
    }

    private func isCurrent(_ ticket: UInt64) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return generation == ticket
    }

    private func cancel(_ ticket: UInt64) {
        lock.lock()
        defer { lock.unlock() }
        if generation == ticket {
            generation &+= 1
            configuring = false
        }
    }

    func cancelConfiguration() {
        lock.lock()
        defer { lock.unlock() }
        if configuring {
            generation &+= 1
            configuring = false
        }
    }

    func configure(
        _ operation: @escaping @Sendable () throws -> Void
    ) async throws {
        try Task.checkCancellation()
        let ticket = nextTicket(configuring: true)

        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Void, Error>) in

                queue.async { [self] in
                    guard isCurrent(ticket) else {
                        continuation.resume(throwing: CancellationError())
                        return
                    }

                    do {
                        needsDeactivation = true
                        try operation()

                        guard isCurrent(ticket) else {
                            throw CancellationError()
                        }

                        continuation.resume(returning: ())
                    } catch {
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: {
            self.cancel(ticket)
        }
    }

    func stop(
        deactivate: Bool,
        operation: @escaping @Sendable () throws -> Void
    ) {
        let ticket = nextTicket(configuring: false)
        guard deactivate else { return }

        queue.async { [self] in
            guard isCurrent(ticket), needsDeactivation else {
                return
            }

            do {
                try operation()
                needsDeactivation = false
            } catch {
                // Retain cleanup responsibility for a later explicit stop.
            }
        }
    }
}

/// Receive-only lifetime fence for GeminiLiveTranslateEngine.
private final class R42TranslateReceiveFence: @unchecked Sendable {
    private let lock = NSLock()
    private var active = true

    func withActive<T>(_ body: () -> T) -> T? {
        lock.lock()
        defer { lock.unlock() }
        guard active else { return nil }
        return body()
    }

    func invalidate() {
        lock.lock()
        active = false
        lock.unlock()
    }
}
