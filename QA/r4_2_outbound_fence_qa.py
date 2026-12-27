#!/usr/bin/env python3
import pathlib
import tempfile
import subprocess
import re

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

setup = section(
    engine,
    "    private func sendTranslateSetupMessage()",
    "    private static func translationSystemInstruction("
)

graph = section(
    engine,
    "    private func startAudioEngineGraph()",
    "    private func teardownAudioEngine("
)

setup_guard = (
    "guard let fence = receiveFence else { return }"
)

assert setup_guard in setup
assert "guard let fence = receiveFence else {" in graph
assert graph.index("guard let fence") < graph.index(
    "audioEngine.isRunning"
)

setup_block = """        wsQueue.async { [transportBox, fence] in
            let _: Void? = fence.withActive {
                transportBox.sendJSONObject(payload)
            }
        }"""

audio_block = """                localWSQueue.async {
                    let _: Void? = graphFence.withActive {
                        let _: Void? = fence.withActive {
                            localTransport.sendAudioPCM16k(chunk)
                        }
                    }
                }"""

assert setup_block in setup
assert audio_block in graph
assert graph.count(
    "localTransport.sendAudioPCM16k(chunk)"
) == 1

fence = source[
    source.index("private final class R42TranslateReceiveFence:")
:]

print("PRODUCTION_OUTBOUND_FENCE_WIRING=PASS", flush=True)

swift = (
    "import Foundation\nimport Dispatch\n"
    + fence
    + """
final class MockTransport: @unchecked Sendable {
    var destination = "A"
    var events: [String] = []

    func sendJSONObject(_ payload: [String: Any]) {
        events.append(destination + ":setup")
    }

    func sendAudioPCM16k(_ chunk: Data) {
        events.append(destination + ":pcm")
    }
}

final class Harness {
    let wsQueue = DispatchQueue(label: "r42.outbound.qa")
    let transportBox = MockTransport()
    private var receiveFence: R42TranslateReceiveFence?

    func setup() {
        let payload: [String: Any] = ["setup": true]
"""
    + "        " + setup_guard + "\n"
    + setup_block + "\n"
    + """
    }

    private func audio(
        _ chunk: Data,
        fence: R42TranslateReceiveFence,
        graphFence: R42TranslateReceiveFence = R42TranslateReceiveFence()
    ) {
        let localWSQueue = wsQueue
        let localTransport = transportBox
"""
    + audio_block + "\n"
    + """
    }

    func check(_ ok: Bool, _ name: String) {
        guard ok else {
            fatalError("FAIL " + name)
        }
        print("PASS " + name)
    }

    func drain() {
        wsQueue.sync {}
    }

    func run() {
        let pcm = Data([1, 2, 3, 4])
        let a = R42TranslateReceiveFence()
        receiveFence = a

        setup()
        drain()
        check(
            transportBox.events == ["A:setup"],
            "active_setup_sent"
        )

        transportBox.events.removeAll()
        audio(pcm, fence: a)
        drain()
        check(
            transportBox.events == ["A:pcm"],
            "active_pcm_sent"
        )

        transportBox.events.removeAll()
        receiveFence = nil
        setup()
        drain()
        check(
            transportBox.events.isEmpty,
            "setup_without_transport_rejected"
        )

        receiveFence = a
        wsQueue.suspend()
        setup()
        a.invalidate()
        receiveFence = nil
        wsQueue.resume()
        drain()
        check(
            transportBox.events.isEmpty,
            "queued_setup_after_close_rejected"
        )

        let b = R42TranslateReceiveFence()
        receiveFence = b

        wsQueue.suspend()
        audio(pcm, fence: b)
        b.invalidate()
        receiveFence = nil
        wsQueue.resume()
        drain()
        check(
            transportBox.events.isEmpty,
            "queued_pcm_after_close_rejected"
        )

        let c = R42TranslateReceiveFence()
        receiveFence = c

        wsQueue.suspend()
        setup()
        audio(pcm, fence: c)
        c.invalidate()

        let d = R42TranslateReceiveFence()
        receiveFence = d
        transportBox.destination = "D"

        wsQueue.resume()
        drain()

        check(
            transportBox.events.isEmpty,
            "old_queue_cannot_send_to_replacement"
        )

        audio(pcm, fence: c)
        drain()

        check(
            transportBox.events.isEmpty,
            "late_old_audio_graph_rejected"
        )

        setup()
        audio(pcm, fence: d)
        drain()

        check(
            transportBox.events == ["D:setup", "D:pcm"],
            "replacement_setup_and_pcm_order"
        )

        print("R42_C1_SWIFT_TESTS=8/8 PASS")
    }
}

Harness().run()
"""
)

with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    code = folder / "main.swift"
    binary = folder / "outbound-qa"
    code.write_text(swift)

    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5",
         str(code), "-o", str(binary)],
        check=True
    )

    subprocess.run([str(binary)], check=True)
