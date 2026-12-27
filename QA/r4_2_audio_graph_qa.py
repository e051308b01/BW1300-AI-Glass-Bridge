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

graph = section(
    engine,
    "    private func startAudioEngineGraph()",
    "    private func resetAudioGraph()"
)

reset_code = section(
    engine,
    "    private func resetAudioGraph()",
    "    private func teardownAudioEngine("
)

allocation = section(
    graph,
    "        let graphFence = R42TranslateReceiveFence()",
    "        lastLevelUpdateAt = 0"
)

audio_block = """                localWSQueue.async {
                    let _: Void? = graphFence.withActive {
                        let _: Void? = fence.withActive {
                            localTransport.sendAudioPCM16k(chunk)
                        }
                    }
                }"""

assert audio_block in graph
assert "format: nil" in graph
assert "inputTapInstalled = true" in graph
assert "self.audioGraphFence === graphFence" in graph
assert "if !graphStarted {" in graph
assert graph.index("inputTapInstalled = true") < graph.index(
    "try audioEngine.start()"
)
assert "if inputTapInstalled {" in reset_code
assert reset_code.index(
    "audioGraphFence?.invalidate()"
) < reset_code.index("audioEngine.stop()")

fence_code = source[
    source.index("private final class R42TranslateReceiveFence:")
:]

print("PRODUCTION_GRAPH_LIFETIME_WIRING=PASS", flush=True)

swift = (
    "import Foundation\nimport Dispatch\n"
    + fence_code
    + """
final class LiveAudioResampler {
    var enabled = true
    var samples = 0

    func setSendingEnabled(_ value: Bool) {
        enabled = value
    }
}

final class MockSource {}

final class MockInputNode {
    var removeCount = 0

    func removeTap(onBus: Int) {
        removeCount += 1
    }
}

final class MockEngine {
    let inputNode = MockInputNode()
    var isRunning = false
    var stopCount = 0
    var detachCount = 0
    var resetCount = 0

    func stop() {
        stopCount += 1
        isRunning = false
    }

    func detach(_ source: MockSource) {
        detachCount += 1
    }

    func reset() {
        resetCount += 1
    }
}

final class MockTransport: @unchecked Sendable {
    var count = 0

    func sendAudioPCM16k(_ chunk: Data) {
        count += 1
    }
}

final class Harness {
    private var audioGraphFence: R42TranslateReceiveFence?
    private var resampler = LiveAudioResampler()
    private var inputTapInstalled = false
    private var sourceNode: MockSource?

    let audioEngine = MockEngine()
    let transport = MockTransport()
    let queue = DispatchQueue(label: "r42.graph.qa")

"""
    + reset_code
    + """
    private func beginGraph() -> (
        R42TranslateReceiveFence, LiveAudioResampler
    ) {
"""
    + allocation
    + """
        return (graphFence, localResampler)
    }

    private func send(
        _ chunk: Data,
        graphFence: R42TranslateReceiveFence,
        fence: R42TranslateReceiveFence
    ) {
        let localWSQueue = queue
        let localTransport = transport
"""
    + audio_block
    + """
    }

    func check(_ ok: Bool, _ name: String) {
        guard ok else {
            fatalError("FAIL " + name)
        }
        print("PASS " + name)
    }

    func drain() {
        queue.sync {}
    }

    func run() {
        resetAudioGraph()

        check(
            audioEngine.inputNode.removeCount == 0,
            "no_uninstalled_tap_removal"
        )

        let (oldGraph, oldResampler) = beginGraph()
        inputTapInstalled = true
        audioEngine.isRunning = true
        sourceNode = MockSource()

        resetAudioGraph()

        check(
            oldGraph.withActive { true } == nil &&
            !oldResampler.enabled,
            "retired_graph_and_resampler_disabled"
        )

        check(
            audioEngine.inputNode.removeCount == 1 &&
            !inputTapInstalled,
            "installed_tap_removed_once"
        )

        check(
            audioEngine.stopCount == 1 &&
            audioEngine.detachCount == 1 &&
            sourceNode == nil,
            "running_graph_stopped_and_detached"
        )

        resetAudioGraph()

        check(
            audioEngine.inputNode.removeCount == 1 &&
            audioEngine.detachCount == 1,
            "repeated_cleanup_is_idempotent"
        )

        let (graphB, resamplerB) = beginGraph()
        oldResampler.samples += 1

        check(
            resamplerB !== oldResampler &&
            resamplerB.samples == 0 &&
            resampler === resamplerB,
            "resampler_instance_isolation"
        )

        let transportFence = R42TranslateReceiveFence()
        let pcm = Data([1, 2, 3, 4])

        send(
            pcm, graphFence: graphB,
            fence: transportFence
        )
        drain()

        check(
            transport.count == 1,
            "active_graph_pcm_sent"
        )

        queue.suspend()

        send(
            pcm, graphFence: graphB,
            fence: transportFence
        )

        resetAudioGraph()

        let (graphC, _) = beginGraph()

        queue.resume()
        drain()

        check(
            transport.count == 1,
            "queued_old_graph_pcm_rejected"
        )

        send(
            pcm, graphFence: graphB,
            fence: transportFence
        )
        drain()

        check(
            transport.count == 1,
            "late_old_graph_pcm_rejected"
        )

        send(
            pcm, graphFence: graphC,
            fence: transportFence
        )
        drain()

        check(
            transport.count == 2,
            "new_graph_same_transport_pcm_sent"
        )

        print("R42_C2_SWIFT_TESTS=10/10 PASS")
    }
}

Harness().run()
"""
)

with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    code = folder / "main.swift"
    binary = folder / "audio-graph-qa"

    code.write_text(swift)

    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5",
         str(code), "-o", str(binary)],
        check=True
    )

    subprocess.run([str(binary)], check=True)
