# BW1300 / VIVEE Development Roadmap

2026-12-27 — R4 branch baseline: 14173559fb79c2b3fa823ffbe3f1380ca20639bf. R1–R3 reference: 4394550, 52/52 simulated tests in R3. No merge to feat/rtsp-live-preview without owner approval.

## R4 — Stability
- Isolate BLE request deadlines and continuation ownership; stale timeout cannot complete a later request.
- Isolate AI conversation generation and RTSP question lifecycle; discard obsolete results/errors after stop, clear or session change.
- Order interpreter output by segment and invalidate work when the session changes.
- Surface media and conversation persistence errors; verify durable success before reporting it.
- Review newly added Gemini Live audio lifecycle and resource contention; preserve current features.
- Re-run R1/R2/R3 on R4; add targeted deterministic race regressions; hardware tests remain explicitly unverified.

## R5 — Performance
Streaming media download / bounded memory; Companion profiling; frame age and renderer metrics.

## R6 — Device integration
BW1300 + iPhone BLE, Wi-Fi, RTSP, audio, cellular and 60-minute combined soak.

## R7 — Architecture
Incremental resource coordinator, feature-specific view models, dependency injection and CI gates.

## R8 — Hybrid local AI (planned, not implemented)
A: Apple Foundation Models text; B: iOS 27 image attachments with capability checks; C: offline Translation framework with downloaded language pairs; D: optional Neutrino-2 Mac server (text only until verified); E: benchmark quality, time-to-first-token, p95, RSS, thermal and power against Gemini; F: capability-aware provider adapter, explicit fallback, no silent upload of local data. Keep Gemini for unsupported image/online tasks. Device and OS gating; isolate workloads from RTSP/audio. Do not ship before R4–R6 validation.

## R9 — VIVEE Explorer (planned, not implemented)
A: explicit Core Location consent, start/pause/stop and accurate fixes; B: MapKit route display and history; C: own geographic cells and fog overlay, deduplicate, filter inaccurate points and implausible jumps; D: achievements and exploration stats; E: location-aware POIs and safe public-route missions; F: opt-in photo/voice/location memories; G: local travel journal; H: background/lock-screen lifecycle, battery and long-duration tests. Use MapKit initially and Google Maps links for navigation; keep map attribution and respect provider terms. Store user tracks locally by default, export GPX/GeoJSON and delete on request; no covert tracking or full-history upload. GPS accuracy indoors is limited; offline route capture separate from offline map availability.

R8/R9 require independent feature branches and explicit release gates. Neither feature is part of R4.
