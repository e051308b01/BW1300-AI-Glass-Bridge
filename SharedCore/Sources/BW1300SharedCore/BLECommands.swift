import Foundation

public enum BW1300BLEConstants {
    public static let serviceUUID = "AA12"
    public static let writeUUID = "AA13"
    public static let notifyUUID = "AA14"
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

public enum BWBLEEvent: Equatable, Sendable {
    case battery(BWBatteryReading)
    case batteryPush(BWBatteryReading)
    case wifiWakeAck(accepted: Bool, rawPayload: Data)
    case wifiSSID(String)
    case wifiStatus45(apActive: Bool, rawPayload: Data)
    case privateEvent53(Data)
    case deviceInfo(Data)
    case unknown(command: UInt8, payload: Data)
}

public extension BWBLECodec {
    /// Verified 0x17 battery query packet: AB 55 00 03 17 00 17.
    static func batteryQueryCommand() -> Data {
        (try? makeCommand(0x17, payload: Data([0x00]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x17, 0x00, 0x17])
    }

    /// Verified 0x39 Wi-Fi AP wake packet: AB 55 00 03 39 30 69.
    static func wakeWiFiCommand() -> Data {
        (try? makeCommand(0x39, payload: Data([0x30]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x39, 0x30, 0x69])
    }

    /// Known 0x55 device info query packet: AB 55 00 03 55 00 55.
    static func deviceInfoCommand() -> Data {
        (try? makeCommand(0x55, payload: Data([0x00]))) ?? Data([0xAB, 0x55, 0x00, 0x03, 0x55, 0x00, 0x55])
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

        case 0x45:
            // Verified on hardware: 10-byte status where last byte 0x01 = AP active, 0x00 = AP inactive.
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

        default:
            return .unknown(command: frame.command, payload: frame.payload)
        }
    }
}
