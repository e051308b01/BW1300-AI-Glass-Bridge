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

event_code = section(
    source,
    "private struct LiveServerParsedEvent {",
    "/// Real-time full-duplex audio conversation"
)

fence_code = source[
    source.index("private final class R42TranslateReceiveFence:")
:]

transcript_code = section(
    engine,
    "    private func applyTranscriptEvent(",
    "    private func startSpeakingStateMonitor("
)

close = section(
    engine,
    "    private func closeActiveTransport()",
    "    private nonisolated static func decodeCloseReason("
)

assert close.index("receiveFence = nil") < close.index(
    "commitPendingTranscripts()"
)

assert close.rstrip().endswith(
    "commitPendingTranscripts()\n    }"
)

assert "applyTranscriptEvent(event, sid: sid)" in engine
assert "segmentFlushTicket == ticket" in transcript_code
assert "receiveFence === fence" in transcript_code
assert "guard !Task.isCancelled" in transcript_code

vm = pathlib.Path(
    "iOS/BW1300GeminiApp/ViewModels/BridgeViewModel.swift"
).read_text()

vm_callback = section(
    vm,
    "        liveTranslate.onCommitLivePair =",
    "        liveTranslate.onEngineError ="
)

vm_clear = section(
    vm,
    "    func clearInterpreterSegments()",
    "    func replayInterpreterSegment("
)

assert "sourceLanguage: sourceLanguage" in vm_callback
assert "targetLanguage: targetLanguage" in vm_callback
assert "sourceLanguage: self.interpreterSource" not in vm_callback
assert "targetLanguage: self.interpreterTarget" not in vm_callback
assert "recordSourceLanguage: interpreterSource" in vm
assert vm_clear.index(
    "liveTranslate.discardPendingTranscripts()"
) < vm_clear.index(
    "interpreterSegments.removeAll()"
)

print("PRODUCTION_TRANSCRIPT_WIRING=PASS", flush=True)
print("D2_VIEWMODEL_INTEGRATION=PASS", flush=True)

swift = (
    "import Foundation\n"
    + event_code
    + fence_code
    + """
enum InterpreterLanguage: Equatable {
    case english, korean, japanese, traditionalChinese
}

final class MockMute {
    var isMuted = false
}

@MainActor final class Harness {
    private var sessionID = 1
    private var receiveFence: R42TranslateReceiveFence? =
        R42TranslateReceiveFence()

    private var segmentFlushTask: Task<Void, Never>?
    private var segmentFlushTicket = UUID()

    private var liveInputTranscript = ""
    private var liveOutputTranscript = ""
    private var isRunning = true
    private var isModelSpeaking = false
    private var statusText = ""

    private let outputMuteBox = MockMute()

    private var onCommitLivePair:
        (@MainActor (String, String, InterpreterLanguage, InterpreterLanguage) -> Void)?

    private var commits: [String] = []
    private var committedLabels: [(InterpreterLanguage, InterpreterLanguage)] = []
    private var activeRecordSourceLanguage: InterpreterLanguage = .english
    private var activeTargetLanguage: InterpreterLanguage = .traditionalChinese
"""
    + transcript_code
    + """
    private func closeTransport() {
        receiveFence?.invalidate()
        receiveFence = nil
        commitPendingTranscripts()
    }

    private func attemptAutoReconnect(sid: Int) {
        guard sid == sessionID else { return }
        sessionID += 1
        closeTransport()
    }

    private func reopen() {
        receiveFence = R42TranslateReceiveFence()
        isRunning = true
    }

    private func event(
        _ src: String? = nil,
        _ tgt: String? = nil,
        end: Bool = false,
        interrupted: Bool = false,
        goAway: Bool = false
    ) -> LiveServerParsedEvent {
        var e = LiveServerParsedEvent()
        e.inputTranscriptChunk = src
        e.outputTranscriptChunk = tgt
        e.isTurnComplete = end
        e.isInterrupted = interrupted
        e.isGoAway = goAway
        return e
    }

    private func check(_ ok: Bool, _ name: String) {
        guard ok else {
            fatalError("FAIL " + name)
        }
        print("PASS " + name)
    }

    func run() {
        onCommitLivePair = { [weak self] source, target,
            sourceLanguage, targetLanguage in
            self?.commits.append(source + "|" + target)
            self?.committedLabels.append((sourceLanguage, targetLanguage))
        }

        applyTranscriptEvent(
            event("Hello", "你好", end: true),
            sid: sessionID
        )

        check(
            commits == ["Hello|你好"],
            "normal_bilingual_commit"
        )

        commitPendingTranscripts()

        check(
            commits.count == 1,
            "duplicate_commit_rejected"
        )

        liveInputTranscript = "   "
        liveOutputTranscript = "   "
        commitPendingTranscripts()

        check(
            commits.count == 1 &&
            liveInputTranscript.isEmpty &&
            liveOutputTranscript.isEmpty,
            "whitespace_only_buffer_cleared"
        )

        applyTranscriptEvent(
            event(nil, "譯文", end: true),
            sid: sessionID
        )

        check(
            commits.last == "（語音直譯）|譯文",
            "output_only_commit"
        )

        applyTranscriptEvent(
            event("Untranslated"),
            sid: sessionID
        )

        closeTransport()

        check(
            commits.last == "Untranslated|" &&
            liveInputTranscript.isEmpty,
            "source_only_preserved_on_close"
        )

        reopen()

        applyTranscriptEvent(
            event("A", "甲"),
            sid: sessionID
        )

        flushDebouncedSegment(
            sid: sessionID,
            fence: receiveFence!,
            ticket: segmentFlushTicket
        )

        check(
            commits.last == "A|甲",
            "current_debounce_commits"
        )

        applyTranscriptEvent(
            event("B", "乙"),
            sid: sessionID
        )

        let superseded = segmentFlushTicket

        applyTranscriptEvent(
            event("C", "丙"),
            sid: sessionID
        )

        let before = commits.count

        flushDebouncedSegment(
            sid: sessionID,
            fence: receiveFence!,
            ticket: superseded
        )

        check(
            commits.count == before &&
            liveInputTranscript == "BC",
            "superseded_debounce_rejected"
        )

        closeTransport()
        reopen()

        applyTranscriptEvent(
            event("D", "丁"),
            sid: sessionID
        )

        let oldFence = receiveFence!
        let currentTicket = segmentFlushTicket
        oldFence.invalidate()
        reopen()
        let beforeTransportCheck = commits.count

        flushDebouncedSegment(
            sid: sessionID,
            fence: oldFence,
            ticket: currentTicket
        )

        check(
            commits.count == beforeTransportCheck &&
            liveInputTranscript == "D",
            "same_session_stale_transport_rejected"
        )

        let previousSID = sessionID
        sessionID += 1

        flushDebouncedSegment(
            sid: previousSID,
            fence: receiveFence!,
            ticket: segmentFlushTicket
        )

        check(
            commits.count == beforeTransportCheck,
            "previous_session_timer_rejected"
        )

        commitPendingTranscripts()

        applyTranscriptEvent(
            event("Old", "舊"),
            sid: sessionID
        )

        applyTranscriptEvent(
            event(
                "New", "新",
                end: true,
                interrupted: true
            ),
            sid: sessionID
        )

        check(
            Array(commits.suffix(2)) ==
                ["Old|舊", "New|新"],
            "interrupted_event_commits_separately"
        )

        applyTranscriptEvent(
            event("Last", "最後"),
            sid: sessionID
        )

        applyTranscriptEvent(
            event(" words", "文字", goAway: true),
            sid: sessionID
        )

        check(
            commits.last == "Last words|最後文字" &&
            liveInputTranscript.isEmpty &&
            liveOutputTranscript.isEmpty,
            "goaway_final_transcript_preserved"
        )

        reopen()

        applyTranscriptEvent(
            event("Pending"),
            sid: sessionID
        )

        let beforeSourceOnly = commits.count

        flushDebouncedSegment(
            sid: sessionID,
            fence: receiveFence!,
            ticket: segmentFlushTicket
        )

        check(
            commits.count == beforeSourceOnly &&
            liveInputTranscript == "Pending",
            "source_only_debounce_waits"
        )

        closeTransport()

        print("R42_D1_SWIFT_TESTS=12/12 PASS")

        reopen()

        let clearBefore = commits.count

        applyTranscriptEvent(
            event("Discard me", "清除我"),
            sid: sessionID
        )

        let preclearTicket = segmentFlushTicket
        let preclearTask = segmentFlushTask

        discardPendingTranscripts()

        check(
            liveInputTranscript.isEmpty &&
            liveOutputTranscript.isEmpty &&
            commits.count == clearBefore,
            "clear_discards_pending_transcript"
        )

        check(
            segmentFlushTask == nil &&
            preclearTask?.isCancelled == true &&
            segmentFlushTicket != preclearTicket,
            "clear_cancels_timer_and_ticket"
        )

        applyTranscriptEvent(
            event("Fresh", "新字幕"),
            sid: sessionID
        )

        flushDebouncedSegment(
            sid: sessionID,
            fence: receiveFence!,
            ticket: preclearTicket
        )

        check(
            commits.count == clearBefore &&
            liveInputTranscript == "Fresh",
            "preclear_ticket_rejects_postclear_commit"
        )

        commitPendingTranscripts()
        commitPendingTranscripts()

        check(
            commits.count == clearBefore + 1 &&
            commits.last == "Fresh|新字幕",
            "postclear_commit_once"
        )

        activeRecordSourceLanguage = .english
        activeTargetLanguage = .traditionalChinese

        applyTranscriptEvent(
            event("Old language", "舊語言"),
            sid: sessionID
        )

        // The old turn is committed with its active session labels.
        closeTransport()

        check(
            committedLabels.last?.0 == .english &&
            committedLabels.last?.1 == .traditionalChinese,
            "old_session_language_labels_preserved"
        )

        reopen()
        activeRecordSourceLanguage = .japanese
        activeTargetLanguage = .korean

        applyTranscriptEvent(
            event("New language", "新語言"),
            sid: sessionID
        )
        commitPendingTranscripts()

        check(
            committedLabels.last?.0 == .japanese &&
            committedLabels.last?.1 == .korean,
            "new_session_language_labels_applied"
        )

        closeTransport()
        print("R42_D2_SWIFT_TESTS=6/6 PASS")

    }
}

@main struct Runner {
    @MainActor static func main() {
        let harness = Harness()
        withExtendedLifetime(harness) {
            harness.run()
        }
    }
}
"""
)

with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    code = folder / "main.swift"
    binary = folder / "transcript-qa"
    code.write_text(swift)

    subprocess.run(
        ["xcrun", "swiftc", "-swift-version", "5",
         "-parse-as-library", str(code), "-o", str(binary)],
        check=True
    )

    subprocess.run([str(binary)], check=True)
