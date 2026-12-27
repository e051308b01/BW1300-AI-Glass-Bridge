#!/usr/bin/env python3
import pathlib
import tempfile
import subprocess

p = pathlib.Path(
    "iOS/BW1300GeminiApp/Services/VoiceAssistantService.swift"
)
source = p.read_text().split(
    "final class GeminiLiveTranslateEngine: ObservableObject",
    1
)[1]

def section(start, end):
    a = source.index(start)
    return source[a:source.index(end, a + len(start))]

helpers = section(
    "    private func ownsStandardTransport(",
    "    private func openStandardURLSessionWebSocket("
)

std = section(
    "    private func openStandardURLSessionWebSocket(",
    "    private func receiveNextURLSessionMessage("
)

nw = section(
    "    private func openCellularNWWebSocket(",
    "    private func receiveNextNWMessage("
)

receive = section(
    "    private func receiveNextNWMessage(",
    "    private func sendTranslateSetupMessage("
)

assert std.count("self.ownsStandardTransport(") == 3
assert nw.count("self.ownsCellularTransport(") == 1
assert receive.count("self.ownsCellularTransport(") == 2
assert std.count("[weak self, weak delegate]") == 6
assert nw.count("[weak self, weak conn]") == 2

print("CALLBACK_GUARD_WIRING=PASS", flush=True)

swift = """
import Foundation

final class LiveURLSessionDelegate {}
final class NWConnection {}

final class Harness {
    var sessionID = 10
    var urlSessionDelegate: LiveURLSessionDelegate?
    var nwConnection: NWConnection?
""" + helpers + """
    func check(_ condition: Bool, _ name: String) {
        guard condition else {
            fatalError("FAIL " + name)
        }
        print("PASS " + name)
    }

    func run() {
        let a = LiveURLSessionDelegate()
        let b = LiveURLSessionDelegate()
        let n1 = NWConnection()
        let n2 = NWConnection()

        urlSessionDelegate = a
        check(
            ownsStandardTransport(sid: 10, delegate: a),
            "active_standard_delegate"
        )

        check(
            !ownsStandardTransport(sid: 9, delegate: a),
            "stale_standard_session"
        )

        urlSessionDelegate = b
        check(
            !ownsStandardTransport(sid: 10, delegate: a),
            "replaced_standard_same_session"
        )

        check(
            ownsStandardTransport(sid: 10, delegate: b),
            "replacement_standard_accepted"
        )

        urlSessionDelegate = nil
        check(
            !ownsStandardTransport(sid: 10, delegate: b),
            "closed_standard_rejected"
        )

        nwConnection = n1
        check(
            ownsCellularTransport(sid: 10, connection: n1),
            "active_cellular_connection"
        )

        check(
            !ownsCellularTransport(sid: 9, connection: n1),
            "stale_cellular_session"
        )

        nwConnection = n2
        check(
            !ownsCellularTransport(sid: 10, connection: n1),
            "replaced_cellular_same_session"
        )

        nwConnection = nil
        urlSessionDelegate = b
        check(
            !ownsCellularTransport(sid: 10, connection: n2)
                && ownsStandardTransport(sid: 10, delegate: b),
            "cellular_to_standard_fallback"
        )

        sessionID += 1
        urlSessionDelegate = nil
        check(
            !ownsStandardTransport(sid: 10, delegate: b)
                && !ownsCellularTransport(sid: 10, connection: n2),
            "stop_rejects_old_callbacks"
        )

        print("R42_B2A_SWIFT_TESTS=10/10 PASS")
    }
}

Harness().run()
"""

with tempfile.TemporaryDirectory() as td:
    folder = pathlib.Path(td)
    code = folder / "main.swift"
    binary = folder / "transport-qa"
    code.write_text(swift)
    subprocess.run(
        ["xcrun", "swiftc", str(code), "-o", str(binary)],
        check=True
    )
    subprocess.run([str(binary)], check=True)
