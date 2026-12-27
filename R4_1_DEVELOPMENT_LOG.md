# 視界 AI — R4.1 媒體與對話紀錄持久化安全

- 日期：2026-12-27（Asia/Taipei）
- 原始主線：`main` / `v1.1.0-ios` / `561352a279ed8c58cae57add4606c6e435226eba`
- 候選功能分支：`fix/r4-persistence-safety`
- 候選版本：`v1.1.1-ios-r4.1-rc1`（候選標記，不是已發行 iOS 版本；不修改 macOS VERSION.json 或 Xcode 專案）
- Release gate：**HOLD — 待 macOS Swift/Xcode、R1–R3 回歸及實機驗證**
- GitHub 狀態：私人儲存庫連接器回傳 404；本輪未建立遠端分支、未推送、未開 PR、未合併。以使用者提供的原始 ZIP 建立本機隔離 Git 工作副本；本機重建的基線 commit 並非遠端 SHA，發佈時只能將 patch 套用到實際 repo 的 561352a，不能推送重建的歷史。

## 1. 邊界與基線
- 原始 ZIP 的 archive comment 與指定完整 SHA 一致。
- `release_manifest.json` 18 項基線，修改前 SHA-256 18/18 PASS、0 mismatches。
- 使用者確認 App target 既有 13 個 Swift 檔案為結構基線；不新增 App Swift，不修改 project.yml、Xcode 專案、SharedCore、macOS、Helpers、Labs、BuildArchive。
- BLE 關閉熱點兩個安全 opcode、AA12 背景待機、音訊 installTap 4/4 format:nil 均保持原樣。
- `ExplorerLocationManager` 及其原本持久化實作未更動；只在 ViewModel 的既有探索照片／AI 對話存入 LocalMediaStore 路徑傳遞錯誤，R4 後續 Explorer 競態以及 R9 G–H 延後。
- 不做 R5 RAM/串流效能、R6 實機整合、R7 重構、R8、R9 新功能。

## 2. 發現與修正
| 問題 | R4.1 對應措施 |
|---|---|
| index.json / voice_sessions.json 寫入失敗被 try? 吞掉，in-memory 先變更 | 讀取最新磁碟狀態、組合候選資料、atomic write、成功後才更新 published 陣列，失敗拋出 MediaPersistenceError |
| 讀取 JSON 失敗被當作空陣列而覆寫 | 只有確定檔案不存在且允許初次建立時才視為空；解碼失敗、權限／保護鎖定均停止變更；已載入非空的索引突然消失也拒絕從空建立 |
| JPEG 寫入成功而 index 提交失敗 | 只回滾本次新 UUID 照片，不動舊資料；若清理也失敗，明確報告並保留可檢查的快取 |
| 已存在的眼鏡原圖索引但本機檔案遺失 | 重下載恢復原照片檔，保留原本 UUID、對話及分析，不新建重複索引 |
| 刪除時先移除圖片，索引若寫入失敗會遺失圖片 | 先提交索引，才刪快取；快取刪除失敗時嘗試回復舊索引以允許重試；回復也失敗則明示部分失敗 |
| App、Siri 語音紀錄交錯讀改寫 | 同一資料目錄內 advisory flock，非阻塞鎖競爭回報可重試；所有寫入在鎖內重新讀取；過期 session ID 不復活已刪除紀錄 |
| UI 仍顯示存檔成功 | Live 語音、一般問答、傳譯、照片 OCR／分析／對話、Siri、刪除、批次同步均傳遞錯誤；部分批次使用 partial 狀態而非完成綠勾；Siri 保留 AI 回答並加上未入庫警示 |
| 快拍預設被誤標為已在 Photos | 只有實際 PhotosPicker 匯入預設 alreadyInPhotos:true，手機／眼鏡新快拍預設 false；Photos 實際寫入成功才更新 index 標記，標記失敗與 Photos API 失敗分開回報；RTSP 依實際匯出結果顯示 |
| 媒體讀取失敗在主動 OCR／AI／匯出操作被忽略 | 操作改為 throwing read；縮圖維持 placeholder，不在 SwiftUI render 中改狀態 |
| 啟動／返回前景載入出錯無提示 | home／gallery 顯示 loadError，返回前景嘗試重新載入並清除已恢復的警示 |

## 3. 變更檔案
既有 Swift (6 個)：
- iOS/BW1300GeminiApp/Services/LocalMediaStore.swift
- iOS/BW1300GeminiApp/ViewModels/BridgeViewModel.swift
- iOS/BW1300GeminiApp/BW1300GeminiApp.swift
- iOS/BW1300GeminiApp/Views/GeminiGalleryView.swift
- iOS/BW1300GeminiApp/Views/GlassesSyncView.swift
- iOS/BW1300GeminiApp/Views/PhotoGeminiChatView.swift

新增隔離 QA（不是 App target）：
- QA/R4_1_PersistenceHarness.swift
- QA/r4_1_persistence_qa.py
- R4_1_DEVELOPMENT_LOG.md（本檔）

## 4. 版本軌跡
1. Read-only preflight：ZIP baseline、13 files、SHA-256 18/18。
2. 本機建立獨立候選分支，未與正式 Git 歷史連結。
3. 實作 fail-closed disk transactions、App / Siri 檔案鎖、錯誤回報與 UI caller audit。
4. 實作 15 個確定性 Swift 儲存故障測試與靜態檢查器。
5. 執行靜態 gate、修改範圍及 frozen hash 驗證；封存 candidate patch。等待 Swift/Xcode/實機回歸結果才能宣稱 R4.1 驗收通過。
6. 未推送至遠端，未建立 PR、未變更 main。

## 5. QA 實際結果
- STATIC_GATE：PASS（64 項檢查，包含 18 個 SHA、13 個既有 App Swift 檔、33 個 throwing call sites、原始碼範圍、R9 engine 不變及 BLE/音訊紅線）
- FROZEN_HASH：18/18 PASS，0 mismatches
- APP_SWIFT：13/13 檔名不變
- git diff --check：PASS
- Swift / Xcode：NOT RUN（本輪 Linux 雲端環境無 Swift 工具鏈、無 Xcode）
- R4.1 Swift 15 當中設計包括：照片重開、照片索引失敗回滾、metadata fail、損壞/遺失索引、下載去重/還原、刪除失敗/成功、Siri/App 交錯、voice write fail、損壞 voice JSON、lock contention、過期 session、載入恢復、目錄不可用。**這 15 案均待實際 Swift 執行，不宣稱通過。**
- SharedCore unit tests：NOT RUN
- 完整 R1–R3 回歸：NOT RUN。舊 .github/workflows/bw1300-r4-qa.yml 鎖定 fix/r4-stability 與舊 allowlist，不直接重用、不改既有 CI。
- iPhone 16 Pro + BW1300、AirPods、實際 Siri locked-screen：待實機驗證。

## 6. Mac 驗證
在實際 Git repo 的獨立分支套用 patch 後（原始 main 必須是指定 SHA），執行：

```bash
python3 QA/r4_1_persistence_qa.py --swift
```

這會先驗 18 個 SHA、13 個既有 Swift 與修改範圍，接著在系統暫存目錄建立獨立 SwiftPM 測試 package，使用實際 LocalMediaStore 程式片段以及原 SharedCore，測完可以刪除暫存，不會更動 App Xcode project 或凍結檔案。SharedCore 測試使用獨立 scratch path。不執行完整 iOS app build 或舊版 R1–R3 UI/效能 workflow。
其後在原有 Xcode 專案按 ▶，建議檢查：照片匯入、眼鏡快拍、本機紀錄重開、OCR/分析/對話、語音/傳譯存檔、手動/自動相簿匯出、部分下載、Siri 鎖屏與切回 App。沒有實際執行前均為待驗證。
提交前再次執行靜態 gate 並確認 SHA256_MISMATCHES=0；完整 R1–R3 與實機驗證依 Roadmap 保持應做項目。不得自行 merge main。

## 7. 已知限制與發布風險
- Atomic write 保護單一 JSON 提交，非跨 JPEG+JSON 的硬斷電交易 journal；若系統在 JPEG 寫入後、index 之前強制終止可能留下孤立快取。明確 write failure 可回滾新檔；原索引保護優先。
- Advisory lock 只有遵守同一 lock 的寫入者才有效。競爭時不阻塞、不自動重送、不默認覆寫，使用者須重試；Siri 與 App 的實機資料容器、鎖定資料保護與 suspend 行為待驗證。
- Siri 若首次讀取時檔案真正不存在，無法區別首次使用與外部刪除；但已存在且無法讀取/解碼時禁止覆寫。
- 新擷取照片的 Photos marker 邏輯已修正；既有歷史資料不做猜測式遷移，舊版可能已有錯誤標記。Photos framework 成功而 index 標記失敗時已告知避免重複匯出。
- R4.1 未改變 Explorer 自有 GPS 持久化/競態、音訊或其他硬體實作。
- 全部 Swift 編譯、測試、iOS Simulator 真實執行以及實機證據尚未取得，候選版不能視為 production release。

## R4.1-C — rc2 Swift compatibility fix
- Swift 6.4.4 Darwin.flock symbol ambiguity.
- Compatible lock symbol: `flock`.
- macOS and iOS compile probes: PASS.
- Lock semantics unchanged: LOCK_EX | LOCK_NB / LOCK_UN.
- Full Swift runtime QA pending result.
- Main unchanged; no merge or push.


## R4.1-C RC2 實際驗收紀錄
- Version: v1.1.1-ios-r4.1-rc2
- macOS/iOS flock compile probes: PASS
- R4.1 persistence tests: 15/15 PASS
- SharedCore tests: 10/10 PASS
- Frozen SHA-256: 18/18 PASS
- SHA-256 mismatches: 0
- Existing App Swift files: 13/13 PASS

## R4.1-D 完整 iOS 編譯紀錄
- Time: 2026-12-27T12:46:04.449549+08:00
- iOS Simulator full build: PASS
- Original Xcode project unchanged
- XcodeGen not executed
- R1–R3 full regression: PENDING
- iPhone + BW1300: 待實機驗證
- Release gate: HOLD
- Commit / Push / Main merge: NO


## R4.1-E1 核心回歸測試
- Time: 2026-12-27T16:36:34.688977+08:00
- Version: v1.1.1-ios-r4.1-rc2
- R4.1 persistence: 15/15 PASS
- SharedCore: 10/10 PASS
- R2 fault injection (28 tests): PASS
- R3 core stress (7 tests): PASS
- Original workflow hash verified
- R2/R3 fixtures executed in temporary copy only
- R4.1-E2 UI regression: PENDING
- iPhone + BW1300: 待實機驗證
- Release gate: HOLD
- Main merge: NO

```text
R3_METRIC name=ble_roundtrip ops=10000 elapsed_s=0.063 rss_before_bytes=21495808 rss_after_bytes=24051712 process_hwm_bytes=24051712 corrupt_rejected=1000
R3_METRIC name=gemini_sequential ops=300 elapsed_s=0.038 rss_before_bytes=24379392 rss_after_bytes=25542656 process_hwm_bytes=25542656 p50_ms=0.097 p95_ms=0.120 max_ms=7.491
R3_METRIC name=jpeg_24mib ops=1 elapsed_s=0.013 rss_before_bytes=25542656 rss_after_bytes=76136448 process_hwm_bytes=76136448 fixture_rss_bytes=50757632 payload_bytes=25165824
R3_METRIC name=mp4_64mib ops=1 elapsed_s=0.045 rss_before_bytes=76185600 rss_after_bytes=277594112 process_hwm_bytes=277594112 fixture_rss_bytes=143310848 payload_bytes=67108864
R3_METRIC name=mixed_concurrent ops=300 elapsed_s=0.017 rss_before_bytes=277610496 rss_after_bytes=278380544 process_hwm_bytes=278380544 batch_width=20 valid=300
R3_METRIC name=media_repeat ops=30 elapsed_s=0.017 rss_before_bytes=279379968 rss_after_bytes=280461312 process_hwm_bytes=280461312 payload_bytes=1048576 checkpoints_bytes=279379968,280461312,280461312,280461312,280461312,280461312,280461312
R3_METRIC name=xml_parse ops=1000 elapsed_s=0.259 rss_before_bytes=280477696 rss_after_bytes=280346624 process_hwm_bytes=281165824 records=20000

```


## R4.1-E2 iOS UI 回歸
- Time: 2026-12-27T16:46:44.369918+08:00
- Version: v1.1.1-ios-r4.1-rc2
- UI test build: PASS
- Original seven UI tests: FAIL
- CPU/RAM profile: INCOMPLETE
- XcodeGen: temporary QA project only
- Original Xcode project unchanged
- iPhone + BW1300: 待實機驗證
- Release gate: HOLD
- Commit / Push / Merge: NO

```text
R3_UI_PROFILE name=all_ui_tests samples=101 pids=7 rss_first_mib=12.72 rss_last_mib=132.66 rss_peak_mib=407.66 cpu_median_pct=11.00 cpu_peak_pct=84.90
R3_UI_PROFILE name=companion_soak samples=0 status=UNAVAILABLE

```


## R4.1-E2B 模擬器環境修復
- Time: 2026-12-27T16:56:17.438830+08:00
- E2A stopped: simulator data migration failed
- E2A UI tests not executed
- Simulator: iPhone 18 Pro Max
- Runtime: com.apple.CoreSimulator.SimRuntime.iOS-27-3
- Simulator health: PASS
- Targeted UI tests: PASS
- Production Swift source unchanged
- Physical hardware: 待實機驗證
- Release gate: HOLD


## R4.1-E2C 完整 UI 回歸
- Time: 2026-12-27T17:10:16.862853+08:00
- Version: v1.1.1-ios-r4.1-rc2
- Previous core regression: 60/60 PASS
- E2B targeted UI retest: 2/2 PASS
- Simulator: iPhone 18 Pro Max / iOS 27.3
- Full seven UI tests: PASS
- CPU/RAM profile: PASS
- Corrected test expectation: 視界
- Production source unchanged
- Physical hardware: 待實機驗證
- Release gate: HOLD
- Main merge: NO

```text
R3_UI_PROFILE name=all_ui_tests samples=259 rss_first_mib=276.02 rss_last_mib=187.62 rss_peak_mib=405.05 cpu_median_pct=32.20 cpu_peak_pct=113.50
R3_UI_PROFILE name=companion_soak samples=36 rss_first_mib=164.41 rss_last_mib=119.86 rss_peak_mib=188.08 cpu_median_pct=52.10 cpu_peak_pct=76.00
COMPANION_SOAK_DURATION_S=98

```


## R4.1 RC2 開發檢查點封存
- Time: 2026-12-27T17:21:41.759550+08:00
- Checkpoint: v1.1.1-ios-r4.1-rc2
- Branch: fix/r4-persistence-safety
- Frozen baseline SHA-256: 18/18 PASS
- SHA-256 mismatches: 0
- Existing iOS Swift files: 13/13 PASS
- Full iOS simulator build: PASS
- R4.1 persistence: 15/15 PASS
- SharedCore: 10/10 PASS
- R2 fault injection: 28/28 PASS
- R3 core stress: 7/7 PASS
- Corrected UI regression: 7/7 PASS
- Total automated regression: 67/67 PASS
- UI fixture corrected from 眼鏡 to 視界
- UI fixture changes were in temporary QA project only
- Simulator migration failure resolved using iPhone 18 Pro Max
- Companion soak: 98 seconds / PASS
- CPU/RAM profile: PASS
- Physical iPhone + BW1300 QA: deferred to R6 by owner
- Existing production data migration: not verified
- Release gate: HOLD
- Main merge: NOT AUTHORIZED
- Archive intent: independent GitHub branch and annotated tag
- Next milestone: R4.2 Gemini Live Translate race safety
