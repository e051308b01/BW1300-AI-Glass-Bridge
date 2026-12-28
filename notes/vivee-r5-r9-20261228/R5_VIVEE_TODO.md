# R5 VIVEE 效能與生命週期修復備忘（待回家後執行）
- 基線：v1.1.0-ios (561352a)，維持 13 個 App Swift 檔、18 凍結檔 SHA-256 = 0 mismatches。
- 目標檔案：iOS/BW1300GeminiApp/Views/PhotoGeminiChatView.swift (VIVEESceneKit3DView / Coordinator / ExplorerMapContent)
- 修復項：
1. 依 compactCompanionMode / lowPowerMode 動態調整 antialiasingMode 與 preferredFramesPerSecond。
2. 補齊 scenePhase != .active 與不可見時的渲染暫停／恢復閘門，避免雙實例同時跑 4X MSAA。
3. 確認 motionEnabled / airPodsMotionEnabled 在非前景或非 Pet 分頁時停止輪詢。
- 驗收方式：Instruments 對照 99s 操作前後 CPU/RAM/FPS；實機留待 R6。
