# BW1300 Gemini — iOS 操作手冊（v1.0.0-ios）

獨立於原廠 App 的 **BW1300（Ergotech Aero Sight）智慧眼鏡 × Gemini AI × 3D 口袋夥伴** 原生 iOS App（支援 iOS 17+，共用 `SharedCore` Swift Package）。

---

## 一、介面總覽（4 大分頁）

| 分頁 | 用途 |
| --- | --- |
| **眼鏡** | 藍牙連線狀態與電量、一鍵看眼前／同步最新高清照片、即時同聲傳譯入口、口袋夥伴捷徑、最近同步照片預覽。 |
| **夥伴** | 真 3D SceneKit 口袋夥伴（季節場景、3D 頭飾換裝、360° 旋轉、輕撫呼嚕震動、iPhone 傾斜／搖晃體感、邊緣探頭、主動找話題、口袋連聊與看眼前）。 |
| **紀錄** | 所有從眼鏡同步或手動匯入的照片、純語音問答紀錄與同聲傳譯存檔，隨時重看對話或點擊耳機重播。 |
| **設定** | Gemini API Key 與模型選擇、夥伴名稱與體感開關、眼鏡按鍵／耳機朗讀／自動存相簿設定、Siri 口令教學、開發者診斷子頁。 |

---

## 二、核心功能與使用方式

### 1. 眼鏡按鍵即拍即問 Gemini（鎖螢幕也可用）
- **自動連線**：開啟 App 後自動重連上次配對的 BW1300 眼鏡，無需每次手動點連線。
- **按右鏡腳拍照鍵**：
  - **外出免切 Wi-Fi**：眼鏡會自動經由 BLE 傳輸預覽圖至 App，立即交給 Gemini 分析並從眼鏡耳機朗讀回答（鎖螢幕時也能觸發播報）。
  - **連著眼鏡 Wi-Fi（`192.168.1.254`）**：自動抓取 1,300 萬畫素高清原圖，文字與細節辨識更精準。
- **自動存入 iPhone 相簿**：在「設定 → 眼鏡與語音」開啟後，同步的高清照片會自動寫入系統相簿。
- **模型自動備援**：遇到 Gemini API 尖峰（HTTP 429 / 503）時，自動依序切換 `gemini-3.8-flash` → `gemini-3.6-flash` → `gemini-3.5-flash-lite`。

### 2. 即時同聲傳譯（英／韓／日 ⇄ 繁中）
- 在 **眼鏡** 分頁點擊「即時同聲傳譯」進入全螢幕雙語字幕介面。
- **分離音訊路由（零提示音）**：預設由 **iPhone 麥克風收音＋BW1300 眼鏡 A2DP 立體聲耳機播報**，徹底消除藍牙 HFP 通話模式切換的嗶嗶聲。
- **進階工具**：支援快速語種切換、耳機播報語速（慢速／標準／快速）、點擊任一句譯文單獨重播、**「✨ AI 重點」**一鍵由 Gemini 整理整段重點摘要、淺色／深色外觀切換，以及一鍵存入「紀錄」。

### 3. 3D 互動「口袋夥伴」
- **季節動態背景與 3D 頭飾**：點擊 3D 舞台右上角「季節 · 裝扮」，可選擇「自動隨季節」（12 月為聖誕冬夜＋聖誕樹與飄雪，另有春日櫻花、夏夜星空、秋日楓紅、冬日極光初雪）與 3D 頭飾（聖誕帽、麋鹿髮箍、櫻花髮夾、酷炫墨鏡、不戴配飾）。
- **多元互動方式**：
  - **拖曳旋轉**：單指 360° 旋轉慣性回彈；快速猛甩會頭暈冒 `× ×` 眼。
  - **輕輕來回撫摸**：輕柔滑動會觸發柔和呼嚕震動，讓夥伴臉紅冒愛心並提升好感度。
  - **體感互動（CoreMotion）**：左右或前後傾斜 iPhone 會跟著歪頭視差；搖一搖 iPhone 會彈跳翻滾回應。若配戴 AirPods Pro，可在設定開啟 **「AirPods Pro 耳機陀螺儀連動」** 同步點頭／搖頭動作（註：Apple 未開放 AirPods 充電盒本身的感測器，僅支援耳機本體 6 軸陀螺儀）。
  - **生命感行為**：發呆約 13 秒會偷偷躲到邊緣再探頭偷看你；發呆約 28 秒或點「✨ 想個話題」會主動開啟符合當下時段與季節的新話題。
- **自訂名稱與人格**：在 **設定 → 口袋夥伴** 可隨時修改夥伴名稱（留空恢復「口袋夥伴」）；夥伴頁左上角可切換 6 種性格或點「開盲盒」隨機抽換，並可開啟「眼鏡拍照套用夥伴語氣」。

### 4. Siri 免開 App 語音提問
在 iPhone 內建的 **「捷徑」App** 建立兩個捷徑，就能直接喊 Siri：
1. 新增捷徑 → 搜尋加入 **「問 Gemini」** → 將捷徑改名為 **「問我的AI」**。
2. 新增捷徑 → 搜尋加入 **「用眼鏡看眼前」** → 將捷徑改名為 **「看眼前」**。

---

## 三、在 Mac 上安裝與更新到 iPhone

### 首次建立 Xcode 專案（使用 XcodeGen）
```bash
brew install xcodegen   # 若尚未安裝
cd ~/Projects/BW1300-AI-Glass-Bridge/iOS
xcodegen generate
open BW1300GeminiApp.xcodeproj
```

### 日常拉取更新（免重跑 XcodeGen）
```bash
cd ~/Projects/BW1300-AI-Glass-Bridge
git pull origin main
```
接著直接在 Xcode 按 **`▶`（Run）** 即可更新安裝到 iPhone。

### 簽章與權限說明（免費 Apple ID vs 付費開發者）
1. 在 Xcode Target 的 **Signing & Capabilities** 選擇你的 **Team**，並將 Bundle Identifier 改為你的專屬名稱（例如 `com.yourname.bw1300gemini`）。
2. **免費 Personal Team（一般 Apple ID）**：請在 Signing & Capabilities 移除 `Hotspot Configuration` 權限後直接編譯。並在 App 的 **設定 → 開發者診斷** 保持「全自動 Wi-Fi 切換」關閉；平時在 iPhone 系統 Wi-Fi 對眼鏡熱點開啟「自動加入」，喚醒眼鏡熱點後即可順暢同步高清照片。
3. **付費 Apple Developer Program 帳號**：保留 `Hotspot Configuration`，即可啟用全自動切換眼鏡 Wi-Fi。

---

## 四、首次開啟設定清單
1. 切到 **設定** 分頁：
   - 貼上從 Google AI Studio 取得的 **Gemini API Key** 並點擊「儲存金鑰」（僅保存在本機 Keychain，以 HTTP Header `x-goog-api-key` 傳送，絕不寫入程式碼或日誌）。
   - 依喜好幫 **口袋夥伴** 取一個專屬名稱。
   - 若需要高清同步，可到「進階連線與開發者診斷」填入眼鏡 Wi-Fi 密碼（預設多為 `12345678`）。
2. 確認眼鏡已開機並靠近 iPhone，切回 **眼鏡** 分頁即可自動完成 BLE 連線。
3. 按一下右鏡腳拍照鍵，或點 **夥伴** 分頁開始體驗！

---

## 五、常見問題快速排查

- **免費帳號編譯出現 Hotspot Entitlement 錯誤**：在 Xcode 的 Signing & Capabilities 刪除 `Hotspot Configuration` 即可正常安裝。
- **連著眼鏡 Wi-Fi 時 Gemini 無法上網**：眼鏡熱點本身沒有網際網路，下載完高清照片後切回原本 Wi-Fi 或 4G/5G 即可提問；平時外出建議免切 Wi-Fi 直接按鏡腳拍照走藍牙傳圖最順手。
- **Google 即時搜尋開關報錯（HTTP 429 / Quota）**：AI Studio 免費層級對 Google Search Grounding 有額度限制，關閉「設定 → Google 即時搜尋」即可恢復正常免費額度。
- **所有敏感資料安全嗎？**：Gemini API Key 與眼鏡 Wi-Fi 密碼皆儲存在 iOS Keychain；照片、對話與夥伴好感度僅儲存在你 iPhone 本機，絕不上傳至第三方伺服器（提問時僅直接連線 Google Gemini API）。
