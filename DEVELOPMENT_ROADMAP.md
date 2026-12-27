# 視界 AI（BW1300 AI Glass Bridge）Development Roadmap & Handoff Status

> **Last updated:** 2026-12-27  
> **Current main baseline:** `v1.1.0-ios` (merged from `feat/rtsp-live-preview`, including `fix/r4-stability` `9af0b49` + Live Voice + Dual-Lens Live Preview + Gemini 4 Live Translate + R9 Explorer Map Core + BLE Quiet Standby).  
> **Reference tests:** R1–R3 baseline (`4394550`, 52/52 simulated tests) + R4 regression (`594606d`). Physical hardware soak tests remain explicitly unverified unless executed on iPhone + BW1300.

## Non-Negotiable Project Guardrails (Read Before Any Edit)
1. **Frozen Baseline (`release_manifest.json`)**: NEVER modify any of the 18 SHA-256 protected files (`macOS/main.swift`, `SharedCore/Package.swift`, `BLECodec.swift`, `Media.swift`, `ValidationAndAI.swift`, `SharedCoreTests.swift`, `Helpers/*`, `Labs/*`, `BuildArchive/*`).
2. **Xcode Project Hygiene**: Do NOT add new `.swift` files under `iOS/BW1300GeminiApp/` unless the owner explicitly approves regenerating the Xcode project (`xcodegen` / `.xcodeproj` update). Keep changes inside the existing 12 Swift files so `git pull` + Xcode `▶` works immediately.
3. **BLE Protocol Safety (EyeVue / E09)**:
   - Use non-destructive `0x67 00` + `0x39 00` (`stopLiveWiFiCommand` + `stopWiFiAPCommand`) to shut down glasses Wi-Fi.
   - NEVER send `0x44` (`fileDownloadFinish`) to stop Wi-Fi — E09 firmware deletes media on `0x44`.
   - Keep `BLE AA12` quietly connected in background (do not force-disconnect on background) so BW1300 does not enter its flashing-blue searching/beeping loop.
4. **Audio Engine Safety**: Always pass `format: nil` to `AVAudioEngine.inputNode.installTap(...)` so switching AirPods ⇄ BW1300 ⇄ iPhone speaker never crashes with format mismatch.
5. **Naming & Branding**: App Home title is **視界 AI**; Pocket Companion name is user-editable in Settings (default **口袋夥伴**). Never use third-party brand names (e.g. "VIVEE" in user-facing strings).
6. **Branch Discipline**: Follow the recommended sequence below (**R4 finish → R5 → R6 → R7 → R8 / R9 G–H**) on dedicated feature branches; do not jump ahead or refactor unrelated modules without owner approval.

---

## Current Implemented Baseline on `main` (`v1.1.0-ios`)
- **Home (`視界 AI`)**: Clean Apple-native dashboard (`sunglasses.fill` icon, equal-height `眼鏡` / `手機` / `快拍` Live Preview card, `眼鏡看眼前`, `語音聊`, `同聲傳譯`, `口袋夥伴`, `探索地圖`).
- **Dual-Lens Live Preview (`GlassesRTSPLiveEngine` + `PhoneLiveCameraEngine`)**: Pure-Swift UDP/TCP RTSP + VideoToolbox H.264 decoder for BW1300 (`rtsp://192.168.1.254/xxx.mov`) + iPhone rear/front camera live preview, 5 interactive AI Vision Modes, and cellular `NWConnection` Gemini Q&A while on glasses Wi-Fi.
- **Gemini Live Real-Time Voice (`GeminiLiveVoiceEngine`)**: `gemini-live-1` full-duplex WebSocket with Google Search grounding, live camera frame sharing, and 360ms/100ms ring-buffer `AVAudioSourceNode` playback.
- **Gemini 4 Live Translate (`GeminiLiveTranslateEngine` + `LiveInterpreterEngine` fallback)**: End-to-end `gemini-4-live-translate` speech-to-speech simultaneous interpretation (70+ languages auto-detect → Traditional Chinese `zh-Hant`, `echoTargetLanguage: false`, voice replication or preset voices, standalone without glasses, single live iOS playback output picker with automatic AirPods/glasses A2DP far-field mic vs. speaker hardware AEC).
- **3D Pocket Companion + R9 Explorer Map (`VIVEESceneKit3DView` + `ExplorerMapContent`)**: Seasonal 3D SceneKit EVE with 3D headwear, 360° spin, petting haptics, gyro/AirPods motion, airy single-row composer dock, and transparent floating 3D EVE accompanying you directly on the native MapKit Explorer.
- **BLE Quiet Standby**: Clean `0x67 00` + `0x39 00` Wi-Fi shutoff on background/termination/sync-complete/25s preview idle, passive CoreBluetooth pending reconnect, and anti-chime rapid-disconnect cooldown.

---

## Recommended Milestone Sequence (R4 → R9)

### R4 — Stability (Mostly Complete — Remaining Audit & Verification)
- [x] Isolate BLE request deadlines and continuation ownership (`26c158c`).
- [x] Isolate AI conversation generation and RTSP question lifecycle (`0ace6b4`).
- [x] Order interpreter output by segment and invalidate work on session change (`0ace6b4`).
- [x] Fix `AVAudioEngine` tap format mismatch crash across BT HFP/A2DP/mic switches (`cb3883e`).
- [x] Eliminate BLE searching/beeping loop on background/termination (`20e762d`).
- [ ] **Remaining**: Audit media & conversation persistence error surfacing (`LocalMediaStore.swift`) so durable disk write failures are explicitly reported to the user rather than silently dropped; add deterministic unit/race regressions for new `GeminiLiveTranslateEngine` & `ExplorerLocationManager`; run physical hardware verification checklist.

### R5 — Performance (Next Recommended Implementation Milestone)
- Streaming media download from Novatek HTTP with bounded memory (avoid loading large photos/videos entirely in RAM simultaneously).
- 3D Pocket Companion (`VIVEESceneKit3DView` / `CADisplayLink`) CPU/GPU/battery profiling (pause/throttle frame rate when backgrounded or off-tab).
- RTSP frame age, jitter, and VideoToolbox renderer metrics + live audio ring-buffer telemetry.

### R6 — Device Integration & Soak Testing
- Full real-device integration matrix: BW1300 + iPhone BLE, Wi-Fi `en0` pinning, RTSP preview, AirPods/BW1300/speaker audio switching, cellular fallback, and 60-minute combined thermal/battery soak test.

### R7 — Architecture
- Incremental resource coordinator (centralizing BLE / Wi-Fi / RTSP / AVAudioSession ownership so features never fight over hardware).
- Split oversized `BridgeViewModel.swift` (~2,500 lines) and `PhotoGeminiChatView.swift` (~6,300 lines) into focused feature view models and view files (requires owner approval for `.xcodeproj` / `xcodegen` file registration).
- Dependency injection and automated CI build/test gates.

### R8 — Hybrid Local AI (Planned — Do Not Ship Before R4–R6 Validation)
- A: Apple Foundation Models text; B: iOS 27 image attachments with capability checks; C: offline Apple Translation framework with downloaded language pairs; D: optional Neutrino-2 Mac server (text only until verified); E: benchmark quality, time-to-first-token, p95, RSS, thermal, and power against Gemini; F: capability-aware provider adapter, explicit fallback, no silent upload of local data. Keep Gemini for unsupported image/online tasks; isolate workloads from RTSP/audio.

### R9 — Pocket Explorer (Core A–F Implemented on `main`; G–H Remaining)
- [x] A: Explicit Core Location consent (`NSLocationWhenInUseUsageDescription`), start/pause/resume/stop, and accurate fixes (`ExplorerLocationManager`).
- [x] B: Native iOS 17 MapKit route display, saved sessions, and history sheet.
- [x] C: ~100 m geographic cell grid (`ExplorerCellID`), deduplication, GPS accuracy/jump filtering, and local footprint overlay.
- [x] D: Explorer rank title & stats (`ExplorerHistorySheet`).
- [x] E: Location-aware AI exploration missions in active companion persona voice (`askGeminiExplorerMission`).
- [x] F: Opt-in local photo/memory pins (glasses + iPhone camera + manual check-in), Google Maps navigation links, local `explorer_state.json`, GPX export, delete on request, and floating 3D EVE companion on the map.
- [ ] **Remaining G**: Local travel journal timeline (grouped daily stories/cards from sessions + pins + photos).
- [ ] **Remaining H**: Background / lock-screen GPS lifecycle, GeoJSON export option, battery profiling, and long-duration outdoor soak tests.
