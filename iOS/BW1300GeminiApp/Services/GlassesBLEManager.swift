import Foundation
import CoreBluetooth
import BW1300SharedCore

struct BLELogEntry: Identifiable, Equatable {
    let id = UUID()
    let timestamp: Date
    let direction: String
    let summary: String
    let rawHex: String
}

enum GlassesBLEError: Error, LocalizedError {
    case bluetoothUnavailable(String)
    case notConnected
    case characteristicsUnavailable
    case wifiRefusedLowBatteryOrCharging
    case photoChannelUnavailable
    case emptyBLEPhoto
    case timeout(String)

    var errorDescription: String? {
        switch self {
        case .bluetoothUnavailable(let reason):
            return "藍牙無法使用：\(reason)"
        case .notConnected:
            return "尚未連線至 BW1300 眼鏡。"
        case .characteristicsUnavailable:
            return "找不到眼鏡控制通道（AA12 / AA13 / AA14）。"
        case .wifiRefusedLowBatteryOrCharging:
            return "眼鏡回傳 Wi-Fi 未開啟（若電量低於 15% 請先充電；若剛剛已開啟過，請再按一次「同步眼鏡新照片」重新喚醒）。"
        case .photoChannelUnavailable:
            return "這副眼鏡目前未開放 AA15 藍牙直傳照片通道（請查看「設定 → BLE 即時封包紀錄」確認回傳封包）。"
        case .emptyBLEPhoto:
            return "眼鏡未回傳完整的藍牙照片資料，請確認眼鏡已配戴且電量充足後再試一次。"
        case .timeout(let step):
            return "BLE 等待逾時：\(step)"
        }
    }
}

/// Manages CoreBluetooth communication with BW1300 glasses on iOS (AA12/AA13/AA14/AA15),
/// including automatic launch connect, background state restoration, and physical shutter detection.
@MainActor
final class GlassesBLEManager: NSObject, ObservableObject {
    static let shared = GlassesBLEManager()

    private static let savedPeripheralUUIDKey = "bw1300.ios.lastBLEPeripheralUUID"
    private static let restoreIdentifier = "local.bw1300.gemini.ble.central"

    @Published var isConnected = false
    @Published var isScanning = false
    @Published var isGlassesWiFiActive = false
    @Published var hasPhotoChannel = false
    @Published var photoTransferProgress: String?
    @Published var connectedName: String?
    @Published var statusText = "準備自動連線眼鏡..."
    @Published var battery: BWBatteryReading?
    @Published var discoveredSSID: String?
    @Published var eventLog: [BLELogEntry] = []

    private let serviceUUID = CBUUID(string: BW1300BLEConstants.serviceUUID)
    private let writeUUID = CBUUID(string: BW1300BLEConstants.writeUUID)
    private let notifyUUID = CBUUID(string: BW1300BLEConstants.notifyUUID)
    private let photoNotifyUUID = CBUUID(string: BW1300BLEConstants.photoNotifyUUID)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var photoNotifyChar: CBCharacteristic?
    private var isCmdNotifyReady = false
    private var isPhotoNotifyReady = false
    private var autoReconnectEnabled = false
    private var targetPrefix = BW1300BLEConstants.defaultDevicePrefix
    private var pendingFallbackSSID = "DH-wI-b294"

    private var readyRequestID = UUID()
    private var photoRequestID = UUID()
    private var ssidRequestID = UUID()
    private var ssidRequestIsLive = false
    private var readyDeadline: Task<Void, Never>?
    private var photoDeadline: Task<Void, Never>?
    private var ssidDeadline: Task<Void, Never>?
    private var readyContinuation: CheckedContinuation<Void, Error>? { didSet { readyDeadline?.cancel(); readyDeadline = nil } }
    private var ssidContinuation: CheckedContinuation<String, Error>? { didSet { ssidDeadline?.cancel(); ssidDeadline = nil } }
    private var photoContinuation: CheckedContinuation<Data, Error>? { didSet { photoDeadline?.cancel(); photoDeadline = nil } }

    /// Invoked whenever the glasses spontaneously push a complete JPEG over AA15.
    var onUnsolicitedBLEPhoto: (@MainActor (Data) -> Void)?
    /// Invoked when the user presses the physical shutter button on the glasses (`0x45 isTakePhoto` or `0x42` count +1).
    var onPhysicalShutterPressed: (@MainActor (String) -> Void)?

    // BLE AA15 photo reassembly state
    private var isCapturingPhoto = false
    private var isReceivingUnsolicitedPhoto = false
    private var unsolicitedWatchdogTask: Task<Void, Never>?
    private var expectedPhotoSize: Int?
    private var photoBuffer = Data()
    private var photoHighWaterMark = 0
    private var photoChunks: [(offset: Int, bytes: [UInt8])] = []
    var lastCompletedPhotoTimestamp: Date?
    private var lastCompletedPhotoData: Data?
    private var lastAppTriggeredPhotoAt: Date?
    private var lastPhysicalShutterAt: Date?
    private var lastKnownThumbnailCount: Int?
    private var lastThumbnailCountUpdatedAt: Date?
    private var waitingForPhysicalShutterFinish = false
    private var physicalShutterFallbackTask: Task<Void, Never>?
    private var scanStopTask: Task<Void, Never>?
    private var lastConnectedAt: Date?
    private var rapidDisconnectCount = 0
    private var reconnectCooldownUntil: Date = .distantPast

    override init() {
        super.init()
    }

    private func ensureCentral() -> CBCentralManager {
        if let existing = central {
            return existing
        }
        let manager = CBCentralManager(
            delegate: self,
            queue: nil,
            options: [CBCentralManagerOptionRestoreIdentifierKey: Self.restoreIdentifier]
        )
        central = manager
        return manager
    }

    /// Quietly auto-connects on app launch / foreground and keeps BLE alive in background.
    func startAutoConnect(devicePrefix: String) {
        let trimmed = devicePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetPrefix = trimmed.isEmpty ? BW1300BLEConstants.defaultDevicePrefix : trimmed
        self.autoReconnectEnabled = true

        if isConnected, peripheral?.state == .connected, writeChar != nil {
            return
        }
        let manager = ensureCentral()
        if manager.state == .poweredOn {
            startDiscovery(on: manager)
        }
    }

    func connectIfNeeded(devicePrefix: String) async throws {
        let trimmed = devicePrefix.trimmingCharacters(in: .whitespacesAndNewlines)
        self.targetPrefix = trimmed.isEmpty ? BW1300BLEConstants.defaultDevicePrefix : trimmed
        self.autoReconnectEnabled = true

        if isConnected, peripheral?.state == .connected, writeChar != nil {
            return
        }

        statusText = "正在搜尋 \(self.targetPrefix)..."
        isScanning = true

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.readyContinuation?.resume(throwing: GlassesBLEError.timeout("被新的連線請求取代"))
            self.readyContinuation = cont
            let requestID = UUID()
            self.readyRequestID = requestID

            let manager = self.ensureCentral()
            if manager.state == .poweredOn {
                self.startDiscovery(on: manager)
            }

            self.readyDeadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 15_000_000_000)
                guard !Task.isCancelled, let self = self, self.readyRequestID == requestID, self.readyContinuation != nil else { return }
                self.isScanning = false
                if let c = self.central, c.state == .poweredOn {
                    c.stopScan()
                }
                self.statusText = "找不到眼鏡，請確認已開機並靠近手機"
                self.readyContinuation?.resume(throwing: GlassesBLEError.timeout("連線眼鏡"))
                self.readyContinuation = nil
            }
        }
    }

    func queryBattery(devicePrefix: String) async throws {
        try await connectIfNeeded(devicePrefix: devicePrefix)
        try writeCommand(BWBLECodec.batteryQueryCommand(), label: "查詢電量 0x17")
    }

    /// Triggers glasses camera via BLE `0x22` and streams the JPEG directly back over BLE `AA15`
    /// without ever switching Wi-Fi (iPhone stays on 4G/5G/Home Wi-Fi!).
    func capturePhotoOverBLE(devicePrefix: String, highQuality: Bool = true) async throws -> Data {
        try await connectIfNeeded(devicePrefix: devicePrefix)
        guard hasPhotoChannel else {
            throw GlassesBLEError.photoChannelUnavailable
        }

        unsolicitedWatchdogTask?.cancel()
        unsolicitedWatchdogTask = nil
        isReceivingUnsolicitedPhoto = false
        isCapturingPhoto = true
        lastAppTriggeredPhotoAt = Date()
        expectedPhotoSize = nil
        photoBuffer = Data()
        photoHighWaterMark = 0
        photoChunks = []
        photoTransferProgress = "正在請眼鏡拍眼前畫面..."
        statusText = "正在透過藍牙直拍眼鏡畫面..."

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            self.photoContinuation?.resume(throwing: GlassesBLEError.timeout("被新的藍牙拍照請求取代"))
            self.photoContinuation = cont
            let requestID = UUID()
            self.photoRequestID = requestID

            do {
                let cmd = BWBLECodec.takePhotoBLECommand(highQuality: highQuality)
                try self.writeCommand(cmd, label: "藍牙直拍 0x22 (\(highQuality ? "0x31" : "0x30"))")
            } catch {
                self.resetPhotoCaptureState()
                self.photoContinuation?.resume(throwing: error)
                self.photoContinuation = nil
                return
            }

            self.photoDeadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 18_000_000_000)
                guard !Task.isCancelled, let self = self, self.photoRequestID == requestID, let pending = self.photoContinuation else { return }
                let recovered = BWBLECodec.repairBLEPhotoData(
                    chunks: self.photoChunks,
                    rawBuffer: self.photoBuffer,
                    expectedSize: self.expectedPhotoSize
                )
                self.resetPhotoCaptureState()
                self.photoContinuation = nil
                if recovered.count > 2048,
                   recovered[recovered.startIndex] == 0xFF,
                   recovered[recovered.index(after: recovered.startIndex)] == 0xD8 {
                    self.lastCompletedPhotoTimestamp = Date()
                    self.lastCompletedPhotoData = recovered
                    self.statusText = "藍牙直拍完成（逾時補救：\(recovered.count / 1024) KB）"
                    pending.resume(returning: recovered)
                } else {
                    self.statusText = "藍牙直拍逾時，未收到完整照片"
                    pending.resume(throwing: GlassesBLEError.timeout("等待眼鏡透過 AA15 傳回照片（已收 \(self.photoHighWaterMark) bytes）"))
                }
            }
        }
    }

    /// Pulls the newest already-saved physical photo thumbnail over BLE (`0x40` -> `0x37` -> `0x36`)
    /// without sending TAKE_PHOTO again, so the glasses do not click a second time.
    func pullLatestPhotoOverBLE(devicePrefix: String) async throws -> Data {
        try await connectIfNeeded(devicePrefix: devicePrefix)
        guard hasPhotoChannel else {
            throw GlassesBLEError.photoChannelUnavailable
        }

        let queryStartedAt = Date()
        try writeCommand(Self.commandFrame(0x40, payload: Array<UInt8>(repeating: 0, count: 1)), label: "查詢縮圖數量 0x40")
        var sentBareCountQuery = false
        let countDeadline = Date().addingTimeInterval(1.2)
        while Date() < countDeadline {
            if let updatedAt = lastThumbnailCountUpdatedAt, updatedAt >= queryStartedAt {
                break
            }
            if !sentBareCountQuery, Date().timeIntervalSince(queryStartedAt) > 0.6 {
                sentBareCountQuery = true
                try? writeCommand(Self.commandFrame(0x40, payload: []), label: "查詢縮圖數量 0x40（無 payload 重試）")
            }
            try? await Task.sleep(nanoseconds: 50_000_000)
        }

        guard let count = lastKnownThumbnailCount, count > 0 else {
            throw GlassesBLEError.timeout("尚未取得眼鏡縮圖數量 0x42")
        }
        let index = count - 1
        let indexPayload: Array<UInt8> = [UInt8((index >> 8) & 0xFF), UInt8(index & 0xFF)]

        unsolicitedWatchdogTask?.cancel()
        unsolicitedWatchdogTask = nil
        isReceivingUnsolicitedPhoto = false
        isCapturingPhoto = true
        expectedPhotoSize = nil
        photoBuffer = Data()
        photoHighWaterMark = 0
        photoChunks = []
        photoTransferProgress = "正在拉取剛拍好的照片（第 \(index + 1) / \(count) 張）..."
        statusText = "正在透過藍牙拉取實體拍照照片..."

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data, Error>) in
            self.photoContinuation?.resume(throwing: GlassesBLEError.timeout("被新的藍牙取圖請求取代"))
            self.photoContinuation = cont
            let requestID = UUID()
            self.photoRequestID = requestID

            do {
                try self.writeCommand(
                    Self.commandFrame(0x37, payload: indexPayload),
                    label: "查詢最新縮圖狀態 0x37 index=\(index) count=\(count)"
                )
            } catch {
                self.resetPhotoCaptureState()
                self.photoContinuation?.resume(throwing: error)
                self.photoContinuation = nil
                return
            }

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 150_000_000)
                guard let self = self, self.photoRequestID == requestID, self.photoContinuation != nil else { return }
                do {
                    try self.writeCommand(
                        Self.commandFrame(0x36, payload: indexPayload),
                        label: "拉取最新照片 0x36 index=\(index) count=\(count)"
                    )
                } catch {
                    self.resetPhotoCaptureState()
                    self.photoContinuation?.resume(throwing: error)
                    self.photoContinuation = nil
                }
            }

            // Probe other index encodings if the first request produced no AA15 transfer.
            // Each candidate is logged so we can tell which encoding the firmware accepts.
            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 2_500_000_000)
                guard let self = self,
                      self.photoRequestID == requestID,
                      self.photoContinuation != nil,
                      self.expectedPhotoSize == nil,
                      self.photoHighWaterMark == 0 else { return }
                let candidates: Array<(String, Array<UInt8>)> = Array(arrayLiteral:
                    ("探測A index=count 兩byte", Array<UInt8>(arrayLiteral: UInt8((count >> 8) & 0xFF), UInt8(count & 0xFF))),
                    ("探測B index=count 單byte", Array<UInt8>(arrayLiteral: UInt8(count & 0xFF))),
                    ("探測C index=count-1 little-endian", Array<UInt8>(arrayLiteral: UInt8(index & 0xFF), UInt8((index >> 8) & 0xFF))),
                    ("探測D index=0 兩byte", Array<UInt8>(arrayLiteral: 0, 0)),
                    ("探測E 無payload", Array<UInt8>())
                )
                for (label, payload) in candidates {
                    guard self.photoRequestID == requestID,
                          self.photoContinuation != nil,
                          self.expectedPhotoSize == nil,
                          self.photoHighWaterMark == 0 else { return }
                    do {
                        try self.writeCommand(
                            Self.commandFrame(0x37, payload: payload),
                            label: "\(label) 查詢縮圖狀態 0x37 count=\(count)"
                        )
                        try? await Task.sleep(nanoseconds: 150_000_000)
                        guard self.photoRequestID == requestID, self.photoContinuation != nil else { return }
                        try self.writeCommand(
                            Self.commandFrame(0x36, payload: payload),
                            label: "\(label) 拉取照片 0x36 count=\(count)"
                        )
                    } catch {
                        self.resetPhotoCaptureState()
                        self.photoContinuation?.resume(throwing: error)
                        self.photoContinuation = nil
                        return
                    }
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                }
                // Probe F: physical photos may have no pullable thumbnail.
                // Ask for a thumbnail capture (0x30) and see if a preview is pushed
                // over AA15, and whether it clicks a second time.
                guard self.photoRequestID == requestID,
                      self.photoContinuation != nil,
                      self.expectedPhotoSize == nil,
                      self.photoHighWaterMark == 0 else { return }
                self.lastAppTriggeredPhotoAt = Date()
                self.statusText = "拉圖無回應，改測縮圖模式拍照..."
                do {
                    try self.writeCommand(
                        BWBLECodec.takePhotoBLECommand(highQuality: false),
                        label: "探測F 縮圖模式拍照 0x22 (0x30)"
                    )
                } catch {
                    self.resetPhotoCaptureState()
                    self.photoContinuation?.resume(throwing: error)
                    self.photoContinuation = nil
                }
            }

            self.photoDeadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 22_000_000_000)
                guard !Task.isCancelled, let self = self, self.photoRequestID == requestID, let pending = self.photoContinuation else { return }
                let recovered = BWBLECodec.repairBLEPhotoData(
                    chunks: self.photoChunks,
                    rawBuffer: self.photoBuffer,
                    expectedSize: self.expectedPhotoSize
                )
                self.resetPhotoCaptureState()
                self.photoContinuation = nil
                if recovered.count > 2048,
                   recovered[recovered.startIndex] == 0xFF,
                   recovered[recovered.index(after: recovered.startIndex)] == 0xD8 {
                    self.lastCompletedPhotoTimestamp = Date()
                    self.lastCompletedPhotoData = recovered
                    self.statusText = "藍牙拉圖完成（逾時補救：\(recovered.count / 1024) KB）"
                    pending.resume(returning: recovered)
                } else {
                    self.statusText = "藍牙拉圖逾時，未收到完整照片"
                    pending.resume(throwing: GlassesBLEError.timeout("等待拉取最新照片 0x36 index=\(index) count=\(count)（已收 \(self.photoHighWaterMark) bytes）"))
                }
            }
        }
    }

    private static func commandFrame(_ command: UInt8, payload: Array<UInt8>) -> Data {
        let length = payload.count + 2
        var bytes: Array<UInt8> = [0xAB, 0x55, UInt8((length >> 8) & 0xFF), UInt8(length & 0xFF), command]
        bytes.append(contentsOf: payload)
        let crc = payload.reduce(Int(command)) { $0 + Int($1) } & 0xFF
        bytes.append(UInt8(crc))
        return Data(bytes)
    }

    private func resetPhotoCaptureState() {
        isCapturingPhoto = false
        isReceivingUnsolicitedPhoto = false
        unsolicitedWatchdogTask?.cancel()
        unsolicitedWatchdogTask = nil
        photoTransferProgress = nil
    }

    /// Sends BLE 0x39 to wake the glasses Wi-Fi AP.
    /// Resolves immediately on 0x25 SSID, or after 1.2s once 0x39 ACK=0x01 / 0x45 AP=active is received,
    /// and fails immediately if 0x39 returns 0x00 (low battery / charging).
    func wakeWiFiAP(devicePrefix: String, fallbackSSID: String? = nil) async throws -> String {
        try await connectIfNeeded(devicePrefix: devicePrefix)
        discoveredSSID = nil
        let cleanFallback = fallbackSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        pendingFallbackSSID = cleanFallback.isEmpty ? "DH-wI-b294" : cleanFallback
        statusText = "正在喚醒眼鏡 Wi-Fi..."

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            self.ssidContinuation?.resume(throwing: GlassesBLEError.timeout("被新的 Wi-Fi 喚醒取代"))
            self.ssidContinuation = cont
            let requestID = UUID()
            self.ssidRequestID = requestID
            self.ssidRequestIsLive = false

            do {
                try self.writeCommand(BWBLECodec.wakeWiFiCommand(), label: "喚醒 Wi-Fi AP 0x39")
            } catch {
                self.ssidContinuation?.resume(throwing: error)
                self.ssidContinuation = nil
                return
            }

            self.ssidDeadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard !Task.isCancelled, let self = self, self.ssidRequestID == requestID, let pending = self.ssidContinuation else { return }
                self.ssidContinuation = nil
                self.statusText = "眼鏡 Wi-Fi 熱點應已開啟：\(self.pendingFallbackSSID)"
                pending.resume(returning: self.pendingFallbackSSID)
            }
        }
    }

    /// Sends BLE `0x67 30` (`startLiveWiFiCommand`) to wake the glasses into Live Preview / RTSP Wi-Fi mode.
    func wakeLivePreviewWiFi(devicePrefix: String, fallbackSSID: String? = nil) async throws -> String {
        try await connectIfNeeded(devicePrefix: devicePrefix)
        discoveredSSID = nil
        let cleanFallback = fallbackSSID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        pendingFallbackSSID = cleanFallback.isEmpty ? "DH-wI-b294" : cleanFallback
        statusText = "正在送出直播 Wi-Fi 喚醒（0x67）..."

        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<String, Error>) in
            self.ssidContinuation?.resume(throwing: GlassesBLEError.timeout("被新的直播 Wi-Fi 喚醒取代"))
            self.ssidContinuation = cont
            let requestID = UUID()
            self.ssidRequestID = requestID
            self.ssidRequestIsLive = true

            do {
                try self.writeCommand(BWBLECodec.startLiveWiFiCommand(), label: "啟動直播 Wi-Fi 0x67 (30)")
            } catch {
                self.ssidContinuation?.resume(throwing: error)
                self.ssidContinuation = nil
                return
            }

            self.ssidDeadline = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !Task.isCancelled, let self = self, self.ssidRequestID == requestID, let pending = self.ssidContinuation else { return }
                self.ssidContinuation = nil
                self.statusText = "已送出 0x67 直播喚醒（請確認 iPhone 已連上眼鏡 Wi-Fi）"
                pending.resume(returning: self.discoveredSSID ?? self.pendingFallbackSSID)
            }
        }
    }

    /// Sends BLE `0x67 00` (`stopLiveWiFiCommand`) to cleanly stop Live Preview Wi-Fi and avoid overheating.
    func stopLivePreviewWiFi() {
        do {
            try writeCommand(BWBLECodec.stopLiveWiFiCommand(), label: "停止直播 Wi-Fi 0x67 (00)")
            isGlassesWiFiActive = false
            statusText = "已送出停止直播 Wi-Fi（0x67 00）"
        } catch {
            appendLog(direction: "ERR", summary: "停止直播 Wi-Fi 失敗：\(error.localizedDescription)", rawHex: "")
        }
    }

    /// Non-destructively stops BOTH Live Preview Wi-Fi (`0x67 00`) and Media Sync Wi-Fi AP (`0x39 00`)
    /// so the Novatek Wi-Fi hotspot stops broadcasting/searching and never triggers timeout chimes.
    func stopAllGlassesWiFi(force: Bool = false) {
        guard isConnected, peripheral?.state == .connected, writeChar != nil else { return }
        guard force || isGlassesWiFiActive else { return }
        do {
            try writeCommand(BWBLECodec.stopLiveWiFiCommand(), label: "關閉直播熱點 0x67 (00)")
            try writeCommand(BWBLECodec.stopWiFiAPCommand(), label: "關閉同步熱點 0x39 (00)")
            isGlassesWiFiActive = false
            statusText = "已關閉眼鏡 Wi-Fi 熱點（BLE 保持待機）"
        } catch {
            appendLog(direction: "ERR", summary: "關閉眼鏡 Wi-Fi 失敗：\(error.localizedDescription)", rawHex: "")
        }
    }

    /// Called when the app moves to background (Home button / screen lock):
    /// stops active scanning and shuts down any idle glasses Wi-Fi hotspot,
    /// while KEEPING the BLE AA12 control link alive so BW1300 stays quiet (no disconnected search chime!).
    func prepareForBackground(allowWiFiStayOpen: Bool) {
        stopActiveScan()
        if !allowWiFiStayOpen && isGlassesWiFiActive {
            stopAllGlassesWiFi(force: true)
        }
    }

    /// Called right before iOS terminates the app (user force-quits):
    /// immediately shuts down any active glasses Wi-Fi AP so the hotspot doesn't stay stuck broadcasting.
    func prepareForTermination() {
        stopActiveScan()
        if isGlassesWiFiActive {
            stopAllGlassesWiFi(force: true)
        }
    }

    func disconnect() {
        autoReconnectEnabled = false
        rapidDisconnectCount = 0
        reconnectCooldownUntil = .distantPast
        stopActiveScan()
        if isGlassesWiFiActive {
            stopAllGlassesWiFi(force: true)
        }
        if let c = central, c.state == .poweredOn {
            if let p = peripheral {
                c.cancelPeripheralConnection(p)
            }
        }
        peripheral = nil
        writeChar = nil
        photoNotifyChar = nil
        hasPhotoChannel = false
        isCmdNotifyReady = false
        isPhotoNotifyReady = false
        isConnected = false
        isGlassesWiFiActive = false
        connectedName = nil
        resetPhotoCaptureState()
        if let pendingPhoto = photoContinuation {
            photoContinuation = nil
            pendingPhoto.resume(throwing: GlassesBLEError.notConnected)
        }
        statusText = "未連線"
    }

    private func stopActiveScan() {
        scanStopTask?.cancel()
        scanStopTask = nil
        isScanning = false
        if let c = central, c.state == .poweredOn {
            c.stopScan()
        }
    }

    private func startBoundedScan(on manager: CBCentralManager, withServices services: [CBUUID]?) {
        scanStopTask?.cancel()
        isScanning = true
        statusText = "正在掃描 \(targetPrefix)..."
        manager.scanForPeripherals(withServices: services, options: nil)
        scanStopTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 12_000_000_000)
            guard !Task.isCancelled, let self, self.isScanning, !self.isConnected else { return }
            self.stopActiveScan()
            self.statusText = "等待眼鏡開機自動連線..."
        }
    }

    private func writeCommand(_ data: Data, label: String) throws {
        guard let p = peripheral, p.state == .connected else {
            throw GlassesBLEError.notConnected
        }
        guard let ch = writeChar else {
            throw GlassesBLEError.characteristicsUnavailable
        }
        let type: CBCharacteristicWriteType = ch.properties.contains(.write) ? .withResponse : .withoutResponse
        appendLog(direction: "TX", summary: label, rawHex: Self.hex(data))
        p.writeValue(data, for: ch, type: type)
    }

    private func startDiscovery(on manager: CBCentralManager) {
        switch manager.state {
        case .poweredOn:
            // 1) Fast background-capable passive reconnect using saved peripheral UUID (no scan required!).
            // CoreBluetooth holds a pending connect request quietly at OS level with zero chime spam.
            if let uuidStr = UserDefaults.standard.string(forKey: Self.savedPeripheralUUIDKey),
               let uuid = UUID(uuidString: uuidStr),
               let saved = manager.retrievePeripherals(withIdentifiers: [uuid]).first {
                peripheral = saved
                stopActiveScan()
                statusText = "正在自動連線 \(saved.name ?? targetPrefix)..."
                manager.connect(saved, options: nil)
                // Only run a brief foreground fallback scan if an explicit user action (`readyContinuation`) is waiting.
                if readyContinuation != nil {
                    Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        guard let self, !self.isConnected, self.readyContinuation != nil,
                              let c = self.central, c.state == .poweredOn, !self.isScanning else { return }
                        self.startBoundedScan(on: c, withServices: nil)
                    }
                }
                return
            }

            // 2) Already connected to system GATT service AA12.
            let existing = manager.retrieveConnectedPeripherals(withServices: [serviceUUID])
            if let match = existing.first(where: {
                ($0.name ?? "").lowercased().contains(targetPrefix.lowercased())
            }) {
                peripheral = match
                stopActiveScan()
                statusText = "正在連線 \(match.name ?? targetPrefix)..."
                manager.connect(match, options: nil)
                return
            }

            // 3) Bounded BLE discovery scan (specifies serviceUUID when auto-connecting so background mode stays compliant).
            startBoundedScan(on: manager, withServices: readyContinuation != nil ? nil : [serviceUUID])

        case .unauthorized:
            failReady(GlassesBLEError.bluetoothUnavailable("請至 iOS「設定」開啟本 App 的藍牙權限"))
        case .poweredOff:
            failReady(GlassesBLEError.bluetoothUnavailable("請先開啟 iPhone 藍牙"))
        case .unsupported:
            failReady(GlassesBLEError.bluetoothUnavailable("此裝置不支援 BLE"))
        default:
            statusText = "等待藍牙系統就緒..."
        }
    }

    private func failReady(_ error: Error) {
        stopActiveScan()
        statusText = error.localizedDescription
        readyContinuation?.resume(throwing: error)
        readyContinuation = nil
    }

    private func appendLog(direction: String, summary: String, rawHex: String) {
        eventLog.insert(
            BLELogEntry(timestamp: Date(), direction: direction, summary: summary, rawHex: rawHex),
            at: 0
        )
        if eventLog.count > 50 {
            eventLog.removeLast(eventLog.count - 50)
        }
    }

    private static func hex(_ data: Data) -> String {
        data.map { String(format: "%02X", $0) }.joined(separator: " ")
    }

    // MARK: - MainActor Event Handlers

    private func handleStateUpdate(_ manager: CBCentralManager) {
        if readyContinuation != nil || (autoReconnectEnabled && !isConnected && Date() >= reconnectCooldownUntil) {
            startDiscovery(on: manager)
        }
    }

    private func handleRestoredPeripherals(_ peripherals: [CBPeripheral]) {
        guard let restored = peripherals.first else { return }
        autoReconnectEnabled = true
        peripheral = restored
        connectedName = restored.name ?? targetPrefix
        restored.delegate = self
        if restored.state == .connected {
            statusText = "背景恢復藍牙連線中..."
            restored.discoverServices([serviceUUID])
        } else if let manager = central, manager.state == .poweredOn {
            manager.connect(restored, options: nil)
        }
    }

    private func handleDiscovered(_ manager: CBCentralManager, device: CBPeripheral, localName: String) {
        guard peripheral == nil || peripheral?.state != .connected else { return }
        guard localName.lowercased().contains(targetPrefix.lowercased()) else { return }
        peripheral = device
        stopActiveScan()
        statusText = "正在連線 \(localName)..."
        manager.connect(device, options: nil)
    }

    private func handleConnected(_ device: CBPeripheral) {
        stopActiveScan()
        lastConnectedAt = Date()
        UserDefaults.standard.set(device.identifier.uuidString, forKey: Self.savedPeripheralUUIDKey)
        connectedName = device.name ?? targetPrefix
        statusText = "已連線，初始化通道..."
        device.delegate = self
        device.discoverServices([serviceUUID])
    }

    private func handleDisconnected(_ error: Error?) {
        let previousPeripheral = peripheral
        let connectedDuration = lastConnectedAt.map { Date().timeIntervalSince($0) } ?? 99
        if connectedDuration < 4.0 {
            rapidDisconnectCount += 1
        } else {
            rapidDisconnectCount = 0
        }

        isConnected = false
        isGlassesWiFiActive = false
        hasPhotoChannel = false
        isCmdNotifyReady = false
        isPhotoNotifyReady = false
        writeChar = nil
        photoNotifyChar = nil
        peripheral = nil
        resetPhotoCaptureState()
        if let pending = readyContinuation {
            readyContinuation = nil
            pending.resume(throwing: error ?? GlassesBLEError.notConnected)
        }
        if let pendingPhoto = photoContinuation {
            photoContinuation = nil
            pendingPhoto.resume(throwing: error ?? GlassesBLEError.notConnected)
        }

        // Anti-chime protection: if glasses drop within 4s three times in a row (e.g. powering off or
        // official app contending for BLE), pause reconnect for 30s to prevent repeated connect/disconnect beeps.
        if rapidDisconnectCount >= 3 {
            reconnectCooldownUntil = Date().addingTimeInterval(30)
            rapidDisconnectCount = 0
            statusText = "偵測到連續斷線，已暫停重連 30 秒避免提示音循環"
            appendLog(direction: "SYS", summary: "觸發防提示音冷卻（30s，請確認未同時開啟原廠 App）", rawHex: "")
            return
        }

        statusText = autoReconnectEnabled ? "眼鏡已離線，靜默等待回連..." : "已離線（點擊同步時將自動重連）"

        // Arm CoreBluetooth's single passive pending connection (no polling timer, no chime spam!).
        if autoReconnectEnabled,
           Date() >= reconnectCooldownUntil,
           let prev = previousPeripheral,
           let manager = central,
           manager.state == .poweredOn {
            self.peripheral = prev
            manager.connect(prev, options: nil)
        }
    }

    private func triggerPhysicalShutterIfAllowed(reason: String) {
        if isCapturingPhoto || isReceivingUnsolicitedPhoto { return }
        if let appShot = lastAppTriggeredPhotoAt, Date().timeIntervalSince(appShot) < 10.0 {
            return
        }
        if let lastPhysical = lastPhysicalShutterAt, Date().timeIntervalSince(lastPhysical) < 6.0 {
            return
        }
        lastPhysicalShutterAt = Date()
        appendLog(direction: "RX", summary: "觸發實體拍照聯動：\(reason)", rawHex: "")
        onPhysicalShutterPressed?(reason)
    }

    private func handlePhotoFrameData(_ data: Data) {
        guard let photoFrame = BWBLECodec.decodePhotoFrame(data) else {
            if isCapturingPhoto || isReceivingUnsolicitedPhoto {
                appendLog(direction: "RX", summary: "AA15 非標準封包 (\(data.count) bytes)", rawHex: Self.hex(data.prefix(20)))
            }
            return
        }
        let bytes = [UInt8](photoFrame.payload)
        switch photoFrame.command {
        case BWBLEPhotoFrame.cmdPhotoStart:
            let spontaneous = !isCapturingPhoto
            if spontaneous {
                isReceivingUnsolicitedPhoto = true
                unsolicitedWatchdogTask?.cancel()
                unsolicitedWatchdogTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 15_000_000_000)
                    guard !Task.isCancelled, let self = self, self.isReceivingUnsolicitedPhoto, !self.isCapturingPhoto else { return }
                    self.resetPhotoCaptureState()
                }
            }
            expectedPhotoSize = nil
            if bytes.count >= 4 {
                expectedPhotoSize = (Int(bytes[2]) << 8) | Int(bytes[3])
            }
            photoBuffer = Data(count: expectedPhotoSize ?? 0)
            photoHighWaterMark = 0
            photoChunks = []
            let sizeLabel = expectedPhotoSize.map { "\($0) bytes" } ?? "未知大小"
            photoTransferProgress = spontaneous
                ? "偵測到眼鏡拍照，藍牙接收中（\(sizeLabel)）..."
                : "開始接收眼鏡照片（\(sizeLabel)）..."
            appendLog(
                direction: "RX",
                summary: spontaneous ? "AA15 眼鏡主動推播 PHOTO_START (\(sizeLabel))" : "AA15 PHOTO_START (\(sizeLabel))",
                rawHex: Self.hex(data.prefix(20))
            )

        case BWBLEPhotoFrame.cmdPhotoTrans:
            // Silently ignore stray trailing chunks when no transfer is active (prevents BLE log flooding).
            guard isCapturingPhoto || isReceivingUnsolicitedPhoto else { return }
            guard bytes.count > 4 else { return }
            let offset = (Int(bytes[0]) << 24)
                | (Int(bytes[1]) << 16)
                | (Int(bytes[2]) << 8)
                | Int(bytes[3])
            let chunkBytes = Array(bytes[4...])
            let endOffset = offset + chunkBytes.count
            guard offset >= 0, endOffset <= 4 * 1024 * 1024 else { return }
            if photoBuffer.count < endOffset {
                photoBuffer.append(contentsOf: repeatElement(0, count: endOffset - photoBuffer.count))
            }
            photoBuffer.replaceSubrange(offset..<endOffset, with: chunkBytes)
            photoHighWaterMark = max(photoHighWaterMark, endOffset)
            photoChunks.append((offset: offset, bytes: chunkBytes))

            if let expected = expectedPhotoSize, expected > 0 {
                let pct = min(100, Int((Double(photoHighWaterMark) / Double(expected)) * 100.0))
                photoTransferProgress = "接收眼鏡照片中 \(pct)%（\(photoHighWaterMark / 1024) KB）..."
            } else {
                photoTransferProgress = "接收眼鏡照片中（\(photoHighWaterMark / 1024) KB）..."
            }

        case BWBLEPhotoFrame.cmdPhotoEnd:
            guard isCapturingPhoto || isReceivingUnsolicitedPhoto else { return }
            let wasUnsolicited = isReceivingUnsolicitedPhoto && photoContinuation == nil
            let finalData = BWBLECodec.repairBLEPhotoData(
                chunks: photoChunks,
                rawBuffer: photoBuffer,
                expectedSize: expectedPhotoSize
            )
            let chunkCount = photoChunks.count
            resetPhotoCaptureState()

            let isValidJPEG = finalData.count > 512
                && finalData[finalData.startIndex] == 0xFF
                && finalData[finalData.index(after: finalData.startIndex)] == 0xD8

            if let pending = photoContinuation {
                photoContinuation = nil
                appendLog(
                    direction: "RX",
                    summary: "AA15 PHOTO_END（\(finalData.count) bytes，共 \(chunkCount) 塊）",
                    rawHex: Self.hex(data.prefix(16))
                )
                if isValidJPEG {
                    lastCompletedPhotoTimestamp = Date()
                    lastCompletedPhotoData = finalData
                    statusText = "藍牙直拍完成（\(finalData.count / 1024) KB）"
                    pending.resume(returning: finalData)
                } else {
                    statusText = "藍牙照片資料異常（\(finalData.count) bytes）"
                    pending.resume(throwing: GlassesBLEError.emptyBLEPhoto)
                }
            } else if wasUnsolicited {
                // Deduplicate if the glasses firmware echoed the same image right after a BLE capture.
                if let prevTime = lastCompletedPhotoTimestamp,
                   Date().timeIntervalSince(prevTime) < 8.0,
                   lastCompletedPhotoData == finalData {
                    appendLog(
                        direction: "RX",
                        summary: "AA15 略過重複照片（\(finalData.count) bytes）",
                        rawHex: Self.hex(data.prefix(16))
                    )
                    return
                }
                appendLog(
                    direction: "RX",
                    summary: "AA15 眼鏡實體拍照接收完成（\(finalData.count) bytes，共 \(chunkCount) 塊）",
                    rawHex: Self.hex(data.prefix(16))
                )
                if isValidJPEG {
                    lastCompletedPhotoTimestamp = Date()
                    lastCompletedPhotoData = finalData
                    statusText = "已收到眼鏡主動拍照（\(finalData.count / 1024) KB）"
                    onUnsolicitedBLEPhoto?(finalData)
                }
            }

        default:
            if isCapturingPhoto || isReceivingUnsolicitedPhoto {
                let cmdHex = String(format: "0x%02X", photoFrame.command)
                appendLog(direction: "RX", summary: "AA15 未知指令 \(cmdHex)", rawHex: Self.hex(data.prefix(20)))
            }
        }
    }

    private func handleIncomingData(_ data: Data, from characteristicUUID: CBUUID) {
        if characteristicUUID == photoNotifyUUID {
            handlePhotoFrameData(data)
            return
        }

        let rawHex = Self.hex(data)
        guard let frame = try? BWBLECodec.decode(data) else {
            appendLog(direction: "RX", summary: "非標準封包 (\(data.count) bytes)", rawHex: rawHex)
            return
        }

        let event = BWBLECodec.parseEvent(from: frame)
        switch event {
        case .battery(let reading):
            battery = reading
            let chargeLabel = reading.isChargingCandidate ? "充電中" : "使用中"
            statusText = "電量 \(reading.percent)%（\(chargeLabel)）"
            appendLog(direction: "RX", summary: "電量 0x17: \(reading.percent)% (\(chargeLabel))", rawHex: rawHex)

        case .batteryPush(let reading):
            battery = reading
            let chargeLabel = reading.isChargingCandidate ? "充電中" : "使用中"
            statusText = "電量 \(reading.percent)%（\(chargeLabel)）"
            appendLog(direction: "RX", summary: "電量推播 0x53: \(reading.percent)% (\(chargeLabel))", rawHex: rawHex)

        case .takePhotoAck:
            if isCapturingPhoto {
                photoTransferProgress = "眼鏡已快門拍照，正在透過藍牙傳回..."
            }
            appendLog(direction: "RX", summary: "拍照確認 0x22（等待 AA15 影像）", rawHex: rawHex)

        case .thumbnailCount(let count, _):
            let previous = lastKnownThumbnailCount
            lastKnownThumbnailCount = count
            lastThumbnailCountUpdatedAt = Date()
            appendLog(direction: "RX", summary: "媒體計數 0x42：\(count)", rawHex: rawHex)
            if waitingForPhysicalShutterFinish {
                // Camera just saved the photo; schedule a 1.6s fallback in case 0x45 idle doesn't follow.
                physicalShutterFallbackTask?.cancel()
                physicalShutterFallbackTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_600_000_000)
                    guard !Task.isCancelled, let self = self, self.waitingForPhysicalShutterFinish else { return }
                    self.waitingForPhysicalShutterFinish = false
                    self.triggerPhysicalShutterIfAllowed(reason: "實體拍照完成 0x42 (\(count))")
                }
            } else if let prev = previous, count > prev {
                triggerPhysicalShutterIfAllowed(reason: "實體拍照完成 0x42 (\(prev)→\(count))")
            }

        case .wakeWordStart:
            appendLog(direction: "RX", summary: "眼鏡語音喚醒 0x97", rawHex: rawHex)

        case .wifiWakeAck(let accepted, _):
            if accepted {
                isGlassesWiFiActive = true
                statusText = "眼鏡 Wi-Fi 已啟動（\(pendingFallbackSSID)）"
                appendLog(direction: "RX", summary: "Wi-Fi 喚醒成功 0x39 (0x01)", rawHex: rawHex)
                // Give 0x25 1.2s to report a custom SSID; otherwise return immediately!
                let requestID = ssidRequestID
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard !Task.isCancelled, let self = self, self.ssidRequestID == requestID, self.ssidRequestIsLive == false, let pending = self.ssidContinuation else { return }
                    self.ssidContinuation = nil
                    pending.resume(returning: self.pendingFallbackSSID)
                }
            } else {
                isGlassesWiFiActive = false
                statusText = "眼鏡拒絕開啟 Wi-Fi（請確認電量 > 15% 且未充電）"
                appendLog(direction: "RX", summary: "Wi-Fi 喚醒被拒 0x39 (0x00)", rawHex: rawHex)
                if !ssidRequestIsLive, let pending = ssidContinuation {
                    ssidContinuation = nil
                    pending.resume(throwing: GlassesBLEError.wifiRefusedLowBatteryOrCharging)
                }
            }

        case .liveWiFiAck(let accepted, let rawPayload):
            let payloadHex = rawPayload.map { String(format: "%02X", $0) }.joined(separator: " ")
            appendLog(direction: "RX", summary: "直播 Wi-Fi 回應 0x67 (\(payloadHex))", rawHex: rawHex)
            if accepted {
                isGlassesWiFiActive = true
                statusText = "直播 Wi-Fi 0x67 已回應（\(pendingFallbackSSID)）"
                let requestID = ssidRequestID
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_500_000_000)
                    guard !Task.isCancelled, let self = self, self.ssidRequestID == requestID, self.ssidRequestIsLive == true, let pending = self.ssidContinuation else { return }
                    self.ssidContinuation = nil
                    pending.resume(returning: self.discoveredSSID ?? self.pendingFallbackSSID)
                }
            } else {
                statusText = "眼鏡拒絕 0x67 直播 Wi-Fi（\(payloadHex)）"
                if ssidRequestIsLive, let pending = ssidContinuation {
                    ssidContinuation = nil
                    pending.resume(throwing: GlassesBLEError.wifiRefusedLowBatteryOrCharging)
                }
            }

        case .wifiSSID(let ssid):
            discoveredSSID = ssid
            isGlassesWiFiActive = true
            statusText = "眼鏡 Wi-Fi 已開啟：\(ssid)"
            appendLog(direction: "RX", summary: "眼鏡 SSID (0x25): \(ssid)", rawHex: rawHex)
            if let pending = ssidContinuation {
                ssidContinuation = nil
                pending.resume(returning: ssid)
            }

        case .wifiStatus45(let apActive, let rawPayload):
            let flags = BWBLECodec.decodeActionSyncFlags(from: rawPayload)
            isGlassesWiFiActive = apActive
            let flagSummary = flags.activeLabels.isEmpty ? "待機" : flags.activeLabels.joined(separator: ", ")
            appendLog(direction: "RX", summary: "狀態 0x45：\(flagSummary)", rawHex: rawHex)
            if apActive {
                statusText = "眼鏡 Wi-Fi 熱點運作中（\(discoveredSSID ?? pendingFallbackSSID)）"
            }
            if flags.isTakePhoto {
                let recentAppShot = lastAppTriggeredPhotoAt.map { Date().timeIntervalSince($0) < 10.0 } ?? false
                if !isCapturingPhoto, !isReceivingUnsolicitedPhoto, !recentAppShot {
                    waitingForPhysicalShutterFinish = true
                    appendLog(direction: "RX", summary: "偵測到眼鏡實體拍照中，等待快門完成...", rawHex: "")
                    physicalShutterFallbackTask?.cancel()
                    physicalShutterFallbackTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(nanoseconds: 8_000_000_000)
                        guard !Task.isCancelled, let self = self else { return }
                        self.waitingForPhysicalShutterFinish = false
                    }
                }
            } else if waitingForPhysicalShutterFinish {
                // Camera just transitioned back from isTakePhoto=1 to isTakePhoto=0 — now idle and ready for BLE 0x22!
                waitingForPhysicalShutterFinish = false
                physicalShutterFallbackTask?.cancel()
                physicalShutterFallbackTask = nil
                triggerPhysicalShutterIfAllowed(reason: "實體快門完成 0x45 (isTakePhoto→0)")
            }

        case .privateEvent53:
            appendLog(direction: "RX", summary: "私有事件 0x53", rawHex: rawHex)

        case .deviceInfo:
            appendLog(direction: "RX", summary: "裝置資訊 0x55", rawHex: rawHex)

        case .unknown(let cmd, _):
            let cmdHex = String(format: "0x%02X", cmd)
            appendLog(direction: "RX", summary: "未解碼事件 \(cmdHex)", rawHex: rawHex)
        }
    }

    private func completeReadyIfChannelsSubscribed() {
        guard isCmdNotifyReady, (!hasPhotoChannel || isPhotoNotifyReady) else { return }
        isConnected = true
        let photoTag = hasPhotoChannel ? "・含 AA15 直拍" : ""
        statusText = "BLE 已自動連線（\(connectedName ?? targetPrefix)\(photoTag)）"
        readyContinuation?.resume()
        readyContinuation = nil

        // Automatically query battery once after connecting so user never needs to tap "查電量".
        if battery == nil {
            try? writeCommand(BWBLECodec.batteryQueryCommand(), label: "自動查詢電量 0x17")
        }
    }
}

// MARK: - CoreBluetooth Delegates

extension GlassesBLEManager: CBCentralManagerDelegate, CBPeripheralDelegate {
    nonisolated func centralManager(
        _ central: CBCentralManager,
        willRestoreState dict: [String: Any]
    ) {
        let peripherals = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral]) ?? []
        Task { @MainActor in
            self.handleRestoredPeripherals(peripherals)
        }
    }

    nonisolated func centralManagerDidUpdateState(_ central: CBCentralManager) {
        Task { @MainActor in
            self.handleStateUpdate(central)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDiscover peripheral: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? peripheral.name ?? ""
        Task { @MainActor in
            self.handleDiscovered(central, device: peripheral, localName: localName)
        }
    }

    nonisolated func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        Task { @MainActor in
            self.handleConnected(peripheral)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didFailToConnect peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.peripheral = nil
            self.failReady(error ?? GlassesBLEError.notConnected)
        }
    }

    nonisolated func centralManager(
        _ central: CBCentralManager,
        didDisconnectPeripheral peripheral: CBPeripheral,
        error: Error?
    ) {
        Task { @MainActor in
            self.handleDisconnected(error)
        }
    }

    nonisolated func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        Task { @MainActor in
            if let error = error {
                self.failReady(error)
                return
            }
            guard let service = peripheral.services?.first(where: { $0.uuid == self.serviceUUID }) else {
                self.failReady(GlassesBLEError.characteristicsUnavailable)
                return
            }
            peripheral.discoverCharacteristics([self.writeUUID, self.notifyUUID, self.photoNotifyUUID], for: service)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didDiscoverCharacteristicsFor service: CBService,
        error: Error?
    ) {
        Task { @MainActor in
            if let error = error {
                self.failReady(error)
                return
            }
            guard let chars = service.characteristics,
                  let w = chars.first(where: { $0.uuid == self.writeUUID }),
                  let n = chars.first(where: { $0.uuid == self.notifyUUID }) else {
                self.failReady(GlassesBLEError.characteristicsUnavailable)
                return
            }
            self.writeChar = w
            self.isCmdNotifyReady = false
            self.isPhotoNotifyReady = false
            if let p = chars.first(where: { $0.uuid == self.photoNotifyUUID }) {
                self.photoNotifyChar = p
                self.hasPhotoChannel = true
                peripheral.setNotifyValue(true, for: p)
            } else {
                self.photoNotifyChar = nil
                self.hasPhotoChannel = false
            }
            peripheral.setNotifyValue(true, for: n)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            if characteristic.uuid == self.photoNotifyUUID {
                if error == nil, characteristic.isNotifying {
                    self.isPhotoNotifyReady = true
                } else {
                    // Don't block BLE connection if AA15 notification fails on a variant unit.
                    self.hasPhotoChannel = false
                }
                self.completeReadyIfChannelsSubscribed()
                return
            }

            guard characteristic.uuid == self.notifyUUID else { return }
            if let error = error {
                self.failReady(error)
                return
            }
            if characteristic.isNotifying {
                self.isCmdNotifyReady = true
                self.completeReadyIfChannelsSubscribed()
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let data = characteristic.value else { return }
        let uuid = characteristic.uuid
        Task { @MainActor in
            self.handleIncomingData(data, from: uuid)
        }
    }
}
