from pathlib import Path
import subprocess
import tempfile

root = Path(__file__).resolve().parents[1]
source = root / "iOS/BW1300GeminiApp/Services/VoiceAssistantService.swift"

engine = source.read_text().split(
    "final class GeminiLiveTranslateEngine: ObservableObject {", 1
)[1]

start = engine.index("    func stop(")
end = engine.index("    func setOutputMuted(", start)

stop_method = engine[start:end]

start = engine.index("    private func attemptAutoReconnect(")
end = engine.index("    private func closeActiveTransport()", start)

reconnect_method = engine[start:end].replace(
    "private func attemptAutoReconnect",
    "func attemptAutoReconnect",
    1
)

harness = r'''
import Foundation
import Darwin

final class Resampler {
    func reset() {}
    func setSendingEnabled(_ enabled: Bool) {}
}

final class PlaybackBuffer {
    func clear() {}
}

@MainActor
final class Engine {
    var sessionID = 10
    var reconnectAttempts = 0
    var setupCompleted = true
    var isRunning = true
    var isConnecting = false
    var isModelSpeaking = false
    var micLevel: Float = 0
    var statusText = ""

    var reconnectTask: Task<Void, Never>?
    var setupTimeoutTask: Task<Void, Never>?
    var routeRebuildTask: Task<Void, Never>?
    var speakingMonitorTask: Task<Void, Never>?
    var segmentFlushTask: Task<Void, Never>?

    let resampler = Resampler()
    let playbackBuffer = PlaybackBuffer()

    var opened = 0
    var closed = 0

    func commitPendingTranscripts() {}
    func teardownAudioEngine(deactivateSession: Bool) {}

    func closeActiveTransport() {
        closed += 1
    }

    func openConnection(forceStandardSession: Bool) async {
        sessionID += 1
        opened += 1
    }

    // PRODUCTION_STOP_METHOD

    // PRODUCTION_RECONNECT_METHOD
}

@main
@MainActor
struct Runner {
    static func check(_ ok: Bool, _ label: String) {
        guard ok else {
            print("FAIL \(label)")
            exit(1)
        }

        print("PASS \(label)")
    }

    static func main() async {

        // 1: Normal reconnect
        do {
            let e = Engine()
            e.attemptAutoReconnect(sid: e.sessionID)

            guard let task = e.reconnectTask else {
                fatalError("Missing reconnect task")
            }

            await task.value

            check(
                e.opened == 1 &&
                e.reconnectAttempts == 1 &&
                e.reconnectTask == nil,
                "normal_reconnect"
            )
        }

        // 2: Duplicate callbacks from the same old connection
        do {
            let e = Engine()
            let old = e.sessionID

            e.attemptAutoReconnect(sid: old)
            e.attemptAutoReconnect(sid: old)

            guard let task = e.reconnectTask else {
                fatalError("Missing reconnect task")
            }

            await task.value

            check(
                e.opened == 1 &&
                e.reconnectAttempts == 1 &&
                e.closed == 1,
                "duplicate_failure_callback"
            )
        }

        // 3: Stop during reconnect delay
        do {
            let e = Engine()
            e.attemptAutoReconnect(sid: e.sessionID)

            guard let task = e.reconnectTask else {
                fatalError("Missing reconnect task")
            }

            e.stop(
                deactivateAudioSession: true,
                userInitiated: true
            )

            await task.value

            check(
                e.opened == 0 &&
                task.isCancelled &&
                e.reconnectTask == nil &&
                !e.isConnecting,
                "stop_during_reconnect_delay"
            )
        }

        // 4: A new connecting state must not revive the old retry
        do {
            let e = Engine()
            e.attemptAutoReconnect(sid: e.sessionID)

            guard let task = e.reconnectTask else {
                fatalError("Missing reconnect task")
            }

            e.stop(
                deactivateAudioSession: false,
                userInitiated: true
            )

            e.isConnecting = true
            let newSID = e.sessionID

            await task.value

            check(
                e.opened == 0 &&
                e.sessionID == newSID &&
                e.isConnecting,
                "old_retry_cannot_revive_new_session"
            )
        }

        // 5: Late failure callback after stopping
        do {
            let e = Engine()
            let old = e.sessionID

            e.stop(
                deactivateAudioSession: true,
                userInitiated: true
            )

            e.attemptAutoReconnect(sid: old)

            check(
                e.opened == 0 &&
                e.reconnectTask == nil &&
                !e.isConnecting,
                "late_failure_after_stop"
            )
        }

        // 6: Existing retry budget remains enforced
        do {
            let e = Engine()
            e.reconnectAttempts = 2

            e.attemptAutoReconnect(sid: e.sessionID)

            check(
                e.reconnectTask == nil &&
                e.opened == 0 &&
                e.reconnectAttempts == 2,
                "reconnect_budget_limit"
            )
        }

        print("R42_B1_SWIFT_TESTS=6/6 PASS")
    }
}
'''

harness = harness.replace(
    "    // PRODUCTION_STOP_METHOD",
    stop_method
).replace(
    "    // PRODUCTION_RECONNECT_METHOD",
    reconnect_method
)

with tempfile.TemporaryDirectory(prefix="bw1300-r42b1-") as tmp:
    directory = Path(tmp)
    swift = directory / "Harness.swift"
    binary = directory / "Harness"

    swift.write_text(harness)

    subprocess.run([
        "swiftc", "-parse-as-library",
        str(swift), "-o", str(binary)
    ], check=True)

    subprocess.run([str(binary)], check=True)
