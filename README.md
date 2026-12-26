# BW1300 AI Glass Bridge

獨立於原廠 App 的 **BW1300（Ergotech Aero Sight）智慧眼鏡 × Gemini AI 隨身橋接專案**，包含正式版 **iOS App（v1.0.0-ios）**、跨平台 **SharedCore Swift Package**，以及既有 **macOS 基線快照（R6-E17F5G）**。

> 完整 iPhone 安裝與日常使用說明，請見 **[iOS 操作手冊 (`iOS/README.md`)](iOS/README.md)**。

---

## 專案架構

| 目錄 | 說明 |
| --- | --- |
| `iOS/BW1300GeminiApp/` | **iOS 17+ 原生 SwiftUI App（v1.0.0-ios）**：BW1300 眼鏡自動連線與按鍵觸發問 AI、即時同聲傳譯、3D 互動口袋夥伴、Siri 捷徑整合、Apple 原生 HIG 介面。 |
| `SharedCore/` | 純 Swift 共用核心套件（`BW1300SharedCore`）：E09 BLE 封包編解碼、Novatek HTTP/RTSP 唯讀媒體客戶端、Gemini 多模態 API 客戶端（支援自動模型備援）。 |
| `macOS/`、`Helpers/`、`Labs/`、`BuildArchive/` | 已驗證的 macOS 里程碑 **R6-E17F5G** 凍結基線（受 `release_manifest.json` SHA-256 保護）。 |

---

## iOS v1.0.0 亮點總覽

- **智慧眼鏡免切 Wi-Fi 即問即聽**：開啟 App 自動連上 BW1300 藍牙，按右鏡腳拍照鍵（鎖螢幕也有效）即可透過 Gemini 分析眼前畫面並由眼鏡耳機朗讀；連上眼鏡 Wi-Fi 時自動抓取高清原圖並可存入 iPhone 相簿。
- **即時同聲傳譯（英／韓／日 ⇄ 繁中）**：預設「iPhone 收音＋眼鏡 A2DP 耳機播報」分離路由，消除 HFP 提示音，支援語速調整、一鍵 AI 整理重點與淺／深雙模式。
- **3D 互動口袋夥伴**：Metal 加速 SceneKit 3D 造型、季節動態場景（聖誕樹與飄雪、櫻花、夏夜星空、秋楓、冬日極光）、3D 頭飾換裝、360° 拖曳旋轉、輕撫呼嚕震動、iPhone 傾斜／搖晃體感、AirPods Pro 耳機陀螺儀連動、發呆邊緣探頭與主動找話題，名稱可於設定自由修改。
- **Siri 免開 App 語音提問**：內建 App Intents，設定純中文「捷徑」即可直接喊 Siri 問 Gemini。

詳細設定與操作教學請閱讀 **[`iOS/README.md`](iOS/README.md)**。

---

## macOS Source Snapshot（R6-E17F5G 基線說明）

Private source snapshot of verified macOS development milestone **R6-E17F5G** (`v0.1.0-macos-beta.1`):

- `macOS/main.swift` is an isolated COPY of the passing source, with runtime version labels driven by `CFBundleShortVersionString` and `CFBundleVersion` (`Packaging/Info.plist.version-template`).
- `Helpers/`, `SharedCore/` frozen files, `Labs/`, and `BuildArchive/` are integrity-locked in `release_manifest.json` and preserved untouched by iOS development.
- No photographs, cache, private network credentials, or binary apps are committed.

### macOS Keychain Credential Requirement
The macOS glasses Wi-Fi association calls read a user-provisioned macOS Keychain generic password: service `local.bw1300.glasses.wifi`, account `BW1300`. The device password must never be committed, logged, or hard-coded.
