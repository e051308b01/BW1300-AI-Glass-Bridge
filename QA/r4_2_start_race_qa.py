from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = root / "iOS/BW1300GeminiApp/Services/VoiceAssistantService.swift"

s = source.read_text()
engine = s.split(
    "final class GeminiLiveTranslateEngine: ObservableObject {", 1
)[1]

start = engine.index("    func start(\n")
end = engine.index("    func stop(", start)

production = engine[start:end]

harness = r'''
import Foundation
import Darwin

enum InterpreterLanguage {
    case traditionalChinese, english
}

enum InterpreterHeadsetMode {
    case airPods
}

enum InterpreterVoiceStyle {
    case voiceReplication
}

enum VoiceAssistantError {
    case micPermissionDenied
    var localizedDescription: String { "microphone permission denied" }
}

@MainActor
enum AVAudioApplication {
    static var pending: [CheckedContinuation<Bool, Never>] = []

    static func requestRecordPermission() async -> Bool {
        await withCheckedContinuation { pending.append($0) }
    }

    static func resolve(_ index: Int, _ value: Bool) {
        pending.remove(at: index).resume(returning: value)
    }

    static func waitFor(_ count: Int) async {
        for _ in 0..<5000 {
            if pending.count == count { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("Permission fixture timeout")
    }
}

@MainActor
final class MuteBox {
    func setMuted(_ value: Bool) {}
}

@MainActor
final class Engine {
    var sessionID = 0
    var isConnecting = false
    var isRunning = false
    var statusText = ""
    var lastErrorMessage: String?
    var errors = 0
    var opened: [String] = []

    var activeAPIKey = ""
    var activeRecordSourceLanguage: InterpreterLanguage = .traditionalChinese
    var activeTargetLanguage: InterpreterLanguage = .traditionalChinese
    var activeHeadsetMode: InterpreterHeadsetMode = .airPods
    var activeVoiceStyle: InterpreterVoiceStyle = .voiceReplication
    var activePreferCellular = false
    var reconnectAttempts = 0
    let outputMuteBox = MuteBox()

    var onEngineError: ((String, Bool) -> Void)?

    init() {
        onEngineError = { [weak self] _, _ in self?.errors += 1 }
    }

    func stop(deactivateAudioSession: Bool, userInitiated: Bool) {
        sessionID += 1
        isConnecting = false
        isRunning = false
        if userInitiated { statusText = "paused" }
    }

    func openConnection(forceStandardSession: Bool) async {
        sessionID += 1
        opened.append(activeAPIKey)
        isConnecting = false
        isRunning = true
    }

    // PRODUCTION_START_METHOD
}

@main
@MainActor
struct Runner {
    static func launch(_ e: Engine, _ key: String) -> Task<Void, Never> {
        Task {
            await e.start(
                apiKey: key,
                targetLanguage: .traditionalChinese,
                headsetMode: .airPods,
                voiceStyle: .voiceReplication,
                preferCellular: false,
                outputMuted: false
            )
        }
    }

    static func check(_ result: Bool, _ label: String) {
        guard result else {
            print("FAIL \(label)")
            exit(1)
        }
        print("PASS \(label)")
    }

    static func main() async {
        // 1: Normal permission grant
        do {
            let e = Engine()
            let a = launch(e, "fixture-a")
            await AVAudioApplication.waitFor(1)
            AVAudioApplication.resolve(0, true)
            await a.value
            check(e.opened == ["fixture-a"] && e.isRunning,
                  "normal_permission_grant")
        }

        // 2: Normal permission denial
        do {
            let e = Engine()
            let a = launch(e, "fixture-a")
            await AVAudioApplication.waitFor(1)
            AVAudioApplication.resolve(0, false)
            await a.value
            check(e.opened.isEmpty && e.errors == 1 && !e.isConnecting,
                  "normal_permission_denial")
        }

        // 3: Stop while waiting; late permission grant
        do {
            let e = Engine()
            let a = launch(e, "fixture-a")
            await AVAudioApplication.waitFor(1)
            e.stop(deactivateAudioSession: true, userInitiated: true)
            AVAudioApplication.resolve(0, true)
            await a.value
            check(e.opened.isEmpty && !e.isRunning && !e.isConnecting,
                  "stop_then_late_grant")
        }

        // 4: Stop while waiting; late permission denial
        do {
            let e = Engine()
            let a = launch(e, "fixture-a")
            await AVAudioApplication.waitFor(1)
            e.stop(deactivateAudioSession: true, userInitiated: true)
            AVAudioApplication.resolve(0, false)
            await a.value
            check(e.errors == 0 && e.statusText == "paused",
                  "stop_then_late_denial")
        }

        // 5: New start supersedes old start
        do {
            let e = Engine()
            let a = launch(e, "fixture-old")
            await AVAudioApplication.waitFor(1)
            let b = launch(e, "fixture-new")
            await AVAudioApplication.waitFor(2)
            AVAudioApplication.resolve(1, true)
            await b.value
            AVAudioApplication.resolve(0, true)
            await a.value
            check(e.opened == ["fixture-new"] && e.isRunning,
                  "superseded_start")
        }

        // 6: Task cancelled while permission is pending
        do {
            let e = Engine()
            let a = launch(e, "fixture-a")
            await AVAudioApplication.waitFor(1)
            a.cancel()
            AVAudioApplication.resolve(0, true)
            await a.value
            check(e.opened.isEmpty && !e.isConnecting && !e.isRunning,
                  "cancelled_start")
        }

        print("R42_A1_SWIFT_TESTS=6/6 PASS")
    }
}
'''

harness = harness.replace(
    "    // PRODUCTION_START_METHOD",
    production
)

with tempfile.TemporaryDirectory(prefix="bw1300-r42a1-") as tmp:
    directory = Path(tmp)
    swift = directory / "Harness.swift"
    binary = directory / "Harness"

    swift.write_text(harness)

    subprocess.run([
        "swiftc", "-parse-as-library",
        str(swift), "-o", str(binary)
    ], check=True)

    subprocess.run([str(binary)], check=True)
