import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum BWNovatekError: Error, LocalizedError, Equatable {
    case invalidGatewayHost
    case invalidRemotePath
    case httpStatus(Int)
    case responseTooLarge(limit: Int64)
    case mediaNotFound(String)

    public var errorDescription: String? {
        switch self {
        case .invalidGatewayHost:
            return "無效的眼鏡閘道器位址"
        case .invalidRemotePath:
            return "眼鏡媒體路徑格式不安全或無效"
        case .httpStatus(let code):
            return "眼鏡 HTTP 回應異常（狀態碼 \(code)）"
        case .responseTooLarge(let limit):
            return "檔案大小超過安全上限（\(limit) bytes）"
        case .mediaNotFound(let name):
            return "眼鏡媒體清單中找不到檔案：\(name)"
        }
    }
}

/// Pure Swift read-only HTTP client for BW1300 Novatek Wi-Fi AP (192.168.1.254).
/// Strictly GET-only: never deletes remote media or mutates camera settings.
public final class BWNovatekClient: @unchecked Sendable {
    public static let defaultGatewayHost = "192.168.1.254"
    public static let defaultMaxPhotoBytes: Int64 = 25 * 1024 * 1024
    public static let defaultMaxVideoBytes: Int64 = 512 * 1024 * 1024

    public let host: String
    public let port: Int
    private let session: URLSession

    public init(
        host: String = BWNovatekClient.defaultGatewayHost,
        port: Int = 80,
        session: URLSession? = nil
    ) {
        self.host = host
        self.port = port
        if let session = session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.ephemeral
            config.timeoutIntervalForRequest = 12
            config.timeoutIntervalForResource = 60
            config.waitsForConnectivity = false
            self.session = URLSession(configuration: config)
        }
    }

    /// Map a validated Novatek remote path (e.g. `A:/DCIM/100HUNTI/IMAG0004.JPG`)
    /// to a safe HTTP URL (`http://192.168.1.254/DCIM/100HUNTI/IMAG0004.JPG`).
    public func mediaURL(for item: BWMediaItem) throws -> URL {
        let normalized = item.remotePath.replacingOccurrences(of: "\\", with: "/")
        guard normalized.hasPrefix("A:/") else {
            throw BWNovatekError.invalidRemotePath
        }
        let relative = String(normalized.dropFirst(3))
        let segments = relative.split(separator: "/").map(String.init)
        guard !segments.isEmpty,
              segments.allSatisfy({ seg in
                  seg != "." && seg != ".." && !seg.isEmpty
              }) else {
            throw BWNovatekError.invalidRemotePath
        }

        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port == 80 ? nil : port
        components.path = "/" + segments.joined(separator: "/")

        guard let url = components.url else {
            throw BWNovatekError.invalidGatewayHost
        }
        return url
    }

    /// Fetch and safely parse the live media XML list via `GET /?custom=1&cmd=3015`.
    public func fetchMediaList() async throws -> [BWMediaItem] {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port == 80 ? nil : port
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "custom", value: "1"),
            URLQueryItem(name: "cmd", value: "3015")
        ]
        guard let url = components.url else {
            throw BWNovatekError.invalidGatewayHost
        }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("close", forHTTPHeaderField: "Connection")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BWNovatekError.httpStatus(-1)
        }
        guard http.statusCode == 200 else {
            throw BWNovatekError.httpStatus(http.statusCode)
        }
        return try BWMediaListParser.parse(data)
    }

    /// Download a single verified photo or video from the glasses without modifying device storage.
    public func downloadMedia(
        _ item: BWMediaItem,
        maxPhotoBytes: Int64 = BWNovatekClient.defaultMaxPhotoBytes,
        maxVideoBytes: Int64 = BWNovatekClient.defaultMaxVideoBytes
    ) async throws -> (data: Data, evidence: BWDownloadEvidence) {
        let limit: Int64
        switch item.kind {
        case .photo:
            limit = maxPhotoBytes
        case .video:
            limit = maxVideoBytes
        case .unsupported:
            throw BWDownloadError.unsupportedType
        }

        guard item.bytes > 0, item.bytes <= limit else {
            throw BWNovatekError.responseTooLarge(limit: limit)
        }

        let url = try mediaURL(for: item)
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("close", forHTTPHeaderField: "Connection")

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BWNovatekError.httpStatus(-1)
        }
        guard http.statusCode == 200 else {
            throw BWNovatekError.httpStatus(http.statusCode)
        }
        guard Int64(data.count) <= limit else {
            throw BWNovatekError.responseTooLarge(limit: limit)
        }

        let evidence = try BWDownloadValidator.verify(data, for: item)
        return (data, evidence)
    }
}
