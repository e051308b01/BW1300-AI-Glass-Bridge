import Foundation
#if canImport(CryptoKit)
import CryptoKit
#endif

public enum BWDownloadError: Error, Equatable {
    case sizeMismatch
    case unsupportedType
    case invalidJPEG
    case invalidMP4
}

public struct BWDownloadEvidence: Codable, Equatable {
    public let bytes: Int64
    public let signatureVerified: Bool
    public let sha256: String?
}

public enum BWDownloadValidator {
    // Pilot implementation: evaluates in-memory files. Streaming comes later.
    public static func verify(_ data: Data, for item: BWMediaItem) throws -> BWDownloadEvidence {
        guard Int64(data.count) == item.bytes else { throw BWDownloadError.sizeMismatch }
        switch item.kind {
        case .photo:
            guard data.count >= 4, data.starts(with: [0xff, 0xd8]),
                  data.suffix(2).elementsEqual([0xff, 0xd9]) else {
                throw BWDownloadError.invalidJPEG
            }
        case .video:
            try verifyMP4Boxes(data)
        case .unsupported:
            throw BWDownloadError.unsupportedType
        }
        #if canImport(CryptoKit)
        let digest: String? = SHA256.hash(data: data)
            .map { String(format: "%02x", $0) }.joined()
        #else
        let digest: String? = nil
        #endif
        return BWDownloadEvidence(bytes: Int64(data.count),
                                  signatureVerified: true, sha256: digest)
    }

    private static func verifyMP4Boxes(_ data: Data) throws {
        let bytes = [UInt8](data)
        var offset = 0
        var boxNames = Set<String>()
        var iterations = 0
        while offset < bytes.count {
            guard bytes.count - offset >= 8 else { throw BWDownloadError.invalidMP4 }
            let size32 = bytes[offset..<(offset + 4)].reduce(UInt32(0)) {
                ($0 << 8) | UInt32($1)
            }
            let name = String(decoding: bytes[(offset + 4)..<(offset + 8)], as: UTF8.self)
            var size = UInt64(size32)
            var header = 8
            if size32 == 1 {
                guard bytes.count - offset >= 16 else { throw BWDownloadError.invalidMP4 }
                size = bytes[(offset + 8)..<(offset + 16)].reduce(UInt64(0)) {
                    ($0 << 8) | UInt64($1)
                }
                header = 16
            } else if size32 == 0 {
                size = UInt64(bytes.count - offset)
            }
            guard size >= UInt64(header), size <= UInt64(bytes.count - offset) else {
                throw BWDownloadError.invalidMP4
            }
            boxNames.insert(name)
            offset += Int(size)
            iterations += 1
            guard iterations <= 1000 else { throw BWDownloadError.invalidMP4 }
        }
        guard boxNames.contains("ftyp"), boxNames.contains("mdat"),
              (boxNames.contains("moov") || boxNames.contains("moof")) else {
            throw BWDownloadError.invalidMP4
        }
    }
}

public struct BWAIAnalysis: Codable, Equatable {
    public let mediaID: String
    public let engine: String
    public let observedDescription: String
    public let recognizedText: [String]
    public let unverifiedClaims: [String]
    public let references: [String]

    public init(mediaID: String, engine: String, observedDescription: String,
                recognizedText: [String], unverifiedClaims: [String] = [],
                references: [String] = []) {
        self.mediaID = mediaID
        self.engine = engine
        self.observedDescription = observedDescription
        self.recognizedText = recognizedText
        self.unverifiedClaims = unverifiedClaims
        self.references = references
    }
}

// The shared package does not choose a platform AI backend.
public protocol BWImageAnalyzer {
    func analyze(imageData: Data, mediaID: String) async throws -> BWAIAnalysis
}

// Platform adapters implement their own user-approved network associations.
public protocol BWWiFiAdapter {
    func requestJoinGlasses(ssid: String) async throws
    func requestLeaveGlasses(ssid: String) async throws
}

public protocol BWBLEAdapter {
    func sendCommand(_ bytes: Data) async throws
}
