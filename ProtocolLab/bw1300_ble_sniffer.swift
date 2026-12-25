// BW1300 Protocol Lab — Passive BLE GATT Inventory & Live Event Sniffer (macOS)
//
// Compile on macOS:
//   xcrun swiftc -swift-version 5 ProtocolLab/bw1300_ble_sniffer.swift \
//     -framework Foundation -framework CoreBluetooth \
//     -o ProtocolLab/.build/bw1300_ble_sniffer
//
// Safety:
// - Strictly passive by default (zero GATT writes; read-only discovery + notify subscribe).
// - Never performs blind command fuzzing.
// - Writes structured JSONL logs for offline protocol analysis.

import Foundation
import CoreBluetooth
import Darwin

// MARK: - Helpers

func hexString(_ data: Data) -> String {
    data.map { String(format: "%02X", $0) }.joined(separator: " ")
}

func asciiPreview(_ data: Data) -> String {
    let bytes = [UInt8](data)
    let printable = bytes.map { b -> Character in
        if b >= 0x20 && b <= 0x7E {
            return Character(UnicodeScalar(b))
        }
        return "."
    }
    return String(printable)
}

func utcTimestamp() -> String {
    let f = ISO8601DateFormatter()
    f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
    return f.string(from: Date())
}

func propertiesList(_ props: CBCharacteristicProperties) -> [String] {
    var out: [String] = []
    if props.contains(.broadcast) { out.append("broadcast") }
    if props.contains(.read) { out.append("read") }
    if props.contains(.writeWithoutResponse) { out.append("writeWithoutResponse") }
    if props.contains(.write) { out.append("write") }
    if props.contains(.notify) { out.append("notify") }
    if props.contains(.indicate) { out.append("indicate") }
    if props.contains(.authenticatedSignedWrites) { out.append("signedWrite") }
    if props.contains(.extendedProperties) { out.append("extended") }
    return out
}

// MARK: - BW1300 Frame Codec (mirrors SharedCore/BLECodec.swift)

struct DecodedBW1300Frame {
    let direction: String
    let command: UInt8
    let payload: Data
    let checksumValid: Bool
    let lengthValid: Bool
    let note: String
}

func makeBW1300Command(_ command: UInt8, payload: [UInt8]) -> Data {
    let length = UInt16(payload.count + 2)
    var bytes: [UInt8] = [
        0xAB, 0x55,
        UInt8((length >> 8) & 0xFF),
        UInt8(length & 0xFF),
        command
    ]
    bytes.append(contentsOf: payload)
    let checksum = payload.reduce(command) { $0 &+ $1 }
    bytes.append(checksum)
    return Data(bytes)
}

func decodeBW1300Frame(_ data: Data) -> DecodedBW1300Frame? {
    let bytes = [UInt8](data)
    guard bytes.count >= 6 else { return nil }
    let isIncoming = (bytes[0] == 0xAC && bytes[1] == 0x55)
    let isOutgoing = (bytes[0] == 0xAB && bytes[1] == 0x55)
    guard isIncoming || isOutgoing else { return nil }

    let encodedLen = (Int(bytes[2]) << 8) | Int(bytes[3])
    let command = bytes[4]
    let payloadBytes = Array(bytes[5..<(bytes.count - 1)])
    let expectedChecksum = payloadBytes.reduce(command) { $0 &+ $1 }
    let checksumValid = (bytes[bytes.count - 1] == expectedChecksum)
    let lengthValid = (encodedLen == payloadBytes.count + 2)

    var note = "unknown_cmd"
    switch command {
    case 0x17:
        if payloadBytes.count == 3 {
            let tens = Int(payloadBytes[0] & 0x0F)
            let ones = Int(payloadBytes[1] & 0x0F)
            let pct = tens * 10 + ones
            note = "battery=\(pct)% charging_flag=0x\(String(format: "%02X", payloadBytes[2]))"
        } else {
            note = "battery_cmd"
        }
    case 0x25:
        let s = String(bytes: payloadBytes, encoding: .utf8)?
            .trimmingCharacters(in: .controlCharacters) ?? ""
        note = "wifi_ssid=\(s)"
    case 0x39:
        note = "wifi_ap_control"
    case 0x53:
        note = "private_event_0x53"
    case 0x55:
        let s = String(bytes: payloadBytes, encoding: .utf8)?
            .trimmingCharacters(in: .controlCharacters) ?? ""
        note = s.isEmpty ? "device_info_0x55" : "device_info_0x55(\(s))"
    default:
        if !payloadBytes.isEmpty,
           let utf8 = String(bytes: payloadBytes, encoding: .utf8),
           utf8.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value <= 0x7E }) {
            note = "ascii=\"\(utf8)\""
        }
    }

    return DecodedBW1300Frame(
        direction: isIncoming ? "glasses->host" : "host->glasses",
        command: command,
        payload: Data(payloadBytes),
        checksumValid: checksumValid,
        lengthValid: lengthValid,
        note: note
    )
}

// MARK: - JSONL Logger

final class JSONLLogger {
    let path: String
    private let queue = DispatchQueue(label: "bw1300.sniffer.logger")
    private var fileHandle: FileHandle?

    init(path: String) {
        self.path = path
        let url = URL(fileURLWithPath: path)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: path) {
            FileManager.default.createFile(atPath: path, contents: nil)
        }
        self.fileHandle = try? FileHandle(forWritingTo: url)
        self.fileHandle?.seekToEndOfFile()
    }

    func log(event: String, fields: [String: Any] = [:], printLine: String? = nil) {
        queue.async { [weak self] in
            guard let self = self else { return }
            var record = fields
            record["ts"] = utcTimestamp()
            record["event"] = event
            if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]),
               var line = String(data: data, encoding: .utf8) {
                line += "\n"
                if let bytes = line.data(using: .utf8) {
                    self.fileHandle?.write(bytes)
                }
            }
            if let text = printLine {
                print(text)
                fflush(stdout)
            }
        }
    }

    func close() {
        queue.sync {
            try? fileHandle?.synchronize()
            try? fileHandle?.close()
            fileHandle = nil
        }
    }
}

// MARK: - Sniffer

struct SnifferConfig {
    var targetPrefix: String = "BW1300"
    var scanOnly: Bool = false
    var showAll: Bool = false
    var logPath: String
}

final class BW1300BLESniffer: NSObject, CBCentralManagerDelegate, CBPeripheralDelegate {
    private let config: SnifferConfig
    private let logger: JSONLLogger
    private var central: CBCentralManager?
    private var peripheral: CBPeripheral?
    private var aa13WriteChar: CBCharacteristic?
    private var discoveredGATT: [(service: String, char: String, props: [String])] = []
    private var seenScanIDs: Set<UUID> = []
    private var shuttingDown = false

    private let aa12UUID = CBUUID(string: "AA12")
    private let aa13UUID = CBUUID(string: "AA13")

    init(config: SnifferConfig, logger: JSONLLogger) {
        self.config = config
        self.logger = logger
        super.init()
    }

    func start() {
        logger.log(
            event: "session_start",
            fields: [
                "target_prefix": config.targetPrefix,
                "scan_only": config.scanOnly,
                "mode": "passive_default"
            ],
            printLine: "=== BW1300 BLE Passive Sniffer ===\nLog file: \(logger.path)\nTarget prefix: \(config.targetPrefix) (passive mode; zero writes unless requested)"
        )
        central = CBCentralManager(delegate: self, queue: .main)
    }

    func shutdown() {
        guard !shuttingDown else { return }
        shuttingDown = true
        central?.stopScan()
        if let p = peripheral {
            central?.cancelPeripheralConnection(p)
        }
        logger.log(
            event: "session_end",
            printLine: "\n[EXIT] Disconnected cleanly. Log saved to: \(logger.path)"
        )
        logger.close()
        exit(0)
    }

    func recordAnnotation(_ text: String) {
        logger.log(
            event: "user_annotation",
            fields: ["label": text],
            printLine: ">>> [MARK \(utcTimestamp())] \(text)"
        )
    }

    func printGATTTable() {
        print("\n--- Discovered GATT Table (\(discoveredGATT.count) characteristics) ---")
        for row in discoveredGATT {
            print("  Service \(row.service) -> Char \(row.char) [\(row.props.joined(separator: ", "))]")
        }
        print("--------------------------------------------------------\n")
        fflush(stdout)
    }

    func sendFramedCommand(cmd: UInt8, payload: [UInt8]) {
        guard let p = peripheral, p.state == .connected else {
            print("[WARN] Not connected to glasses.")
            fflush(stdout)
            return
        }
        guard let writeChar = aa13WriteChar else {
            print("[WARN] Characteristic AA13 not discovered yet.")
            fflush(stdout)
            return
        }
        let packet = makeBW1300Command(cmd, payload: payload)
        let writeType: CBCharacteristicWriteType =
            writeChar.properties.contains(.write) ? .withResponse : .withoutResponse
        logger.log(
            event: "ble_tx",
            fields: [
                "char": writeChar.uuid.uuidString,
                "cmd_hex": String(format: "0x%02X", cmd),
                "payload_hex": hexString(Data(payload)),
                "raw_hex": hexString(packet)
            ],
            printLine: "[TX AA13] cmd=0x\(String(format: "%02X", cmd)) raw=\(hexString(packet))"
        )
        p.writeValue(packet, for: writeChar, type: writeType)
    }

    // MARK: CBCentralManagerDelegate

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        let stateName: String
        switch central.state {
        case .poweredOn: stateName = "poweredOn"
        case .poweredOff: stateName = "poweredOff"
        case .unauthorized: stateName = "unauthorized"
        case .unsupported: stateName = "unsupported"
        case .resetting: stateName = "resetting"
        default: stateName = "unknown"
        }
        logger.log(
            event: "bt_state",
            fields: ["state": stateName],
            printLine: "[BT] State: \(stateName)"
        )

        guard central.state == .poweredOn else {
            if central.state == .unauthorized {
                print("[ERROR] Bluetooth permission denied for Terminal/app. Check System Settings -> Privacy & Security -> Bluetooth.")
                fflush(stdout)
            }
            return
        }

        if !config.scanOnly {
            let connected = central.retrieveConnectedPeripherals(withServices: [aa12UUID])
            if let existing = connected.first(where: {
                ($0.name ?? "").lowercased().contains(config.targetPrefix.lowercased())
            }) {
                peripheral = existing
                logger.log(
                    event: "ble_retrieved_connected",
                    fields: ["name": existing.name ?? "", "id": existing.identifier.uuidString],
                    printLine: "[BT] Found already-connected peripheral: \(existing.name ?? "(unnamed)"). Connecting..."
                )
                central.connect(existing, options: nil)
                return
            }
        }

        logger.log(
            event: "ble_scan_start",
            printLine: "[BT] Scanning for BLE devices..."
        )
        central.scanForPeripherals(
            withServices: nil,
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false]
        )
    }

    func centralManager(
        _ central: CBCentralManager,
        didDiscover device: CBPeripheral,
        advertisementData: [String: Any],
        rssi RSSI: NSNumber
    ) {
        let localName = (advertisementData[CBAdvertisementDataLocalNameKey] as? String)
            ?? device.name ?? ""
        let matched = localName.lowercased().contains(config.targetPrefix.lowercased())

        if config.scanOnly {
            guard matched || (config.showAll && !localName.isEmpty) else { return }
            if seenScanIDs.insert(device.identifier).inserted {
                let svcUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
                    .map { $0.uuidString } ?? []
                let mfgHex = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)
                    .map(hexString) ?? ""
                logger.log(
                    event: "ble_scan_hit",
                    fields: [
                        "name": localName,
                        "id": device.identifier.uuidString,
                        "rssi": RSSI.intValue,
                        "services": svcUUIDs,
                        "mfg_hex": mfgHex
                    ],
                    printLine: "[SCAN] name=\"\(localName)\" rssi=\(RSSI) services=\(svcUUIDs) mfg=\(mfgHex)"
                )
            }
            return
        }

        guard matched, peripheral == nil else { return }

        let svcUUIDs = (advertisementData[CBAdvertisementDataServiceUUIDsKey] as? [CBUUID])?
            .map { $0.uuidString } ?? []
        let mfgHex = (advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data)
            .map(hexString) ?? ""

        logger.log(
            event: "ble_discovered_target",
            fields: [
                "name": localName,
                "id": device.identifier.uuidString,
                "rssi": RSSI.intValue,
                "adv_services": svcUUIDs,
                "adv_mfg_hex": mfgHex
            ],
            printLine: "[BT] Discovered target: \(localName) (RSSI=\(RSSI), advServices=\(svcUUIDs), mfg=\(mfgHex))"
        )

        peripheral = device
        central.stopScan()
        central.connect(device, options: nil)
    }

    func centralManager(_ central: CBCentralManager, didConnect device: CBPeripheral) {
        discoveredGATT.removeAll()
        aa13WriteChar = nil
        device.delegate = self
        logger.log(
            event: "ble_connected",
            fields: ["name": device.name ?? "", "id": device.identifier.uuidString],
            printLine: "[BT] Connected to \(device.name ?? device.identifier.uuidString). Discovering ALL services..."
        )
        device.discoverServices(nil)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect device: CBPeripheral, error: Error?) {
        logger.log(
            event: "ble_connect_failed",
            fields: ["error": error?.localizedDescription ?? "unknown"],
            printLine: "[ERROR] Failed to connect: \(error?.localizedDescription ?? "unknown")"
        )
        peripheral = nil
        scheduleRescan()
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral device: CBPeripheral, error: Error?) {
        logger.log(
            event: "ble_disconnected",
            fields: ["error": error?.localizedDescription ?? "none"],
            printLine: "[BT] Disconnected (error=\(error?.localizedDescription ?? "none"))."
        )
        peripheral = nil
        aa13WriteChar = nil
        if !shuttingDown {
            scheduleRescan()
        }
    }

    private func scheduleRescan() {
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) { [weak self] in
            guard let self = self, !self.shuttingDown,
                  let c = self.central, c.state == .poweredOn,
                  self.peripheral == nil else { return }
            print("[BT] Re-scanning for \(self.config.targetPrefix)...")
            fflush(stdout)
            c.scanForPeripherals(withServices: nil, options: nil)
        }
    }

    // MARK: CBPeripheralDelegate

    func peripheral(_ device: CBPeripheral, didDiscoverServices error: Error?) {
        if let error = error {
            logger.log(
                event: "gatt_service_error",
                fields: ["error": error.localizedDescription],
                printLine: "[ERROR] Service discovery: \(error.localizedDescription)"
            )
            return
        }
        let services = device.services ?? []
        logger.log(
            event: "gatt_services",
            fields: ["services": services.map { $0.uuid.uuidString }],
            printLine: "[GATT] Found \(services.count) services: \(services.map { $0.uuid.uuidString }.joined(separator: ", "))"
        )
        for svc in services {
            device.discoverCharacteristics(nil, for: svc)
        }
    }

    func peripheral(_ device: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        if let error = error {
            logger.log(
                event: "gatt_char_error",
                fields: ["service": service.uuid.uuidString, "error": error.localizedDescription],
                printLine: "[ERROR] Characteristics for \(service.uuid.uuidString): \(error.localizedDescription)"
            )
            return
        }
        let chars = service.characteristics ?? []
        for ch in chars {
            let props = propertiesList(ch.properties)
            discoveredGATT.append((service: service.uuid.uuidString, char: ch.uuid.uuidString, props: props))
            logger.log(
                event: "gatt_char",
                fields: [
                    "service": service.uuid.uuidString,
                    "char": ch.uuid.uuidString,
                    "properties": props
                ],
                printLine: "  [CHAR] \(service.uuid.uuidString) / \(ch.uuid.uuidString)  props=[\(props.joined(separator: ", "))]"
            )

            if service.uuid == aa12UUID && ch.uuid == aa13UUID {
                aa13WriteChar = ch
            }
            if ch.properties.contains(.read) {
                device.readValue(for: ch)
            }
            if ch.properties.contains(.notify) || ch.properties.contains(.indicate) {
                device.setNotifyValue(true, for: ch)
            }
        }
    }

    func peripheral(_ device: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        let svc = characteristic.service?.uuid.uuidString ?? "?"
        logger.log(
            event: "gatt_notify_state",
            fields: [
                "service": svc,
                "char": characteristic.uuid.uuidString,
                "is_notifying": characteristic.isNotifying,
                "error": error?.localizedDescription ?? ""
            ],
            printLine: "  [SUB]  \(svc) / \(characteristic.uuid.uuidString) notifying=\(characteristic.isNotifying)" +
                (error != nil ? " error=\(error!.localizedDescription)" : "")
        )
    }

    func peripheral(_ device: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        let svc = characteristic.service?.uuid.uuidString ?? "?"
        if let error = error {
            logger.log(
                event: "ble_rx_error",
                fields: ["service": svc, "char": characteristic.uuid.uuidString, "error": error.localizedDescription],
                printLine: "[RX ERR] \(svc)/\(characteristic.uuid.uuidString): \(error.localizedDescription)"
            )
            return
        }
        guard let data = characteristic.value else { return }
        let hex = hexString(data)
        let ascii = asciiPreview(data)

        var fields: [String: Any] = [
            "service": svc,
            "char": characteristic.uuid.uuidString,
            "len": data.count,
            "raw_hex": hex,
            "ascii": ascii
        ]

        var summary = "[RX \(svc)/\(characteristic.uuid.uuidString)] len=\(data.count) hex=\(hex)"
        if let frame = decodeBW1300Frame(data) {
            fields["bw1300_dir"] = frame.direction
            fields["bw1300_cmd"] = String(format: "0x%02X", frame.command)
            fields["bw1300_payload_hex"] = hexString(frame.payload)
            fields["bw1300_len_ok"] = frame.lengthValid
            fields["bw1300_checksum_ok"] = frame.checksumValid
            fields["bw1300_note"] = frame.note
            summary += " | FRAME cmd=0x\(String(format: "%02X", frame.command)) payload=[\(hexString(frame.payload))] ok=\(frame.lengthValid && frame.checksumValid) (\(frame.note))"
        } else if !ascii.trimmingCharacters(in: CharacterSet(charactersIn: ".")).isEmpty {
            summary += " | ascii=\"\(ascii)\""
        }

        logger.log(event: "ble_rx", fields: fields, printLine: summary)
    }

    func peripheral(_ device: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        logger.log(
            event: "ble_tx_ack",
            fields: [
                "char": characteristic.uuid.uuidString,
                "error": error?.localizedDescription ?? ""
            ],
            printLine: "[TX ACK \(characteristic.uuid.uuidString)] \(error == nil ? "OK" : "ERROR: \(error!.localizedDescription)")"
        )
    }
}

// MARK: - CLI Argument Parsing & Main Loop

func parseHexByte(_ token: String) -> UInt8? {
    let cleaned = token.lowercased().hasPrefix("0x") ? String(token.dropFirst(2)) : token
    guard cleaned.count <= 2 else { return nil }
    return UInt8(cleaned, radix: 16)
}

func printHelp() {
    print("""
    Interactive commands (type at any time + Enter):
      <any label>          Write a timestamped annotation (e.g., photo_btn, ai_btn, video_start)
      :gatt                Print discovered GATT services/characteristics
      :query 17            Send verified read-only battery query (0x17)
      :query 55            Send known device info query (0x55)
      :send <cmd> [p...]   Send one framed 0xAB 0x55 command to AA13 (hex bytes, e.g. :send 17 00)
      :help                Show this help
      :quit                Disconnect cleanly and exit
    """)
    fflush(stdout)
}

let args = CommandLine.arguments
if args.contains("--help") || args.contains("-h") {
    print("""
    Usage: bw1300_ble_sniffer [--target PREFIX] [--scan-only] [--all] [--log PATH]
      --target PREFIX   Device name substring to match (default: BW1300)
      --scan-only       List nearby BLE devices without connecting
      --all             With --scan-only, include all named BLE devices
      --log PATH        Output JSONL log file path
    """)
    exit(0)
}

var targetPrefix = "BW1300"
var scanOnly = false
var showAll = false
let tsFormatter = DateFormatter()
tsFormatter.dateFormat = "yyyyMMdd_HHmmss"
var logPath = "ProtocolLab/logs/ble_\(tsFormatter.string(from: Date())).jsonl"

var i = 1
while i < args.count {
    switch args[i] {
    case "--target":
        if i + 1 < args.count { targetPrefix = args[i + 1]; i += 1 }
    case "--scan-only":
        scanOnly = true
    case "--all":
        showAll = true
    case "--log":
        if i + 1 < args.count { logPath = args[i + 1]; i += 1 }
    default:
        break
    }
    i += 1
}

let logger = JSONLLogger(path: logPath)
let config = SnifferConfig(
    targetPrefix: targetPrefix,
    scanOnly: scanOnly,
    showAll: showAll,
    logPath: logPath
)
let sniffer = BW1300BLESniffer(config: config, logger: logger)

signal(SIGINT, SIG_IGN)
let sigintSource = DispatchSource.makeSignalSource(signal: SIGINT, queue: .main)
sigintSource.setEventHandler {
    sniffer.shutdown()
}
sigintSource.resume()

if !scanOnly {
    printHelp()
    DispatchQueue.global(qos: .userInitiated).async {
        while let rawLine = readLine() {
            let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty { continue }
            DispatchQueue.main.async {
                if line == ":quit" || line == ":q" {
                    sniffer.shutdown()
                } else if line == ":help" {
                    printHelp()
                } else if line == ":gatt" {
                    sniffer.printGATTTable()
                } else if line == ":query 17" {
                    sniffer.sendFramedCommand(cmd: 0x17, payload: [0x00])
                } else if line == ":query 55" {
                    sniffer.sendFramedCommand(cmd: 0x55, payload: [0x00])
                } else if line.hasPrefix(":send ") {
                    let parts = line.dropFirst(6).split(separator: " ").map(String.init)
                    guard let first = parts.first, let cmd = parseHexByte(first) else {
                        print("[WARN] Invalid command hex. Example: :send 17 00")
                        fflush(stdout)
                        return
                    }
                    var payload: [UInt8] = []
                    for token in parts.dropFirst() {
                        guard let b = parseHexByte(token) else {
                            print("[WARN] Invalid payload hex byte: \(token)")
                            fflush(stdout)
                            return
                        }
                        payload.append(b)
                    }
                    if payload.isEmpty { payload = [0x00] }
                    sniffer.sendFramedCommand(cmd: cmd, payload: payload)
                } else {
                    sniffer.recordAnnotation(line)
                }
            }
        }
    }
}

sniffer.start()
RunLoop.main.run()
