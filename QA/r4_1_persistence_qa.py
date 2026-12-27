#!/usr/bin/env python3
"""R4.1 static release gate and opt-in macOS Swift storage tests.
All runtime fixtures and Swift build products live in a temporary directory.
Never edits the original app target, manifest, or SharedCore files.
"""
import argparse
import hashlib
import json
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile

ROOT = pathlib.Path(__file__).resolve().parents[1]
APP = ROOT / "iOS/BW1300GeminiApp"
STORE = APP / "Services/LocalMediaStore.swift"
BASE = "561352a279ed8c58cae57add4606c6e435226eba"
ALLOWED = {
    "iOS/BW1300GeminiApp/BW1300GeminiApp.swift",
    "iOS/BW1300GeminiApp/Services/LocalMediaStore.swift",
    "iOS/BW1300GeminiApp/ViewModels/BridgeViewModel.swift",
    "iOS/BW1300GeminiApp/Views/GeminiGalleryView.swift",
    "iOS/BW1300GeminiApp/Views/GlassesSyncView.swift",
    "iOS/BW1300GeminiApp/Views/PhotoGeminiChatView.swift",
    "QA/R4_1_PersistenceHarness.swift",
    "QA/r4_1_persistence_qa.py",
    "R4_1_DEVELOPMENT_LOG.md",
}
EXPECTED_SWIFT = {
    "BW1300GeminiApp.swift",
    "Services/GlassesBLEManager.swift", "Services/GlassesWiFiManager.swift",
    "Services/KeychainStore.swift", "Services/LocalMediaStore.swift",
    "Services/VisionOCRService.swift", "Services/VoiceAssistantService.swift",
    "ViewModels/BridgeViewModel.swift",
    "Views/ContentView.swift", "Views/GeminiGalleryView.swift",
    "Views/GlassesSyncView.swift", "Views/PhotoGeminiChatView.swift",
    "Views/SettingsView.swift",
}

def check(condition, label):
    if not condition:
        raise SystemExit(f"FAIL {label}")
    print(f"PASS {label}")

def git(*args):
    return subprocess.check_output(["git", "-C", str(ROOT), *args], text=True).strip()

def static(base):
    manifest = json.loads((ROOT / "release_manifest.json").read_text())
    protected = manifest["source_files"]
    check(len(protected) == 18, "frozen_count=18")
    for f in protected:
        check(hashlib.sha256((ROOT / f["path"]).read_bytes()).hexdigest() == f["sha256"],
              "SHA256 " + f["path"])
    check({str(p.relative_to(APP)) for p in APP.rglob("*.swift")} == EXPECTED_SWIFT, "13_existing_iOS_swift_files")
    changed = set(git("diff", "--name-only", base, "--").splitlines())
    changed |= set(git("ls-files", "--others", "--exclude-standard").splitlines())
    check(changed <= ALLOWED, "allowed_changes_only: " + ", ".join(sorted(changed)))
    check(not git("diff", "--check", base, "--"), "diff_whitespace")
    source = STORE.read_text()
    section = source.split("/// A durable write/read failure", 1)[1].split("// MARK: - R9 MapKit Explorer", 1)[0]
    check("LOCK_EX | LOCK_NB" in section and "flock(fd, LOCK_UN)" in section, "advisory_lock_nonblocking")
    check("allowMissing && isMissing(error)" in section and "格式無法讀取" in section, "fail_closed_read")
    check("try? encoded.write" not in section and "try? data.write" not in section, "no_silent_durable_write")
    check("writer: writeJSON" in section and "records = committed" in section and "voiceSessions = committed" in section, "transaction_and_fault_seam")
    old_store = git("show", f"{base}:iOS/BW1300GeminiApp/Services/LocalMediaStore.swift")
    check(source.split("// MARK: - R9 MapKit Explorer", 1)[1].rstrip() ==
          old_store.split("// MARK: - R9 MapKit Explorer", 1)[1].rstrip(), "Explorer_engine_unchanged")
    # Strict static check that all mutating call sites acknowledge thrown errors.
    pattern = re.compile(r"\b(?:mediaStore|LocalMediaStore)\.(?:appendVoiceTurns(?:ToDisk)?|appendChatTurns|updateOCR|updateAnalysis|markSavedToPhotos|clearChat|delete(?:VoiceSession)?|reloadVoiceSessions|saveImportedPhoto|saveDownloadedPhoto)\(")
    calls = 0
    for path in APP.rglob("*.swift"):
        for i, line in enumerate(path.read_text().splitlines(), 1):
            if pattern.search(line):
                calls += 1
                check(re.search(r"\btry\s+(?:self\.)?(?:mediaStore|LocalMediaStore)\.", line) is not None,
                      f"throwing_call_handled {path.relative_to(APP)}:{i}")
    check(calls >= 25, "all_persistence_call_sites_scanned")
    voice = (APP / "Services/VoiceAssistantService.swift").read_text()
    taps = [line for line in voice.splitlines() if re.search(r"\.installTap\(", line)]
    check(len(taps) == 4 and all("format: nil" in line for line in taps), "4_audio_taps_nil")
    check("0x44" not in (APP / "Services/GlassesBLEManager.swift").read_text(), "BLE_no_0x44")
    check("stopLiveWiFiCommand()" in (APP / "Services/GlassesBLEManager.swift").read_text() and
          "stopWiFiAPCommand()" in (APP / "Services/GlassesBLEManager.swift").read_text(), "BLE_safe_shutdown")
    print("R41_STATIC_GATE=PASS SHA256_MISMATCHES=0")

def run_swift():
    if sys.platform != "darwin" or not shutil.which("swift"):
        raise SystemExit("R41_SWIFT_RUNTIME=NOT_RUN macOS Swift toolchain required")
    # Build the production storage/model sections in a standalone package using
    # the exact existing SharedCore dependency. No iOS project regeneration.
    source = STORE.read_text()
    models = source[source.index("enum MediaSourceBadge:"):source.index("// MARK: - VIVEE Pocket AI Companion Models")]
    implementation = source[source.index("/// A durable write/read failure"):source.index("// MARK: - R9 MapKit Explorer")]
    with tempfile.TemporaryDirectory(prefix="bw1300-r41-qa-") as tmp:
        pkg = pathlib.Path(tmp)
        target = pkg / "Sources/R41PersistenceQA"
        target.mkdir(parents=True)
        (target / "StorageUnderTest.swift").write_text(
            "import Foundation\nimport Darwin\nimport Combine\nimport BW1300SharedCore\n\n" + models + implementation
        )
        shutil.copyfile(ROOT / "QA/R4_1_PersistenceHarness.swift", target / "Harness.swift")
        # SwiftPM path to unchanged SharedCore source. JSON escapes Swift string.
        dependency = json.dumps(str(ROOT / "SharedCore"), ensure_ascii=False)
        (pkg / "Package.swift").write_text(
            "// swift-tools-version: 5.9\nimport PackageDescription\n"
            'let package = Package(name: "R41PersistenceQA", platforms: [.macOS(.v13)], '
            f'dependencies: [.package(name: "BW1300SharedCore", path: {dependency})], '
            'targets: [.executableTarget(name: "R41PersistenceQA", dependencies: '
            '[.product(name: "BW1300SharedCore", package: "BW1300SharedCore")])])\n'
        )
        subprocess.run(["swift", "run", "--package-path", str(pkg), "--scratch-path", str(pkg / "build"),
                        "R41PersistenceQA"], check=True)
        # Baseline shared-core tests executed separately without repo build products.
        subprocess.run(["swift", "test", "--package-path", str(ROOT / "SharedCore"),
                        "--scratch-path", str(pkg / "shared-build")], check=True)

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--base", default=BASE, help="git original baseline (default real 561352a; local snapshot QA may pass main)")
    parser.add_argument("--swift", action="store_true", help="run 15 runtime fixtures and SharedCore tests on macOS")
    args = parser.parse_args()
    static(args.base)
    if args.swift:
        run_swift()
    else:
        print("R41_SWIFT_RUNTIME=NOT_RUN (use --swift on macOS)")
    print("R1_R3_FULL_REGRESSION=NOT_RUN_BY_THIS_SCRIPT")
    print("IPHONE_BW1300_PHYSICAL=NOT_VERIFIED")

if __name__ == "__main__":
    main()
