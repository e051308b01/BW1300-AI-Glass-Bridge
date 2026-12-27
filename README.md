# 視界 AI（BW1300 AI Glass Bridge）

獨立於原廠 App 的 **BW1300（Ergotech Aero Sight）智慧眼鏡 × iPhone × Gemini AI 隨身橋接專案**，包含最新正式版 **iOS App（`v1.1.0-ios`）**、跨平台 **SharedCore Swift Package**，以及既有 **macOS 基線快照（R6-E17F5G）**。

> - 完整 iPhone 安裝與日常使用說明：請見 **[iOS 操作手冊 (`iOS/README.md`)](iOS/README.md)**  
> - 後續開發排程與架構守則（R4–R9）：請見 **[開發路線圖 (`DEVELOPMENT_ROADMAP.md`)](DEVELOPMENT_ROADMAP.md)**

---

## 專案架構

| 目錄 | 說明 |
| --- | --- |
| `iOS/BW1300GeminiApp/` | **iOS 17+ 原生 SwiftUI App（視界 AI · `v1.1.0-ios`）**：BW1300 眼鏡＋iPhone 雙鏡頭即時預覽、Gemini Live 即時通話與 Google 搜尋、Gemini 4 Live Translate 端到端同聲傳譯、3D 互動口袋夥伴、MapKit 探索地圖、BLE 靜默待機與 Siri 捷徑整合。 |
| `SharedCore/` | 純 Swift 共用核心套件（`BW1300SharedCore`）：E09 BLE 封包編解碼（含非破壞性熱點關閉 `0x67 00` / `0x39 00`）、Novatek HTTP/RTSP 唯讀媒體客戶端、Gemini 多模態 API 客戶端。 |
| `macOS/`、`Helpers/`、`Labs/`、`BuildArchive/` | 已驗證的 macOS 里程碑 **R6-E17F5G** 凍結基線（受 `release_manifest.json` SHA-256 保護，不可異動）。 |

---

## iOS `v1.1.0-ios` 核心功能總覽

- **雙鏡頭即時預覽（眼鏡 RTSP ＋ iPhone 相機）**：純 Swift UDP/TCP RTSP 串流與 VideoToolbox H.264 硬體解碼，支援 5 大 AI 視覺模式（一般詳解／語言老師／導遊／購物／閱讀），連著眼鏡 Wi-Fi 時自動透過行動網路呼叫 Gemini。
- **Gemini 4 Live Translate 同聲傳譯（免連眼鏡也能用）**：端到端語音直譯（`gemini-4-live-translate`），自動偵測 70+ 語言直譯為台灣繁中、聽到中文自動靜音、支援原聲複刻或自然中文聲線，頁面上提供單一播放裝置切換（AirPods／眼鏡／手機喇叭防回音），並保留系統語音辨識為備援。
- **Gemini Live 即時語音與視覺通話**：串流 `gemini-live-1` 雙工語音（含 Google 搜尋與即時鏡頭畫面），搭配低延遲環形音訊緩衝。
- **3D 互動口袋夥伴 × 探索地圖（R9 核心）**：SceneKit 3D EVE 造型、季節場景與 3D 頭飾換裝、360° 旋轉與體感互動；切換至探索地圖時，透明 3D EVE 直接懸浮在地圖上陪伴探索、記錄本機足跡格與拍照打卡（支援 GPX 匯出與 Google 導航）。
- **智慧眼鏡靜默待機與藍牙快拍**：按右鏡腳實體鍵（鎖螢幕也有效）即可透過 Gemini 分析眼前畫面並播報；退背景／同步完成／關閉預覽 25 秒後自動關閉閒置眼鏡 Wi-Fi 熱點並靜默維持 BLE 連線，消除搜尋提示音。

---

## macOS Source Snapshot（R6-E17F5G 基線說明）

Private source snapshot of verified macOS development milestone **R6-E17F5G** (`v0.1.0-macos-beta.1`):

- `macOS/main.swift` is an isolated COPY of the passing source, with runtime version labels driven by `CFBundleShortVersionString` and `CFBundleVersion` (`Packaging/Info.plist.version-template`).
- `Helpers/`, `SharedCore/` frozen files, `Labs/`, and `BuildArchive/` are integrity-locked in `release_manifest.json` and preserved untouched by iOS development.
- No photographs, cache, private network credentials, or binary apps are committed.

### macOS Keychain Credential Requirement
The macOS glasses Wi-Fi association calls read a user-provisioned macOS Keychain generic password: service `local.bw1300.glasses.wifi`, account `BW1300`. The device password must never be committed, logged, or hard-coded.
