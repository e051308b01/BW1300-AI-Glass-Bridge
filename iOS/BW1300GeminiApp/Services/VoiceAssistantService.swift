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
        case .none:
            break
        }
        routeMode = target
    }

    func startListening(autoSendOnSilence: Bool = false) async throws {
        stopSpeaking()
        stopListening()

        let speechAllowed = await requestSpeechAuth()
        guard speechAllowed else { throw VoiceAssistantError.speechPermissionDenied }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else { throw VoiceAssistantError.micPermissionDenied }

        guard let recognizer = recognizer, recognizer.isAvailable else {
            throw VoiceAssistantError.recognizerUnavailable
        }

        try ensureAudioRoute(.voiceBidirectional)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        recognitionRequest = request
        autoSendEnabled = autoSendOnSilence
        liveTranscript = ""
        isListening = true
        statusText = autoSendOnSilence
            ? "口袋連聊聆聽中（說完停頓 2 秒自動送出）..."
            : "正在聆聽（支援眼鏡藍牙麥克風）..."

        let inputNode = audioEngine.inputNode
        let format = inputNode.outputFormat(forBus: 0)
        inputNode.removeTap(onBus: 0)
        inputNode.installTap(onBus: 0, bufferSize: 1024, format: format) { [weak request] buffer, _ in
            request?.append(buffer)
        }

        audioEngine.prepare()
        try audioEngine.start()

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
        silenceTimerTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 2_200_000_000)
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
        return liveTranscript.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func speak(_ text: String) {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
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
