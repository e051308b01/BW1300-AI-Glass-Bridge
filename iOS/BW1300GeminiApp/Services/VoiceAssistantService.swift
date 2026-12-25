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
/// Routes audio through standard iOS HFP/A2DP so BW1300 glasses mic & speakers work automatically.
@MainActor
final class VoiceAssistantService: NSObject, ObservableObject {
    @Published var isListening = false
    @Published var isSpeaking = false
    @Published var liveTranscript = ""
    @Published var statusText = ""

    private let recognizer = SFSpeechRecognizer(locale: Locale(identifier: "zh-TW"))
    private let synthesizer = AVSpeechSynthesizer()
    private let audioEngine = AVAudioEngine()
    private var recognitionRequest: SFSpeechAudioBufferRecognitionRequest?
    private var recognitionTask: SFSpeechRecognitionTask?

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    func startListening() async throws {
        stopSpeaking()
        stopListening()

        let speechAllowed = await requestSpeechAuth()
        guard speechAllowed else { throw VoiceAssistantError.speechPermissionDenied }

        let micAllowed = await AVAudioApplication.requestRecordPermission()
        guard micAllowed else { throw VoiceAssistantError.micPermissionDenied }

        guard let recognizer = recognizer, recognizer.isAvailable else {
            throw VoiceAssistantError.recognizerUnavailable
        }

        let session = AVAudioSession.sharedInstance()
        try session.setCategory(
            .playAndRecord,
            mode: .default,
            options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
        )
        try session.setActive(true, options: .notifyOthersOnDeactivation)

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        recognitionRequest = request
        liveTranscript = ""
        isListening = true
        statusText = "正在聆聽（支援眼鏡藍牙麥克風）..."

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
                    self.liveTranscript = result.bestTranscription.formattedString
                    if result.isFinal {
                        self.stopListening()
                    }
                }
                if error != nil {
                    self.stopListening()
                }
            }
        }
    }

    @discardableResult
    func stopListening() -> String {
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

        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(
            .playAndRecord,
            mode: .spokenAudio,
            options: [.allowBluetooth, .allowBluetoothA2DP, .defaultToSpeaker]
        )
        try? session.setActive(true, options: .notifyOthersOnDeactivation)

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
        }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in
            self.isSpeaking = false
        }
    }
}
