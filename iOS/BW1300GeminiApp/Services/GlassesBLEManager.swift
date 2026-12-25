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
        case .timeout(let step):
            return "BLE 等待逾時：\(step)"
        }
    }
}

/// Manages CoreBluetooth communication with BW1300 glasses on iOS (AA12/AA13/AA14).
@MainActor
final class GlassesBLEManager: NSObject, ObservableObject {
    @Published var isConnected = false
    @Published var isScanning = false
    @Published var isGlassesWiFiActive = false
    @Published var connectedName: String?
    @Published var statusText = "尚未連線"
    @Published var battery: BWBatteryReading?
    @Published var discoveredSSID: String?
    @Published var eventLog: [BLELogEntry] = []

    private let serviceUUID = CBUUID(string: BW1300BLEConstants.serviceUUID)
    private let writeUUID = CBUUID(string: BW1300BLEConstants.writeUUID)
    private let notifyUUID = CBUUID(string: BW1300BLEConstants.notifyUUID)

    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var writeChar: CBCharacteristic?
    private var targetPrefix = BW1300BLEConstants.defaultDevicePrefix
    private var pendingFallbackSSID = "DH-wI-b294"

    private var readyContinuation: CheckedContinuation<Void, Error>?
    private var ssidContinuation: CheckedContinuation<String, Error>?

    override init() {
        super.init()
    }

    func connectIfNeeded(devicePrefix: String) async throws {
        self.targetPrefix = devicePrefix.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? BW1300BLEConstants.defaultDevicePrefix
            : devicePrefix.trimmingCharacters(in: .whitespacesAndNewlines)

        if isConnected, peripheral?.state == .connected, writeChar != nil {
            return
        }

        statusText = "正在搜尋 \(self.targetPrefix)..."
        isScanning = true

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            self.readyContinuation?.resume(throwing: GlassesBLEError.timeout("被新的連線請求取代"))
            self.readyContinuation = cont

            if let c = self.central {
                self.startDiscovery(on: c)
            } else {
                self.central = CBCentralManager(delegate: self, queue: nil)
            }

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 20_000_000_000)
                guard let self = self, self.readyContinuation != nil else { return }
                self.isScanning = false
                self.central?.stopScan()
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

    /// Sends BLE 0x39 to wake the glasses Wi-Fi AP.
    /// Resolves immediately on 0x25 SSID, or after 1.5s once 0x39 ACK=0x01 / 0x45 AP=active is received,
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

            do {
                try self.writeCommand(BWBLECodec.wakeWiFiCommand(), label: "喚醒 Wi-Fi AP 0x39")
            } catch {
                self.ssidContinuation?.resume(throwing: error)
                self.ssidContinuation = nil
                return
            }

            Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 10_000_000_000)
                guard let self = self, let pending = self.ssidContinuation else { return }
                self.ssidContinuation = nil
                self.statusText = "眼鏡 Wi-Fi 熱點應已開啟：\(self.pendingFallbackSSID)"
                pending.resume(returning: self.pendingFallbackSSID)
            }
        }
    }

    func disconnect() {
        isScanning = false
        central?.stopScan()
        if let p = peripheral {
            central?.cancelPeripheralConnection(p)
        }
        peripheral = nil
        writeChar = nil
        isConnected = false
        connectedName = nil
        statusText = "未連線"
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
            let existing = manager.retrieveConnectedPeripherals(withServices: [serviceUUID])
            if let match = existing.first(where: {
                ($0.name ?? "").lowercased().contains(targetPrefix.lowercased())
            }) {
                peripheral = match
                isScanning = false
                statusText = "已連線 \(match.name ?? "")"
                manager.connect(match, options: nil)
                return
            }
            isScanning = true
            statusText = "正在掃描 \(targetPrefix)..."
            manager.scanForPeripherals(withServices: nil, options: nil)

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
        isScanning = false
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
        if readyContinuation != nil {
            startDiscovery(on: manager)
        }
    }

    private func handleDiscovered(_ manager: CBCentralManager, device: CBPeripheral, localName: String) {
        guard peripheral == nil else { return }
        guard localName.lowercased().contains(targetPrefix.lowercased()) else { return }
        peripheral = device
        isScanning = false
        manager.stopScan()
        statusText = "正在連線 \(localName)..."
        manager.connect(device, options: nil)
    }

    private func handleConnected(_ device: CBPeripheral) {
        connectedName = device.name ?? targetPrefix
        statusText = "已連線，初始化通道..."
        device.delegate = self
        device.discoverServices([serviceUUID])
    }

    private func handleDisconnected(_ error: Error?) {
        isConnected = false
        isGlassesWiFiActive = false
        writeChar = nil
        peripheral = nil
        statusText = "已離線（點擊同步時將自動重連）"
        if let pending = readyContinuation {
            readyContinuation = nil
            pending.resume(throwing: error ?? GlassesBLEError.notConnected)
        }
    }

    private func handleIncomingData(_ data: Data) {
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

        case .wifiWakeAck(let accepted, _):
            if accepted {
                isGlassesWiFiActive = true
                statusText = "眼鏡 Wi-Fi 已啟動（\(pendingFallbackSSID)）"
                appendLog(direction: "RX", summary: "Wi-Fi 喚醒成功 0x39 (0x01)", rawHex: rawHex)
                // Give 0x25 1.2s to report a custom SSID; otherwise return immediately!
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 1_200_000_000)
                    guard let self = self, let pending = self.ssidContinuation else { return }
                    self.ssidContinuation = nil
                    pending.resume(returning: self.pendingFallbackSSID)
                }
            } else {
                isGlassesWiFiActive = false
                statusText = "眼鏡拒絕開啟 Wi-Fi（請確認電量 > 15% 且未充電）"
                appendLog(direction: "RX", summary: "Wi-Fi 喚醒被拒 0x39 (0x00)", rawHex: rawHex)
                if let pending = ssidContinuation {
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

        case .wifiStatus45(let apActive, _):
            isGlassesWiFiActive = apActive
            if apActive {
                statusText = "眼鏡 Wi-Fi 熱點運作中（\(discoveredSSID ?? pendingFallbackSSID)）"
                appendLog(direction: "RX", summary: "Wi-Fi 狀態 0x45：熱點開啟 (0x01)", rawHex: rawHex)
            } else {
                appendLog(direction: "RX", summary: "Wi-Fi 狀態 0x45：熱點關閉 (0x00)", rawHex: rawHex)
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
}

// MARK: - CoreBluetooth Delegates

extension GlassesBLEManager: CBCentralManagerDelegate, CBPeripheralDelegate {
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
            peripheral.discoverCharacteristics([self.writeUUID, self.notifyUUID], for: service)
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
            peripheral.setNotifyValue(true, for: n)
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateNotificationStateFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        Task { @MainActor in
            guard characteristic.uuid == self.notifyUUID else { return }
            if let error = error {
                self.failReady(error)
                return
            }
            if characteristic.isNotifying {
                self.isConnected = true
                self.statusText = "BLE 已就緒（\(self.connectedName ?? self.targetPrefix)）"
                self.readyContinuation?.resume()
                self.readyContinuation = nil
            }
        }
    }

    nonisolated func peripheral(
        _ peripheral: CBPeripheral,
        didUpdateValueFor characteristic: CBCharacteristic,
        error: Error?
    ) {
        guard error == nil, let data = characteristic.value else { return }
        Task { @MainActor in
            self.handleIncomingData(data)
        }
    }
}
