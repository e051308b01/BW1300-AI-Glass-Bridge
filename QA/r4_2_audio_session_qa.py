#!/usr/bin/env python3
import pathlib
import tempfile
import subprocess

source = pathlib.Path(
    "iOS/BW1300GeminiApp/Services/VoiceAssistantService.swift"
).read_text()

engine = source.split(
    "final class GeminiLiveTranslateEngine: ObservableObject",
    1
)[1]

def section(s, start, end):
    a = s.index(start)
    return s[a:s.index(end, a + len(start))]

worker = section(
    source,
    "private final class R42AudioSessionWork:",
    "/// Receive-only lifetime fence"
)

config = section(
    engine,
    "    private func configureInterpreterAudioSessionAsync(",
    "    private func startAudioEngineGraph("
)

teardown = section(
    engine,
    "    private func teardownAudioEngine(",
    "    private func handleAudioRouteChange("
)

assert "audioSessionWork.configure {" in config
assert "Task.detached" not in config
assert "audioSessionWork.stop(" in teardown
assert "Task.detached" not in teardown
assert "audioSessionWork.cancelConfiguration()" in engine
assert engine.count(
    "self.receiveFence === fallbackFence"
) == 3

print("PRODUCTION_AUDIO_SESSION_WIRING=PASS", flush=True)

swift = (
    "import Foundation\nimport Dispatch\n"
    + worker
    + """
extension R42AudioSessionWork {
    func qaSuspend() {
        queue.suspend()
    }

    func qaResume() {
        queue.resume()
    }

    func qaTicket() -> UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    func qaDrain() async {
        await withCheckedContinuation {
            (c: CheckedContinuation<Void, Never>) in
            queue.async { c.resume() }
        }
    }
}

final class Recorder: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [String] = []

    func add(_ event: String) {
        lock.lock()
        events.append(event)
        lock.unlock()
    }

    func read() -> [String] {
        lock.lock()
        defer { lock.unlock() }
        return events
    }
}

enum MockError: Error {
    case failed
}

@main struct Harness {
    static func check(_ ok: Bool, _ name: String) {
        guard ok else {
            fatalError("FAIL " + name)
        }
        print("PASS " + name)
    }

    private static func waitTicket(
        _ work: R42AudioSessionWork,
        after old: UInt64
    ) async {
        for _ in 0..<5000 {
            if work.qaTicket() != old { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        fatalError("FAIL ticket wait timeout")
    }

    static func cancelled(
        _ task: Task<Void, Error>
    ) async -> Bool {
        switch await task.result {
        case .success: return false
        case .failure(let error):
            return error is CancellationError
        }
    }

    static func main() async throws {
        let w = R42AudioSessionWork()
        let r = Recorder()

        try await w.configure { r.add("on") }
        w.stop(deactivate: true) { r.add("off") }
        await w.qaDrain()

        check(
            r.read() == ["on", "off"],
            "normal_activation_deactivation"
        )

        w.stop(deactivate: true) { r.add("extra-off") }
        await w.qaDrain()

        check(
            r.read() == ["on", "off"],
            "duplicate_deactivation_is_idempotent"
        )

        let w2 = R42AudioSessionWork()
        let r2 = Recorder()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)

        let old = Task.detached {
            try await w2.configure {
                entered.signal()
                precondition(
                    release.wait(timeout: .now() + 5) == .success
                )
                r2.add("on")
            }
        }

        precondition(
            entered.wait(timeout: .now() + 5) == .success
        )

        w2.stop(deactivate: true) { r2.add("off") }
        release.signal()

        let oldCancelled = await cancelled(old)
        await w2.qaDrain()

        check(
            oldCancelled &&
            r2.read() == ["on", "off"],
            "stop_during_inflight_activation"
        )

        let w3 = R42AudioSessionWork()
        let r3 = Recorder()

        try await w3.configure { r3.add("on") }
        w3.stop(deactivate: false) { r3.add("off") }
        await w3.qaDrain()

        check(
            r3.read() == ["on"],
            "stop_false_preserves_audio_session"
        )

        let w4 = R42AudioSessionWork()
        let r4 = Recorder()

        w4.qaSuspend()
        let ticket4 = w4.qaTicket()

        let pending = Task.detached {
            try await w4.configure { r4.add("stale-on") }
        }

        await waitTicket(w4, after: ticket4)
        pending.cancel()
        w4.qaResume()

        let pendingCancelled = await cancelled(pending)

        check(
            pendingCancelled && r4.read().isEmpty,
            "cancelled_queued_configuration_rejected"
        )

        let w5 = R42AudioSessionWork()
        let r5 = Recorder()

        try await w5.configure { r5.add("on-A") }
        w5.qaSuspend()
        w5.stop(deactivate: true) { r5.add("old-off") }
        let ticket5 = w5.qaTicket()

        let replacement = Task.detached {
            try await w5.configure { r5.add("on-B") }
        }

        await waitTicket(w5, after: ticket5)
        w5.qaResume()
        try await replacement.value
        await w5.qaDrain()

        check(
            r5.read() == ["on-A", "on-B"],
            "queued_deactivation_superseded_by_new_start"
        )

        let w6 = R42AudioSessionWork()
        let r6 = Recorder()

        try await w6.configure { r6.add("on") }
        w6.qaSuspend()
        w6.stop(deactivate: true) { r6.add("off") }
        w6.cancelConfiguration()
        w6.qaResume()
        await w6.qaDrain()

        check(
            r6.read() == ["on", "off"],
            "transport_close_preserves_requested_deactivation"
        )

        let w7 = R42AudioSessionWork()
        let r7 = Recorder()
        var failed = false

        do {
            try await w7.configure {
                throw MockError.failed
            }
        } catch {
            failed = error is MockError
        }

        try await w7.configure { r7.add("retry-on") }

        check(
            failed && r7.read() == ["retry-on"],
            "configuration_error_and_recovery"
        )

        print("R42_C3_SWIFT_TESTS=8/8 PASS")
    }
}
"""
)

with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    code = folder / "main.swift"
    binary = folder / "audio-session-qa"
    code.write_text(swift)

    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5",
         "-parse-as-library", str(code), "-o", str(binary)],
        check=True
    )

    subprocess.run([str(binary)], check=True)
