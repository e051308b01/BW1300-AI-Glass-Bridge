# BW1300 智慧眼鏡通訊協定盤點與探測手冊（Protocol Lab）

> 目標：以**安全、唯讀優先、零破壞性**的方式，補齊 BW1300 智慧眼鏡的 BLE / Wi-Fi (Novatek) / 藍牙音訊協定拼圖，為後續打造 **macOS + iPhone 跨平台 Gemini AI 橋接器** 鋪路。

---

## 一、目前已驗證的協定事實

### 1. BLE 私有控制通道
- **裝置名稱前綴**：`BW1300`（實機已見 `BW1300-0278`）
- **Service UUID**：`AA12`
- **Write Characteristic**：`AA13`（`writeWithResponse`）
- **Notify Characteristic**：`AA14`
- **封包結構**（見 `SharedCore/Sources/BW1300SharedCore/BLECodec.swift`）：
  ```text
  Byte 0..1 : Header  -> 去程 0xAB 0x55 / 回程 0xAC 0x55
  Byte 2..3 : Length  -> Big-endian UInt16 = payload.count + 2（含 cmd 與 checksum）
  Byte 4    : Command -> UInt8
  Byte 5..N : Payload -> 0..K bytes
  Last Byte : Checksum -> (Command + sum(Payload)) & 0xFF
  ```

| Command | 方向 | 已知 Payload | 狀態 | 說明 |
| :--- | :--- | :--- | :--- | :--- |
| `0x17` | 雙向 | 去程 `0x00`；回程 3 bytes (`tens&0x0F`, `ones&0x0F`, `charging 0/1`) | 已驗證 | 查詢眼鏡電池電量（充電旗標待交叉驗證） |
| `0x39` | 雙向 | 去程 `0x30` | 已驗證 | 喚醒並開啟眼鏡 Wi-Fi AP |
| `0x25` | 眼鏡 → 主機 | UTF-8 SSID 字串（如 `DH-wI-b294`） | 已驗證 | 開啟 Wi-Fi 後回報眼鏡 AP 的 SSID |
| `0x55` | 雙向 | 去程 `0x00` | 部分已知 | 裝置資訊查詢（待記錄完整回傳 payload） |
| `0x53` | 眼鏡 → 主機 | 已見 `0x01 0x0A` | 待交叉驗證 | 眼鏡主動推播的私有事件（候選：電量／狀態事件） |

### 2. Wi-Fi AP + Novatek HTTP 介面
- **Gateway IP**：`192.168.1.254`（Port 80）
- **已驗證端點**：
  - `GET /?custom=1&cmd=3015`：取得 XML 媒體清單（`<LIST><ALLFILE><FILE>...</FILE></ALLFILE></LIST>`）
  - 媒體下載：將 `FPATH`（如 `A:/DCIM/100HUNTI/IMAG0004.JPG`）映射為 HTTP 路徑下載

---

## 二、為了接上 Gemini（Mac + iPhone），我們要破譯的關鍵拼圖

| 優先序 | 探測目標 | 為什麼重要？ | 對應工具 |
| :---: | :--- | :--- | :--- |
| **P0** | **藍牙音訊（HFP 麥克風 + A2DP 喇叭）是否與 BLE 並行** | 若能同時連線，語音問 Gemini（錄音 → Gemini → TTS 播報回眼鏡）可直接走系統音訊，免破解私有語音協定 | `bw1300_audio_check.py` |
| **P0** | **眼鏡所有 GATT Services / Characteristics 清單** | 確認除了 `AA12` 外是否還有其他私有 Service（例如語音、AI 觸發、OTA 或感測器通知） | `bw1300_ble_sniffer.swift` |
| **P0** | **實體按鍵事件（AI 鍵 / 拍照鍵 / 錄影鍵 / 觸控）** | 若能攔截按鍵推播封包，按下眼鏡按鍵就能直接觸發你自己的 Gemini 流程 | `bw1300_ble_sniffer.swift` |
| **P1** | **Novatek HTTP 狀態查詢 / 遠端拍照 / 即時串流** | 確認是否支援無須按鍵直接拍照（`cmd=1001`）、即時串流（RTSP `554` / MJPEG `8192`）或狀態推播（Port `3333`） | `bw1300_novatek_probe.py` |
| **P1** | **BLE 關閉 Wi-Fi AP 指令** | 拉完圖後直接讓眼鏡關掉 Wi-Fi 省電，不用等眼鏡超時 | `bw1300_ble_sniffer.swift` |

---

## 三、安全守則（嚴格遵守）

1. **不動既有穩定基線**：本資料夾完全獨立於 `macOS/main.swift`、`Helpers/` 與 `release_manifest.json`。
2. **禁止盲測暴力送碼**：BLE 探測預設為**純被動監聽（0 寫入）**；僅在明確下指令時才發送已知唯讀查詢。
3. **禁止破壞性 Novatek 指令**：絕不發送格式化（`3010`）、刪除檔案（`4003`/`4004`）、恢復原廠（`3011`）、修改 Wi-Fi 密碼（`3003`/`3004`）或韌體更新指令。
4. **自動遮蔽敏感資訊**：所有探測紀錄自動過濾密碼與敏感欄位，且 `ProtocolLab/logs/` 已加入 `.gitignore`。

---

## 四、在 Mac 上執行探測的步驟

先切換到此分支並在終端機進入專案目錄：

```bash
cd ~/Projects/BW1300-AI-Glass-Bridge
git fetch origin
git checkout feat/protocol-probe-lab
```

### 步驟 1：檢查藍牙音訊與麥克風通道（約 5 秒）
將眼鏡開機並與 Mac 正常藍牙配對連線後執行：
```bash
./ProtocolLab/run_probes.sh audio
```

### 步驟 2：全 GATT 盤點 + 實體按鍵 BLE 監聽（純被動、零寫入）
確保**原廠 App 與既有 BW1300 App 已關閉**（避免搶佔 BLE 連線），然後執行：
```bash
./ProtocolLab/run_probes.sh ble
```
連線成功並印出所有 Service / Characteristic 後，**照順序測試並用終端機打字標記動作**（輸入標籤後按 Enter，會在日誌寫入時間戳記）：
1. 輸入 `photo_btn` → 按一下眼鏡的**拍照鍵**
2. 輸入 `ai_btn` → 按一下（或長按）眼鏡的**AI / 語音鍵**
3. 輸入 `video_start` → 觸發**開始錄影**，幾秒後輸入 `video_stop` 停止錄影
4. 輸入 `touch_or_vol` → 測試鏡腳滑動 / 雙擊 / 音量鍵（若有）
5. （選用）輸入 `:query 17` 測試電量查詢、輸入 `:query 55` 測試 `0x55` 裝置資訊回應
6. 輸入 `:quit` 或按 `Ctrl+C` 結束，紀錄會自動儲存在 `ProtocolLab/logs/ble_*.jsonl`

### 步驟 3：Novatek Wi-Fi 唯讀能力探測（選用）
連上眼鏡 Wi-Fi AP（`192.168.1.254`）後執行（純唯讀查詢，不會拍照或刪檔）：
```bash
./ProtocolLab/run_probes.sh novatek
```
> 若想額外驗證「遠端觸發拍一張照片」（`cmd=1001`），需手動明確加上 `--test-shutter` 參數才會執行。

---

## 五、回傳探測結果

完成後，把 `ProtocolLab/logs/` 產生的摘要輸出貼回對話，我們就能：
1. 把新破譯出的指令補進本文件與 `SharedCore`；
2. 立刻設計並實作 **Gemini AI 橋接架構（macOS + iPhone）**。
