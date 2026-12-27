# R4.2 Gemini Live Translate 穩定性修正

- Branch: fix/r4-live-translate-safety
- Base: 561352a279ed8c58cae57add4606c6e435226eba
- Previous independently archived R4.1 RC2:
  df0d5971924ae472e8ebd762975eecc04675e381
- Scope: R4.2-A1 microphone permission lifecycle race
- Changed App file: VoiceAssistantService.swift only
- Existing sessionID used to reject superseded permission callbacks
- Cancelled start task cannot revive a stopped session
- Deterministic Swift start-method fixture: 6/6 PASS
- Actual production start() method tested with simulated dependencies
- Full iOS App build: PENDING
- Transport/reconnect/audio/transcript races: PENDING
- iPhone + BW1300: deferred to R6
- Release gate: HOLD
- Main merge: NO

## R4.2-B1 WebSocket reconnect race safety

- Store reconnect Task and cancel it on stop.
- Invalidate old sessionID before closing previous transport.
- Reject cancelled or superseded delayed reconnect.
- Preserve existing retry budget of two attempts.
- R4.2-B1 production-method fixture: 6/6 PASS.
- R4.2-A1 regression: 6/6 PASS.
- Total current R4.2 deterministic fixtures: 12/12 PASS.
- Actual WebSocket transport and audio hardware: not verified.
- Remaining transport callbacks and audio races: PENDING.
- Full iOS App build: PENDING.
- Main merge: NO.
- Release gate: HOLD.


## R4.2-B2a — WebSocket transport ownership

- Time: 2026-12-27T17:27:13.725089+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Scope: GeminiLiveTranslateEngine only.
- Standard callbacks require session and delegate identity.
- Cellular callbacks require session and connection identity.
- Weak captures avoid retaining displaced transports.
- B2a Swift ownership fixtures: 10/10 PASS.
- A1 and B1 regression: 12/12 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift structure: 13/13.
- Audio taps format nil: 4/4.
- Off-main PCM side effects: pending B2b.
- Full iOS build: pending.
- Physical QA: deferred to R6.
- Commit/push/main merge: none.


## R4.2-B2b-C1 — QA compatibility repair

- Time: 2026-12-27T17:29:46.322419+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Previous B2b failure: generated Swift JSON escaping.
- Replaced fixture literal with JSONSerialization.
- Production App source unchanged by C1.
- B2b PCM receive fence retained.
- B2b fixtures: 12/12 PASS.
- A1/B1/B2a regression: 22/22 PASS.
- Total Swift fixtures: 34/34 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift files: 13/13.
- Audio taps format nil: 4/4.
- Full iOS build: pending.
- Sendable diagnostics reserved for further review.
- Physical QA: deferred to R6.
- No commit, push or main merge.


## R4.2-C1 — Outbound queue lifetime fence
- Setup and microphone queues capture transport fence.
- Stale outbound messages rejected.
- C1 Swift fixtures: 8/8 PASS.

## R4.2-C1A — QA regression compatibility

- Time: 2026-12-27T17:32:23.586171+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Previous failure: global guard count was too strict.
- Receive guard checks scoped to both receive functions.
- Original PCM dynamic tests retained.
- Production App source unchanged by C1A.
- A1/B1/B2a/B2b regression: 34/34 PASS.
- C1 outbound fixtures: 8/8 PASS.
- Total Swift fixtures: 42/42 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift structure: 13/13.
- Audio taps format nil: 4/4.
- Sendable diagnostics still under review.
- Audio graph lifetime: pending C2.
- Audio session lifetime: pending C3.
- Full iOS build: pending.
- Physical QA: deferred to R6.
- No commit, push or main merge.


## R4.2-C2 — Audio graph lifetime isolation

- Time: 2026-12-27T17:34:06.756776+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Independent lifetime fence and resampler per audio graph.
- Track installed tap before removing it.
- Cleanup incomplete graph on startup failure.
- Outbound audio requires both graph and transport fences.
- Old graph mic level callbacks rejected.
- Transport close retires existing audio graph.
- C1 QA adapted without removing existing fixtures.
- C2 Swift fixtures: 10/10 PASS.
- Previous Swift fixtures: 42/42 PASS.
- Total Swift fixtures: 52/52 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift structure: 13/13.
- Audio taps format nil: 4/4.
- Async audio session activation: pending C3.
- Full iOS build: pending.
- Physical QA: deferred to R6.
- No commit, push or main merge.


## R4.2-C3 — Audio session operation lifetime
- Serialized translate engine audio-session operations.
- Obsolete configuration requests rejected.
- Explicit deactivation ordered after in-flight work.
- Speaker fallback guarded by session and transport identity.
- Existing audio route settings retained.

## R4.2-C3A — QA access compatibility

- Time: 2026-12-27T17:37:03.240466+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Previous failure: private Swift type in QA method signature.
- Corrected waitTicket access level in QA only.
- Production App source unchanged by C3A.
- C3 Swift fixtures: 8/8 PASS.
- Previous Swift fixtures: 52/52 PASS.
- Total Swift fixtures: 60/60 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift files: 13/13.
- Audio taps format nil: 4/4.
- Cross-engine audio-session integration: pending R6.
- Sendable diagnostics remain under review.
- Full iOS build: pending.
- Physical QA: deferred to R6.
- No commit, push or main merge.


## R4.2-D1 — Transcript commit lifetime

- Time: 2026-12-27T17:39:10.434646+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Debounced commits require session, transport and ticket identity.
- Pending transcripts committed when transport closes.
- Final transcript chunks processed before goAway reconnect.
- Whitespace-only buffers cleared without creating records.
- Source-only text retained at transport boundary.
- D1 Swift fixtures: 12/12 PASS.
- Previous Swift fixtures: 60/60 PASS.
- Total Swift fixtures: 72/72 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift files: 13/13.
- Audio taps format nil: 4/4.
- Persistence and BridgeViewModel unchanged.
- Clear action and language metadata: pending D2.
- Full iOS build: pending.
- Physical QA: deferred to R6.
- No commit, push or main merge.


## R4.2-D2 — Transcript UI and language metadata

- Time: 2026-12-27T17:41:09.781275+08:00
- Version: v1.1.1-ios-r4.2-rc1
- Clear action discards pending text and cancels old flush tickets.
- Commit supplies active session source label and target language.
- Source label is UI-selected metadata, not detected language.
- Incoming future server packets are not blocked by clear.
- ViewModel uses engine-provided language metadata.
- Existing storage schema and LocalMediaStore unchanged.
- A1 and D1 QA adapted without removing fixtures.
- D1 QA harness lifetime retained explicitly.
- D2 fixtures: 6/6 PASS.
- Total Swift fixtures: 78/78 PASS.
- Frozen SHA256: 18/18, zero mismatches.
- Existing App Swift files: 13/13.
- Audio taps format nil: 4/4.
- Full iOS build and R1-R3 regression: pending E.
- Physical QA: deferred to R6.
- No commit, push or main merge.


## R4.2-E2A — Final Automated QA

- Version: v1.1.1-ios-r4.2-rc1
- Acceptance time: 2026-12-27T18:06:49.847640+08:00
- R4.2 fixtures: 78/78 PASS
- R1 SharedCore: 10/10 PASS
- R2 regression: 28/28 PASS
- R3 stress: 7/7 PASS
- iOS UI regression: 7/7 PASS
- Total automated tests: 130/130 PASS
- Previous HOLD was caused by Xcode success-marker compatibility.
- No tests rerun during E2A.
- Simulator: iPhone 18 Pro Max, iOS 27.3
- Full iOS build: PASS
- Frozen baseline: 18/18, zero mismatches
- Swift structure: 13/13 unchanged
- Audio taps: 4/4 format nil
- Production app source modified by E2A: NO
- UI process profiling: PASS
- Swift concurrency warnings: pending review
- Physical iPhone + BW1300 QA: deferred to R6
- Main merge: NO
- Release gate: HOLD
- Raw QA logs: /var/folders/wz/pskt65cn50b2wksl89ct543m0000gn/T/bw1300-r42e-uws8jb72/logs
- R3_UI_PROFILE name=all_ui_tests samples=241 rss_first_mib=5.47 rss_last_mib=261.69 rss_peak_mib=401.42 cpu_median_pct=36.30 cpu_peak_pct=96.80
- R3_UI_PROFILE name=companion_soak samples=34 rss_first_mib=167.41 rss_last_mib=94.14 rss_peak_mib=194.50 cpu_median_pct=46.00 cpu_peak_pct=60.50
