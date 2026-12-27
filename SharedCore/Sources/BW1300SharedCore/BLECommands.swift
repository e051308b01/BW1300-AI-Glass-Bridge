import Foundation

public enum BW1300BLEConstants {
    public static let serviceUUID = "AA12"
    public static let writeUUID = "AA13"
    public static let notifyUUID = "AA14"
    public static let photoNotifyUUID = "AA15"
    public static let defaultDevicePrefix = "BW1300"
}

public struct BWBatteryReading: Codable, Equatable, Sendable {
    public let percent: Int
    public let isChargingCandidate: Bool
    public let rawPayload: Data

    public init(percent: Int, isChargingCandidate: Bool, rawPayload: Data) {
        self.percent = percent
        self.isChargingCandidate = isChargingCandidate
        self.rawPayload = rawPayload
    }
}

/// Decoded frame received on the BLE photo-transfer characteristic (`AA15`, SOF `0x52 0x58`).
public struct BWBLEPhotoFrame: Equatable, Sendable {
    public static let cmdPhotoStart: UInt8 = 0x97
    public static let cmdPhotoTrans: UInt8 = 0x98
    public static let cmdPhotoEnd: UInt8 = 0x99

    public let command: UInt8
    public let payload: Data

    public init(command: UInt8, payload: Data) {
        self.command = command
        self.payload = payload
    }
}

/// Decoded 10-byte `0x45` (`ACTION_SYNC`) spontaneous hardware state flags on E09/BW1300 glasses.
public struct BWActionSyncFlags: Equatable, Sendable {
    public let isTakePhoto: Bool
    public let isTakeAudio: Bool
    public let isTakeVideo: Bool
    public let isVolumeUp: Bool
    public let isVolumeDown: Bool
    public let isNod: Bool
    public let isShakeHand: Bool
    public let isPlayMusic: Bool
    public let isWear: Bool
    public let isImport: Bool

    public var activeLabels: [String] {
        var list: [String] = []
        if isTakePhoto { list.append("isTakePhoto") }
        if isTakeAudio { list.append("isTakeAudio") }
        if isTakeVideo { list.append("isTakeVideo") }
        if isVolumeUp { list.append("isVolumeUp") }
        if isVolumeDown { list.append("isVolumeDown") }
        if isNod { list.append("isNod") }
        if isShakeHand { list.append("isShakeHand") }
        if isPlayMusic { list.append("isPlayMusic") }
        if isWear { list.append("isWear") }
        if isImport { list.append("isImport") }
        return list
    }
}

public enum BWBLEEvent: Equatable, Sendable {
    case battery(BWBatteryReading)
    case batteryPush(BWBatteryReading)
    case takePhotoAck(Data)
    case thumbnailCount(Int, rawPayload: Data)
    case wakeWordStart(Data)
    case wifiWakeAck(accepted: Bool, rawPayload: Data)
    case liveWiFiAck(accepted: Bool, rawPayload: Data)
    case wifiSSID(String)
    case wifiStatus45(apActive: Bool, rawPayload: Data)
    case privateEvent53(Data)
    case deviceInfo(Data)
    case unknown(command: UInt8, payload: Data)
}

public extension BWBLECodec {
    /// Decodes the 10-byte `0x45` (`ACTION_SYNC`) payload into individual boolean flags.
    static func decodeActionSyncFlags(from payload: Data) -> BWActionSyncFlags {
        let b = [UInt8](payload)
        func flag(_ idx: Int) -> Bool { idx < b.count && b[idx] == 1 }
        return BWActionSyncFlags(
            isTakePhoto: flag(0),
            isTakeAudio: flag(1),
            isTakeVideo: flag(2),
            isVolumeUp: flag(3),
            isVolumeDown: flag(4),
            isNod: flag(5),
            isShakeHand: flag(6),
            isPlayMusic: flag(7),
            isWear: flag(8),
            isImport: flag(9)
        )
    }

    /// Verified 0x17 battery query packet: AB 55 00 03 17 00 17.
    static func batteryQueryCommand() -> Data {
        (try? makeCommand(0x17, payload: Data([0x00]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x17, 0x00, 0x17])
    }

    /// BLE direct photo capture (`0x22`): `0x31` = AI/high-quality BLE JPEG transfer over `AA15`,
    /// `0x30` = thumbnail mode. No Wi-Fi switch required!
    static func takePhotoBLECommand(highQuality: Bool = true) -> Data {
        let param: UInt8 = highQuality ? 0x31 : 0x30
        return (try? makeCommand(0x22, payload: Data([param])))
            ?? Data([0xAB, 0x55, 0x00, 0x03, 0x22, param, 0x22 &+ param])
    }

    /// Verified 0x39 Wi-Fi AP wake packet (bulk media sync): AB 55 00 03 39 30 69.
    static func wakeWiFiCommand() -> Data {
        (try? makeCommand(0x39, payload: Data([0x30]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x39, 0x30, 0x69])
    }

    /// Non-destructive 0x39 Wi-Fi AP stop packet: AB 55 00 03 39 00 39 (never deletes media).
    static func stopWiFiAPCommand() -> Data {
        (try? makeCommand(0x39, payload: Data([0x00]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x39, 0x00, 0x39])
    }

    /// E09/BW1300 live preview Wi-Fi trigger (`0x67`, AP mode `0x30`): AB 55 00 03 67 30 97.
    static func startLiveWiFiCommand() -> Data {
        (try? makeCommand(0x67, payload: Data([0x30]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x67, 0x30, 0x97])
    }

    /// E09/BW1300 live preview Wi-Fi stop (`0x67`, stop `0x00`): AB 55 00 03 67 00 67.
    static func stopLiveWiFiCommand() -> Data {
        (try? makeCommand(0x67, payload: Data([0x00]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x67, 0x00, 0x67])
    }

    /// Known 0x55 device info query packet: AB 55 00 03 55 00 55.
    static func deviceInfoCommand() -> Data {
        (try? makeCommand(0x55, payload: Data([0x00]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x55, 0x00, 0x55])
    }

    /// Decodes a photo-transfer frame on `AA15`: `[0x52, 0x58][len:2][cmd:1][payload:n][crc:1][0x58, 0x52]`.
    static func decodePhotoFrame(_ data: Data) -> BWBLEPhotoFrame? {
        guard data.count >= 8 else { return nil }
        let bytes = [UInt8](data)
        guard bytes[0] == 0x52, bytes[1] == 0x58 else { return nil }
        let cmd = bytes[4]
        let crcIndex = bytes.count - 3
        guard crcIndex >= 5 else { return nil }
        return BWBLEPhotoFrame(command: cmd, payload: Data(bytes[5..<crcIndex]))
    }

    /// Repairs duplicate resent chunks occasionally emitted by E09/BW1300 BLE firmware and trims trailing zero padding.
    static func repairBLEPhotoData(
        chunks: [(offset: Int, bytes: [UInt8])],
        rawBuffer: Data,
        expectedSize: Int?
    ) -> Data {
        var result = rawBuffer
        if let expected = expectedSize, rawBuffer.count > expected, !chunks.isEmpty {
            var deduplicated = Data()
            var previous: [UInt8]? = nil
            for chunk in chunks {
                if let prev = previous, prev == chunk.bytes {
                    continue
                }
                deduplicated.append(contentsOf: chunk.bytes)
                previous = chunk.bytes
            }
            if deduplicated.count == expected || (deduplicated.count < rawBuffer.count && deduplicated.count >= expected) {
                result = deduplicated
            }
        }
        // Trim any trailing zero-filled padding after JPEG EOI (0xFF 0xD9).
        let arr = [UInt8](result)
        if arr.count >= 4, arr.last == 0x00 {
            var idx = arr.count - 1
            while idx >= 2 && arr[idx] == 0x00 {
                idx -= 1
            }
            if idx >= 1, arr[idx - 1] == 0xFF, arr[idx] == 0xD9 {
                return Data(arr[0...idx])
            }
        }
        return result
    }

    /// Decode a verified incoming BWBLEFrame into a typed high-level event.
    static func parseEvent(from frame: BWBLEFrame) -> BWBLEEvent {
        let bytes = [UInt8](frame.payload)
        switch frame.command {
        case 0x17:
            if bytes.count == 3 {
                let tens = Int(bytes[0] & 0x0F)
                let ones = Int(bytes[1] & 0x0F)
                let percent = tens * 10 + ones
                if ones <= 9, percent <= 100, bytes[2] <= 1 {
                    return .battery(
                        BWBatteryReading(
                            percent: percent,
                            isChargingCandidate: bytes[2] == 1,
                            rawPayload: frame.payload
                        )
                    )
                }
            }
            return .unknown(command: frame.command, payload: frame.payload)

        case 0x22:
            return .takePhotoAck(frame.payload)

        case 0x25:
            let ssid = String(bytes: bytes, encoding: .utf8)?
                .trimmingCharacters(in: .controlCharacters.union(.whitespacesAndNewlines)) ?? ""
            return ssid.isEmpty
                ? .unknown(command: frame.command, payload: frame.payload)
                : .wifiSSID(ssid)

        case 0x39:
            // Verified on hardware: 0x01 = Wi-Fi wake accepted; 0x00 = refused (low battery / charging).
            let accepted = bytes.first == 0x01
            return .wifiWakeAck(accepted: accepted, rawPayload: frame.payload)

        case 0x42:
            // Pushed whenever a new photo/video/audio is saved on the glasses (`APP_RECEIVE_THUMBNAIL_COUNT`).
            let count: Int
            if bytes.count >= 2 {
                count = (Int(bytes[0]) << 8) | Int(bytes[1])
            } else if let first = bytes.first {
                count = Int(first)
            } else {
                count = 0
            }
            return .thumbnailCount(count, rawPayload: frame.payload)

        case 0x45:
            // Verified on hardware: 10-byte ACTION_SYNC where byte 0 = isTakePhoto and byte 9 = isImport (Wi-Fi AP active).
            let active = bytes.last == 0x01
            return .wifiStatus45(apActive: active, rawPayload: frame.payload)

        case 0x53:
            // Verified on hardware: [chargingFlag (0/1), batteryPercent (UInt8 0..100)]
            if bytes.count == 2, bytes[0] <= 1, bytes[1] <= 100 {
                return .batteryPush(
                    BWBatteryReading(
                        percent: Int(bytes[1]),
                        isChargingCandidate: bytes[0] == 1,
                        rawPayload: frame.payload
                    )
                )
            }
            return .privateEvent53(frame.payload)

        case 0x55:
            return .deviceInfo(frame.payload)

        case 0x67:
            let accepted = bytes.first != 0x00
            return .liveWiFiAck(accepted: accepted, rawPayload: frame.payload)

        case 0x97:
            return .wakeWordStart(frame.payload)

        default:
            return .unknown(command: frame.command, payload: frame.payload)
        }
    }
}
