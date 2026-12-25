# BW1300 Gemini — iOS App（iPhone / iPad）

獨立於原廠 App 的 **BW1300 智慧眼鏡 × Gemini AI 隨身橋接器**（支援 iOS 17+，共用 `SharedCore` Swift Package）。

## 核心功能
- **一鍵同步並問 Gemini**：BLE `0x39` 喚醒眼鏡 Wi-Fi → 接收 `0x25` SSID → 加入眼鏡 AP → 純 Swift 唯讀下載並驗證最新 JPEG（不刪眼鏡原檔）→ 自動中斷眼鏡 Wi-Fi 恢復 5G / 家中網路 → 呼叫 **Gemini API** 分析並可自動語音朗讀。
- **多輪照片問答 + 藍牙語音**：透過標準 iOS 藍牙音訊（HFP 麥克風 / A2DP 鏡腳喇叭）直接用語音提問，並把 Gemini 回答播報回眼鏡。
- **本機 Apple Vision OCR**：支援繁體中文＋英文離線辨識，並可選配附帶 OCR 結果給 Gemini 提升文字判讀準確度。
- **自訂模型與 Prompt**：支援切換 `gemini-2.5-flash` / `gemini-2.5-pro` 或自訂模型名稱，並自由編輯 System Prompt。
- **本機安全 Keychain**：Gemini API Key（以 HTTP Header `x-goog-api-key` 傳送）與眼鏡 Wi-Fi 密碼皆儲存在 iOS Keychain，絕不寫入程式碼或日誌。
- **BLE 封包即時監看**：內建折疊式 BLE 封包紀錄區，方便直接在手機上觀察 `0x53` 或其他眼鏡按鍵通知。

---

## 在 Mac 上用 Xcode 編譯到 iPhone

### 方法 A：使用 XcodeGen（推薦，一行產生 `.xcodeproj`）
```bash
brew install xcodegen   # 若尚未安裝
cd ~/Projects/BW1300-AI-Glass-Bridge/iOS
xcodegen generate
open BW1300GeminiApp.xcodeproj
```

### 方法 B：手動建立 Xcode 專案（不裝 XcodeGen）
1. 在 Xcode 選擇 **File → New → Project → iOS App**（Interface: SwiftUI，Language: Swift，Minimum Deployment: iOS 17.0）。
2. 將 `iOS/BW1300GeminiApp/` 底下所有 `.swift` 檔案與 `Info.plist` 加入專案。
3. 在 **Project → Package Dependencies → + → Add Local...** 加入 repo 根目錄的 `SharedCore/` 並連結 `BW1300SharedCore`。

---

## 簽章與權限說明（付費開發者 vs 免費 Apple ID）
1. 打開 Xcode Target 的 **Signing & Capabilities**，選擇你的 **Team**，並把 Bundle Identifier 改成你專屬的名稱（例如 `com.yourname.bw1300gemini`）。
2. **若你是付費 Apple Developer Program 帳號**：保留 `Hotspot Configuration`（`BW1300GeminiApp.entitlements`），即可享受「一鍵自動加入／離開眼鏡 Wi-Fi」。
3. **若你是免費 Personal Team（一般 Apple ID）**：請在 Xcode Signing & Capabilities 移除 `Hotspot Configuration` 權限後直接編譯安裝。App 會自動降級為手動模式——先點「開啟 iOS 設定」手動連上眼鏡 Wi-Fi，回到 App 點「直接讀取眼鏡清單（192.168.1.254）」下載，下載後切回網路就能正常使用 Gemini、Vision OCR 與藍牙語音！

---

## 首次開啟 App 設定
1. 切到 **設定** 分頁：
   - 貼上你的 **Gemini API Key**（從 Google AI Studio 取得）並點擊「儲存至 Keychain」。
   - 輸入你的 BW1300 **眼鏡 Wi-Fi 密碼**並儲存。
2. 切到 **Gemini 照片** 分頁，也可先點右上角 `+` 從 iPhone 相簿匯入任一張照片，立即測試 Gemini 分析、OCR 與語音問答。
3. 確認沒問題後，切回 **眼鏡同步** 分頁點擊「同步最新照片並問 Gemini」即可開始使用！
