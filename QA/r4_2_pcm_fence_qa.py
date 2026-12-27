#!/usr/bin/env python3
import pathlib
import tempfile
import subprocess

source = pathlib.Path(
    "iOS/BW1300GeminiApp/Services/VoiceAssistantService.swift"
).read_text()

def section(s, start, end):
    a = s.index(start)
    return s[a:s.index(end, a + len(start))]

engine = source.split(
    "final class GeminiLiveTranslateEngine: ObservableObject",
    1
)[1]

assert engine.count(
    "receiveFence = R42TranslateReceiveFence()"
) == 2

# Validate receive guards within their own functions.
# C1 also uses a fence for outbound setup messages.

url_receive = section(
    engine,
    "    private func receiveNextURLSessionMessage(",
    "    private func openCellularNWWebSocket("
)

nw_receive = section(
    engine,
    "    private func receiveNextNWMessage(",
    "    private func sendTranslateSetupMessage("
)

receive_guard = "guard let fence = receiveFence else { return }"

for receive_body in (url_receive, nw_receive):
    assert receive_body.count(receive_guard) == 1
    assert receive_body.count(
        "muteBox: localMute, fence: fence"
    ) == 1
    assert receive_body.index(
        receive_guard
    ) < receive_body.index(
        "let localPlayback = playbackBuffer"
    )

print("URLSESSION_RECEIVE_GUARD_SCOPE=PASS")
print("NWCONNECTION_RECEIVE_GUARD_SCOPE=PASS")

assert engine.count(
    "muteBox: localMute, fence: fence"
) == 2

assert (
    "receiveFence?.invalidate()\n"
    "        receiveFence = nil\n"
    "        playbackBuffer.clear()"
) in engine

buffer_code = section(
    source,
    "private final class LivePCMPlaybackBuffer {",
    "/// Thread-safe handle for sending WebSocket"
)

mute_code = section(
    source,
    "private final class LiveMuteBox:",
    "/// Real-time end-to-end speech-to-speech"
)

event_code = section(
    source,
    "private struct LiveServerParsedEvent {",
    "/// Real-time full-duplex audio conversation"
)

fence_code = source[
    source.index("private final class R42TranslateReceiveFence:"):
]

parser_code = section(
    engine,
    "    private nonisolated static func parseAndEnqueueOffMain(",
    "    private func applyServerEvent("
)

assert parser_code.count("playbackBuffer.clear()") == 1
assert parser_code.count("playbackBuffer.enqueue(") == 1
assert parser_code.count("playbackBuffer.markTurnEnded()") == 1

locked = parser_code.split(
    "return fence.withActive {"
)[-1]

assert "playbackBuffer.clear()" in locked
assert "playbackBuffer.enqueue(" in locked
assert "playbackBuffer.markTurnEnded()" in locked

print("PRODUCTION_PCM_FENCE_WIRING=PASS", flush=True)

swift = (
    "import Foundation\nimport Dispatch\n"
    + buffer_code + "\n"
    + mute_code + "\n"
    + event_code + "\n"
    + fence_code + "\n"
    + "@MainActor final class Harness {\n"
    + parser_code + "\n"
    + """
    nonisolated static func run() {
        func check(_ ok: Bool, _ name: String) {
            guard ok else {
                fatalError("FAIL " + name)
            }
            print("PASS " + name)
        }

        let buffer = LivePCMPlaybackBuffer()
        let mute = LiveMuteBox()
        let current = R42TranslateReceiveFence()
        let stale = R42TranslateReceiveFence()
        stale.invalidate()

        let pcm = Data([0, 64, 0, 64])

        let audio: [String: Any] = [
            "modelTurn": [
                "parts": [
                    ["inlineData": [
                        "mimeType": "audio/pcm",
                        "data": pcm.base64EncodedString()
                    ]]
                ]
            ]
        ]

        var audioEnd = audio
        audioEnd["turnComplete"] = true

        func feed(
            _ content: [String: Any],
            _ fence: R42TranslateReceiveFence
        ) -> LiveServerParsedEvent? {
            let data = try! JSONSerialization.data(
                withJSONObject: ["serverContent": content]
            )
            return parseAndEnqueueOffMain(
                data,
                playbackBuffer: buffer,
                muteBox: mute,
                fence: fence
            )
        }

        let accepted = feed(audioEnd, current)
        check(
            accepted?.receivedAudio == true &&
            buffer.isAudiblyPlaying,
            "active_pcm_and_turn_complete"
        )

        let interrupted = feed(
            ["interrupted": true], current
        )
        check(
            interrupted?.isInterrupted == true &&
            !buffer.isAudiblyPlaying,
            "active_interruption_clears_buffer"
        )

        buffer.clear()
        let oldAudio = feed(audioEnd, stale)
        check(
            oldAudio == nil && !buffer.isAudiblyPlaying,
            "stale_pcm_rejected"
        )

        _ = feed(audioEnd, current)
        let oldInterrupt = feed(
            ["interrupted": true], stale
        )
        check(
            oldInterrupt == nil && buffer.isAudiblyPlaying,
            "stale_interrupt_preserves_new_pcm"
        )

        buffer.clear()
        _ = feed(audio, current)
        let oldEnd = feed(["turnComplete": true], stale)
        check(
            oldEnd == nil && !buffer.isAudiblyPlaying,
            "stale_turn_complete_rejected"
        )

        let oldGeneration = feed(
            ["generationComplete": true], stale
        )
        check(
            oldGeneration == nil && !buffer.isAudiblyPlaying,
            "stale_generation_complete_rejected"
        )

        let setup = try! JSONSerialization.data(withJSONObject: ["setupComplete": [:] as [String: Any]])
        let oldSetup = parseAndEnqueueOffMain(
            setup, playbackBuffer: buffer,
            muteBox: mute, fence: stale
        )
        check(oldSetup == nil, "stale_setup_rejected")

        let newSetup = parseAndEnqueueOffMain(
            setup, playbackBuffer: buffer,
            muteBox: mute, fence: current
        )
        check(
            newSetup?.isSetupComplete == true,
            "active_setup_accepted"
        )

        buffer.clear()
        mute.setMuted(true)
        let muted = feed(audioEnd, current)
        check(
            muted?.receivedAudio == false &&
            !buffer.isAudiblyPlaying,
            "muted_pcm_not_enqueued"
        )
        mute.setMuted(false)

        let invalid = parseAndEnqueueOffMain(
            Data("invalid-json".utf8),
            playbackBuffer: buffer,
            muteBox: mute, fence: current
        )
        check(invalid == nil, "invalid_json_rejected")

        _ = feed(audioEnd, current)
        current.invalidate()
        buffer.clear()

        let replacement = R42TranslateReceiveFence()
        let newAudio = feed(audioEnd, replacement)
        let displaced = feed(
            ["interrupted": true], current
        )

        check(
            newAudio?.receivedAudio == true &&
            displaced == nil &&
            buffer.isAudiblyPlaying,
            "replacement_transport_isolation"
        )

        let raceFence = R42TranslateReceiveFence()
        let entered = DispatchSemaphore(value: 0)
        let release = DispatchSemaphore(value: 0)
        let closing = DispatchSemaphore(value: 0)
        let group = DispatchGroup()
        buffer.clear()

        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            let _: Void? = raceFence.withActive {
                entered.signal()
                precondition(
                    release.wait(timeout: .now() + 5) == .success
                )
                buffer.enqueue(pcm16LittleEndian: pcm)
                buffer.markTurnEnded()
            }
        }

        precondition(
            entered.wait(timeout: .now() + 5) == .success
        )

        group.enter()
        DispatchQueue.global().async {
            defer { group.leave() }
            closing.signal()
            raceFence.invalidate()
            buffer.clear()
        }

        precondition(
            closing.wait(timeout: .now() + 5) == .success
        )

        release.signal()

        precondition(
            group.wait(timeout: .now() + 5) == .success
        )

        let late = feed(audioEnd, raceFence)

        check(
            late == nil && !buffer.isAudiblyPlaying,
            "concurrent_invalidate_and_clear"
        )

        print("R42_B2B_SWIFT_TESTS=12/12 PASS")
    }
}

Harness.run()
"""
)

with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    code = folder / "main.swift"
    binary = folder / "pcm-fence-qa"
    code.write_text(swift)
    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5",
         str(code), "-o", str(binary)],
        check=True
    )
    subprocess.run([str(binary)], check=True)
