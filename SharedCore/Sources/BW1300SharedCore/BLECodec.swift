import Foundation

public enum BWBLEError: Error, Equatable {
    case payloadTooLarge
    case frameTooShort
    case invalidHeader
    case lengthMismatch
    case checksumMismatch
}

public struct BWBLEFrame: Equatable {
    public let isIncoming: Bool
    public let command: UInt8
    public let payload: Data
}

public enum BWBLECodec {
    // Outgoing E09/BW1300-compatible packet format observed in existing SDK.
    public static func makeCommand(_ command: UInt8,
                                   payload: Data = Data([0])) throws -> Data {
        guard payload.count <= Int(UInt16.max) - 2 else {
            throw BWBLEError.payloadTooLarge
        }
        let length = UInt16(payload.count + 2)
        var bytes: [UInt8] = [
            0xAB, 0x55,
            UInt8((length >> 8) & 0xff), UInt8(length & 0xff),
            command
        ]
        bytes.append(contentsOf: payload)
        let checksum = payload.reduce(command) { $0 &+ $1 }
        bytes.append(checksum)
        return Data(bytes)
    }

    public static func decode(_ data: Data) throws -> BWBLEFrame {
        let bytes = [UInt8](data)
        guard bytes.count >= 6 else { throw BWBLEError.frameTooShort }
        let header: [UInt8] = Array(bytes[0...1])
        guard header == [0xAC, 0x55] || header == [0xAB, 0x55] else {
            throw BWBLEError.invalidHeader
        }
        let encoded = (Int(bytes[2]) << 8) | Int(bytes[3])
        let count = bytes.count - 6
        guard encoded == count + 2 else { throw BWBLEError.lengthMismatch }
        let command = bytes[4]
        let payload = Array(bytes[5..<(bytes.count - 1)])
        let expected = payload.reduce(command) { $0 &+ $1 }
        guard bytes[bytes.count - 1] == expected else {
            throw BWBLEError.checksumMismatch
        }
        return BWBLEFrame(isIncoming: header[0] == 0xAC,
                          command: command, payload: Data(payload))
    }
}
