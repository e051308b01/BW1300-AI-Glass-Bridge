# BW1300 AI Glass Bridge — macOS Source Snapshot

Private source snapshot of verified macOS development milestone **R6-E17F5G**.

- Source version target: **v0.1.0 / Build 1**.
- `macOS/main.swift` is an isolated COPY of the passing source, with a new
  runtime version label driven by `CFBundleShortVersionString` and `CFBundleVersion`.
- `Packaging/Info.plist.version-template` sets those two keys for the **next build**.
- The pre-existing signed E17F5G app is intentionally **not modified**.
- The builder must be updated to consume this source and stamp version fields
  **before codesigning**; a new macOS rebuild is **not yet verified**.
- `Helpers/` contains the Python sources bundled with the passing App.
- `SharedCore/` contains Swift package source and tests.
- `Labs/` contains available AI/OCR source probes, not model binaries.
- No photographs, cache, private network credentials or binary app are committed.

## Release safety

Do not confuse passing runtime tests from E17F5G with verification of the
new version-label source. Perform a guarded build, codesign verification, and
UI smoke test before marking v0.1.0 as a compiled App release.

Do not modify or push the separate original `AI-Glass-Bridge-R6` directory.

## Keychain credential requirement

The two glasses Wi-Fi association calls read a user-provisioned macOS Keychain
generic password: service `local.bw1300.glasses.wifi`, account `BW1300`.
The device password must never be committed, logged, or hard-coded in a builder.
A missing Keychain item causes Wi-Fi association to fail closed; the currently
passing, previously built E17F5G app is not changed by this source snapshot.
The version-label / Keychain source needs an isolated signed rebuild and QA
before being designated as a deployable app.
