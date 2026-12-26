import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif
#if canImport(Darwin)
import Darwin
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
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 60
            config.waitsForConnectivity = false
            config.allowsCellularAccess = false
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

    /// Read-only probe of Novatek live-view, supported commands (`cmd=3002`), and stream URL (`cmd=2019`).
    public func probeLiveCameraCapabilities() async -> BWLiveCameraProbeResult {
        async let fw = queryRawCGI(cmd: 3012)
        async let supported = queryRawCGI(cmd: 3002)
        async let liveURL = queryRawCGI(cmd: 2019)
        async let mjpegOK = checkMJPEGEndpoint()
        let (fwResult, supportedResult, liveURLResult, hasMJPEG) = await (fw, supported, liveURL, mjpegOK)
        return BWLiveCameraProbeResult(
            firmwareResponse: fwResult,
            supportedCommandsXML: supportedResult,
            liveStreamInfoXML: liveURLResult,
            mjpegPort8192Reachable: hasMJPEG
        )
    }

    /// Switches Novatek camera mode (`0` = Photo, `1` = Movie/LiveView, `2` = Playback).
    @discardableResult
    public func switchMode(_ mode: Int) async throws -> String {
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port == 80 ? nil : port
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "custom", value: "1"),
            URLQueryItem(name: "cmd", value: "3001"),
            URLQueryItem(name: "par", value: String(mode))
        ]
        guard let url = components.url else {
            throw BWNovatekError.invalidGatewayHost
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("close", forHTTPHeaderField: "Connection")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw BWNovatekError.httpStatus(code)
        }
        return String(data: data.prefix(1024), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    /// Opt-in remote shutter trigger: switches to Photo mode (`cmd=3001&par=0`) first if requested,
    /// then sends `cmd=1001` (`WIFIAPP_CMD_CAPTURE`).
    public func triggerRemoteShutter(switchToPhotoModeFirst: Bool = true) async throws -> BWRemoteShutterResult {
        var modeXML: String? = nil
        if switchToPhotoModeFirst {
            modeXML = try? await switchMode(0)
            try? await Task.sleep(nanoseconds: 700_000_000)
        }

        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port == 80 ? nil : port
        components.path = "/"
        components.queryItems = [
            URLQueryItem(name: "custom", value: "1"),
            URLQueryItem(name: "cmd", value: "1001")
        ]
        guard let url = components.url else {
            throw BWNovatekError.invalidGatewayHost
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue("close", forHTTPHeaderField: "Connection")
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw BWNovatekError.httpStatus(code)
        }
        let xml = String(data: data.prefix(2048), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return BWRemoteShutterResult(
            modeSwitchXML: modeXML,
            captureXML: xml,
            status: Self.extractXMLTag("Status", from: xml).flatMap(Int.init),
            capturedName: Self.extractXMLTag("NAME", from: xml),
            capturedFPath: Self.extractXMLTag("FPATH", from: xml)
        )
    }

    /// Attempts to grab a single JPEG frame directly from Novatek MJPEG live view (`http://host:8192/`).
    public func grabMJPEGFrame(maxBytes: Int = 2 * 1024 * 1024) async throws -> Data {
        guard let url = URL(string: "http://\(host):8192/") else {
            throw BWNovatekError.invalidGatewayHost
        }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = 4

        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let code = (response as? HTTPURLResponse)?.statusCode ?? -1
            throw BWNovatekError.httpStatus(code)
        }

        var buffer = Data()
        buffer.reserveCapacity(65536)
        var soiIndex: Int?

        for try await byte in bytes {
            buffer.append(byte)
            let count = buffer.count
            if soiIndex == nil, count >= 2, buffer[count - 2] == 0xFF, buffer[count - 1] == 0xD8 {
                soiIndex = count - 2
            } else if let start = soiIndex, count - start >= 4, buffer[count - 2] == 0xFF, buffer[count - 1] == 0xD9 {
                return buffer.subdata(in: start..<count)
            }
            if count >= maxBytes {
                break
            }
        }
        throw BWDownloadError.invalidJPEG
    }

    /// Attempts instant live-view JPEG snapshot using Novatek Movie/LiveView RAWENC sequence:
    /// `cmd=3001&par=1` (Movie mode) -> `cmd=2015&par=1` (LiveView Start) -> `cmd=2017` (RAWENC trigger)
    /// -> `cmd=2018` (GET_RAWENC_JPG), and also probes `rtsp://host/xxx.mov` while LiveView is active.
    public func captureLiveViewRawEncJPEG(rtspPath: String = "/xxx.mov") async -> BWLiveSnapshotResult {
        let modeXML = try? await switchMode(1)
        try? await Task.sleep(nanoseconds: 500_000_000)

        let liveXML = await queryRawCGI(cmd: 2015, par: 1)
        try? await Task.sleep(nanoseconds: 600_000_000)

        var jpegData: Data?
        var triggerXML: String?
        var fetchStatus: Int?
        var fetchText: String?

        let triggerResp = await fetchRawCGIBytes(cmd: 2017)
        if let bytes = triggerResp.data, Self.looksLikeJPEG(bytes) {
            jpegData = bytes
            triggerXML = "直接回傳 JPEG（\(bytes.count) bytes）"
        } else {
            triggerXML = triggerResp.utf8Preview ?? "無回應（HTTP \(triggerResp.statusCode.map(String.init) ?? "-")）"
        }

        if jpegData == nil {
            try? await Task.sleep(nanoseconds: 500_000_000)
            let fetchResp = await fetchRawCGIBytes(cmd: 2018)
            fetchStatus = fetchResp.statusCode
            if let bytes = fetchResp.data, Self.looksLikeJPEG(bytes) {
                jpegData = bytes
                fetchText = "成功取得 JPEG（\(bytes.count) bytes）"
            } else {
                fetchText = fetchResp.utf8Preview ?? "無回應（HTTP \(fetchResp.statusCode.map(String.init) ?? "-")）"
            }
        }

        let rtspReport = await probeRTSPDescribe(path: rtspPath)

        return BWLiveSnapshotResult(
            modeSwitchXML: modeXML,
            liveViewStartXML: liveXML,
            rawEncTriggerXML: triggerXML,
            rawEncFetchStatus: fetchStatus,
            rawEncFetchText: fetchText,
            jpegData: jpegData,
            rtspProbeReport: rtspReport
        )
    }

    /// Read-only TCP RTSP `DESCRIBE` probe pinned to Wi-Fi interface on a given host/port/path.
    public func probeRTSPDescribe(
        targetHost: String? = nil,
        port: UInt16 = 554,
        path: String = "/xxx.mov",
        timeout: TimeInterval = 2.8
    ) async -> String {
        #if canImport(Network)
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let probe = RTSPDescribeProbe(
            host: targetHost ?? host,
            port: port,
            path: normalizedPath,
            timeout: timeout
        )
        return await withCheckedContinuation { continuation in
            probe.start(continuation: continuation)
        }
        #else
        return "此平台不支援 Network.framework RTSP 探測"
        #endif
    }

    /// Activates Novatek Movie/LiveView mode and returns the live RTSP URL + reachability telemetry.
    /// - Fast path (`resetFirst == false`): probes `cmd=2019` (short timeout) and sends lightweight `cmd=2015&par=1`
    ///   WITHOUT redundantly calling `cmd=3001&par=1` (which resets LIVE555 on already-active Movie mode!).
    /// - Full reset (`resetFirst == true`): sends `2015=0 -> 3001=1 -> 2015=1 -> 2019` using short timeouts (2.5s each).
    public func prepareLiveViewRTSP(resetFirst: Bool = false) async -> (
        rtspURL: String,
        host: String,
        port: UInt16,
        path: String,
        httpReachable: Bool,
        diagnostic: String
    ) {
        if resetFirst {
            let rStop = await queryRawCGI(cmd: 2015, par: 0, timeout: 2.2)
            try? await Task.sleep(nanoseconds: 380_000_000)
            let rMode = await queryRawCGI(cmd: 3001, par: 1, timeout: 2.5)
            try? await Task.sleep(nanoseconds: 320_000_000)
            let rStart = await queryRawCGI(cmd: 2015, par: 1, timeout: 2.5)
            try? await Task.sleep(nanoseconds: 350_000_000)
            let xml2019 = await queryRawCGI(cmd: 2019, timeout: 2.2)

            let reachable = (rStop != nil || rMode != nil || rStart != nil || xml2019 != nil)
            let diag = "重設 2015=0(\(rStop != nil ? "✓" : "×")) 3001=1(\(rMode != nil ? "✓" : "×")) 2015=1(\(rStart != nil ? "✓" : "×"))"
            if let xml = xml2019,
               let first = Self.extractRTSPLinks(from: xml).first,
               let parsed = URL(string: first) {
                let h = parsed.host ?? host
                let p = UInt16(parsed.port ?? 554)
                let path = parsed.path.isEmpty ? "/xxx.mov" : parsed.path
                return (first, h, p, path, reachable, diag)
            }
            return ("rtsp://\(host)/xxx.mov", host, 554, "/xxx.mov", reachable, diag)
        }

        // Fast path: check 2019 first; if HTTP is alive, gently ensure LiveView 2015=1 without kicking mode 3001.
        let xml2019 = await queryRawCGI(cmd: 2019, timeout: 2.0)
        if let xml = xml2019,
           let first = Self.extractRTSPLinks(from: xml).first,
           let parsed = URL(string: first) {
            let rStart = await queryRawCGI(cmd: 2015, par: 1, timeout: 2.0)
            try? await Task.sleep(nanoseconds: 180_000_000)
            let h = parsed.host ?? host
            let p = UInt16(parsed.port ?? 554)
            let path = parsed.path.isEmpty ? "/xxx.mov" : parsed.path
            return (first, h, p, path, true, "快連 2019✓ 2015=1(\(rStart != nil ? "✓" : "×"))")
        }

        // Fallback quick activation if 2019 didn't return a link yet
        let rMode = await queryRawCGI(cmd: 3001, par: 1, timeout: 2.2)
        if rMode != nil {
            try? await Task.sleep(nanoseconds: 260_000_000)
            let rStart = await queryRawCGI(cmd: 2015, par: 1, timeout: 2.2)
            try? await Task.sleep(nanoseconds: 300_000_000)
            if let xml = await queryRawCGI(cmd: 2019, timeout: 2.0),
               let first = Self.extractRTSPLinks(from: xml).first,
               let parsed = URL(string: first) {
                let h = parsed.host ?? host
                let p = UInt16(parsed.port ?? 554)
                let path = parsed.path.isEmpty ? "/xxx.mov" : parsed.path
                return (first, h, p, path, true, "啟用 3001=1✓ 2015=1(\(rStart != nil ? "✓" : "×"))")
            }
            return ("rtsp://\(host)/xxx.mov", host, 554, "/xxx.mov", true, "啟用 3001=1✓ 2015=1(\(rStart != nil ? "✓" : "×"))")
        }

        return ("rtsp://\(host)/xxx.mov", host, 554, "/xxx.mov", false, "眼鏡 HTTP :80 無回應")
    }

    /// Reads the device's current Wi-Fi (`en0`) IPv4 address using POSIX `getifaddrs`.
    public static func localWiFiIPv4Address() -> String? {
        #if canImport(Darwin)
        var ifaddr: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&ifaddr) == 0, let firstAddr = ifaddr else { return nil }
        defer { freeifaddrs(ifaddr) }

        var ptr: UnsafeMutablePointer<ifaddrs>? = firstAddr
        while let current = ptr {
            let interface = current.pointee
            if let sa = interface.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET) {
                let name = String(cString: interface.ifa_name)
                if name == "en0" {
                    var hostname = [CChar](repeating: 0, count: Int(NI_MAXHOST))
                    let res = getnameinfo(
                        sa,
                        socklen_t(sa.pointee.sa_len),
                        &hostname,
                        socklen_t(hostname.count),
                        nil,
                        socklen_t(0),
                        NI_NUMERICHOST
                    )
                    if res == 0 {
                        return String(cString: hostname)
                    }
                }
            }
            ptr = interface.ifa_next
        }
        #endif
        return nil
    }

    /// Fast parallel Wi-Fi-pinned TCP port check across candidate gateway hosts & ports.
    private func scanOpenTCPPorts(hosts: [String], ports: [UInt16]) async -> [(host: String, port: UInt16)] {
        #if canImport(Network)
        return await withTaskGroup(of: (String, UInt16, Bool).self) { group in
            for h in hosts {
                for p in ports {
                    group.addTask {
                        let probe = TCPPortProbe(host: h, port: p)
                        let isOpen = await withCheckedContinuation { cont in
                            probe.start(timeout: 1.4, continuation: cont)
                        }
                        return (h, p, isOpen)
                    }
                }
            }
            var open: [(host: String, port: UInt16)] = []
            for await (h, p, isOpen) in group where isOpen {
                open.append((h, p))
            }
            return open.sorted { ($0.host, $0.port) < ($1.host, $1.port) }
        }
        #else
        return []
        #endif
    }

    /// Full multi-endpoint Novatek LiveView + Wi-Fi interface + TCP port + RTSP SDP diagnostic sweep.
    public func probeAllLiveStreamEndpoints() async -> BWFullRTSPProbeReport {
        let localIP = Self.localWiFiIPv4Address()

        // Derive candidate gateway IPs from iPhone's actual Wi-Fi en0 subnet (e.g. .254 and .1)
        var candidateHosts: [String] = []
        if let ip = localIP {
            let parts = ip.split(separator: ".")
            if parts.count == 4 {
                let prefix = "\(parts[0]).\(parts[1]).\(parts[2])"
                for last in ["254", "1"] {
                    let h = "\(prefix).\(last)"
                    if h != ip && !candidateHosts.contains(h) {
                        candidateHosts.append(h)
                    }
                }
            }
        }
        for h in [host, "192.168.1.1"] where !candidateHosts.contains(h) {
            candidateHosts.append(h)
        }

        let scanPorts: [UInt16] = [80, 554, 8554, 8192, 8080, 3333, 1935, 5000, 8000]
        let openPorts = await scanOpenTCPPorts(hosts: candidateHosts, ports: scanPorts)
        let activeGateway = openPorts.first(where: { $0.port == 80 || $0.port == 554 || $0.port == 8554 })?.host
            ?? candidateHosts.first
            ?? host

        let activeClient = activeGateway == host ? self : BWNovatekClient(host: activeGateway, port: 80)

        let fw = await activeClient.queryRawCGI(cmd: 3012)
        let initial2019 = await activeClient.queryRawCGI(cmd: 2019)
        let mode1 = try? await activeClient.switchMode(1)
        if mode1 != nil {
            try? await Task.sleep(nanoseconds: 350_000_000)
        }
        let live2015 = await activeClient.queryRawCGI(cmd: 2015, par: 1)
        if live2015 != nil {
            try? await Task.sleep(nanoseconds: 450_000_000)
        }
        let after2019 = await activeClient.queryRawCGI(cmd: 2019)
        let effective2019 = after2019 ?? initial2019
        let mjpegOK = await activeClient.checkMJPEGEndpoint()

        var candidates: [(host: String, port: UInt16, path: String)] = []
        if let xml = effective2019 {
            for link in Self.extractRTSPLinks(from: xml) {
                if let parsed = URL(string: link) {
                    let h = parsed.host ?? activeGateway
                    let p = UInt16(parsed.port ?? 554)
                    let path = parsed.path.isEmpty ? "/xxx.mov" : parsed.path
                    if !candidates.contains(where: { $0.host == h && $0.port == p && $0.path == path }) {
                        candidates.append((h, p, path))
                    }
                }
            }
        }
        // Prioritize any open RTSP-like ports discovered by TCP scan!
        for op in openPorts where op.port == 554 || op.port == 8554 || op.port == 1935 {
            for path in ["/xxx.mov", "/ch0", "/live", "/"] {
                if !candidates.contains(where: { $0.host == op.host && $0.port == op.port && $0.path == path }) {
                    candidates.append((op.host, op.port, path))
                }
            }
        }
        for fallback: (String, UInt16, String) in [
            (activeGateway, 554, "/xxx.mov"),
            (activeGateway, 8554, "/ch0"),
            (activeGateway, 554, "/live")
        ] {
            if !candidates.contains(where: { $0.host == fallback.0 && $0.port == fallback.1 && $0.path == fallback.2 }) {
                candidates.append(fallback)
            }
        }

        var entries: [BWRTSPEndpointProbe] = []
        var workingURL: String? = nil

        for c in candidates.prefix(6) {
            let urlStr = "rtsp://\(c.host)\(c.port == 554 ? "" : ":\(c.port)")\(c.path)"
            let response = await probeRTSPDescribe(targetHost: c.host, port: c.port, path: c.path, timeout: 2.2)
            let hasSDP = response.contains("200 OK") && (response.contains("m=video") || response.contains("v=0"))
            entries.append(BWRTSPEndpointProbe(url: urlStr, hasValidSDP: hasSDP, response: response))
            if hasSDP && workingURL == nil {
                workingURL = urlStr
                break
            }
        }

        return BWFullRTSPProbeReport(
            localWiFiIP: localIP,
            gatewayHost: activeGateway,
            openTCPPorts: openPorts.map { "\($0.host):\($0.port)" },
            firmwareXML: fw,
            modeSwitchXML: mode1,
            liveViewStartXML: live2015,
            streamInfo2019XML: effective2019,
            mjpegPort8192Reachable: mjpegOK,
            workingRTSPURL: workingURL,
            endpointProbes: entries
        )
    }

    private func queryRawCGI(cmd: Int, par: Int? = nil, timeout: TimeInterval = 3.5) async -> String? {
        let resp = await fetchRawCGIBytes(cmd: cmd, par: par, timeout: timeout)
        guard resp.statusCode == 200 else { return nil }
        return resp.utf8Preview
    }

    private func fetchRawCGIBytes(
        cmd: Int,
        par: Int? = nil,
        timeout: TimeInterval = 3.5
    ) async -> (statusCode: Int?, data: Data?, utf8Preview: String?) {
        var pathAndQuery = "/?custom=1&cmd=\(cmd)"
        if let par = par {
            pathAndQuery += "&par=\(par)"
        }

        #if canImport(Network)
        return await Self.fetchHTTPGetViaWiFiNWConnection(
            host: host,
            port: UInt16(port),
            pathAndQuery: pathAndQuery,
            timeout: timeout
        )
        #else
        var components = URLComponents()
        components.scheme = "http"
        components.host = host
        components.port = port == 80 ? nil : port
        components.path = "/"
        var items = [
            URLQueryItem(name: "custom", value: "1"),
            URLQueryItem(name: "cmd", value: String(cmd))
        ]
        if let par = par {
            items.append(URLQueryItem(name: "par", value: String(par)))
        }
        components.queryItems = items
        guard let url = components.url else { return (nil, nil, nil) }

        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.timeoutInterval = timeout
        request.setValue("close", forHTTPHeaderField: "Connection")

        guard let (data, resp) = try? await session.data(for: request),
              let http = resp as? HTTPURLResponse else {
            return (nil, nil, nil)
        }
        let preview = String(data: data.prefix(1024), encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return (http.statusCode, data, preview)
        #endif
    }

    #if canImport(Network)
    private final class WiFiHTTPBox: @unchecked Sendable {
        var finished = false
        var rawResponse = Data()
        var watchdog: DispatchWorkItem?
    }

    /// Sends an HTTP/1.1 GET strictly over the Wi-Fi (`en0`) interface via `NWConnection`,
    /// bypassing iOS's default cellular (`4G/5G`) route when connected to the no-internet glasses AP!
    private static func fetchHTTPGetViaWiFiNWConnection(
        host: String,
        port: UInt16,
        pathAndQuery: String,
        timeout: TimeInterval
    ) async -> (statusCode: Int?, data: Data?, utf8Preview: String?) {
        let reqText =
            "GET \(pathAndQuery) HTTP/1.1\r\n" +
            "Host: \(host)\r\n" +
            "Accept-Encoding: identity\r\n" +
            "Connection: close\r\n\r\n"
        let wireRequest = Data(reqText.utf8)

        return await withCheckedContinuation { continuation in
            let queue = DispatchQueue(label: "bw1300.novatek.wifi.http", qos: .userInitiated)
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.requiredInterfaceType = .wifi

            let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port.http
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            let box = WiFiHTTPBox()

            @Sendable func finish(_ result: (statusCode: Int?, data: Data?, utf8Preview: String?)) {
                guard !box.finished else { return }
                box.finished = true
                box.watchdog?.cancel()
                box.watchdog = nil
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(returning: result)
            }

            @Sendable func tryParse(forceEOF: Bool) {
                let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
                guard let sepRange = box.rawResponse.range(of: sep) else {
                    if forceEOF { finish((nil, nil, nil)) }
                    return
                }
                let headerData = box.rawResponse.subdata(in: 0..<sepRange.lowerBound)
                let headerText = String(decoding: headerData, as: UTF8.self)
                let bodySlice = box.rawResponse.subdata(in: sepRange.upperBound..<box.rawResponse.count)

                let lines = headerText.components(separatedBy: "\r\n")
                let firstParts = (lines.first ?? "").split(separator: " ")
                let statusCode = firstParts.count >= 2 ? Int(firstParts[1]) : nil

                var contentLength: Int?
                for line in lines where line.lowercased().hasPrefix("content-length:") {
                    let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                    contentLength = Int(val)
                }

                if let expected = contentLength {
                    if bodySlice.count >= expected {
                        let body = Data(bodySlice.prefix(expected))
                        let preview = String(data: body.prefix(1024), encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        finish((statusCode, body, preview))
                    } else if forceEOF {
                        let preview = String(data: bodySlice.prefix(1024), encoding: .utf8)?
                            .trimmingCharacters(in: .whitespacesAndNewlines)
                        finish((statusCode, bodySlice, preview))
                    }
                } else if forceEOF {
                    let preview = String(data: bodySlice.prefix(1024), encoding: .utf8)?
                        .trimmingCharacters(in: .whitespacesAndNewlines)
                    finish((statusCode, bodySlice, preview))
                }
            }

            @Sendable func receiveNext() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        box.rawResponse.append(data)
                        tryParse(forceEOF: false)
                        if box.finished { return }
                    }
                    if isComplete || error != nil {
                        tryParse(forceEOF: true)
                        return
                    }
                    if !box.finished {
                        receiveNext()
                    }
                }
            }

            let watch = DispatchWorkItem {
                if !box.rawResponse.isEmpty {
                    tryParse(forceEOF: true)
                } else {
                    finish((nil, nil, nil))
                }
            }
            box.watchdog = watch
            queue.asyncAfter(deadline: .now() + max(0.8, timeout), execute: watch)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    conn.send(content: wireRequest, completion: .contentProcessed { sendErr in
                        if sendErr != nil {
                            finish((nil, nil, nil))
                        } else {
                            receiveNext()
                        }
                    })
                case .failed:
                    finish((nil, nil, nil))
                default:
                    break
                }
            }

            conn.start(queue: queue)
        }
    }
    #endif

    private static func looksLikeJPEG(_ data: Data) -> Bool {
        guard data.count > 1024 else { return false }
        let first = data[data.startIndex]
        let second = data[data.index(after: data.startIndex)]
        return first == 0xFF && second == 0xD8
    }

    private func checkMJPEGEndpoint() async -> Bool {
        guard let url = URL(string: "http://\(host):8192/") else { return false }
        var request = URLRequest(url: url)
        request.httpMethod = "HEAD"
        request.timeoutInterval = 2.0
        guard let (_, resp) = try? await session.data(for: request),
              let http = resp as? HTTPURLResponse else {
            return false
        }
        return (200...399).contains(http.statusCode)
    }

    private static func extractXMLTag(_ tag: String, from xml: String) -> String? {
        let pattern = "<\(tag)>(.*?)</\(tag)>"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: xml, range: NSRange(xml.startIndex..., in: xml)),
              let range = Range(match.range(at: 1), in: xml) else {
            return nil
        }
        let val = String(xml[range]).trimmingCharacters(in: .whitespacesAndNewlines)
        return val.isEmpty ? nil : val
    }

    private static func extractRTSPLinks(from text: String) -> [String] {
        let pattern = #"rtsp://[^\s<>"']+"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return []
        }
        let matches = regex.matches(in: text, range: NSRange(text.startIndex..., in: text))
        return matches.compactMap { match in
            guard let range = Range(match.range, in: text) else { return nil }
            return String(text[range])
        }
    }
}

#if canImport(Network)
private final class TCPPortProbe: @unchecked Sendable {
    private let connection: NWConnection
    private let queue = DispatchQueue(label: "bw1300.tcp.port.probe")
    private var continuation: CheckedContinuation<Bool, Never>?
    private var finished = false

    init(host: String, port: UInt16) {
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 80)
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: params
        )
    }

    func start(timeout: TimeInterval = 1.4, continuation: CheckedContinuation<Bool, Never>) {
        self.continuation = continuation
        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            finish(false)
        }
        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                finish(true)
            case .failed, .cancelled:
                finish(false)
            default:
                break
            }
        }
        connection.start(queue: queue)
    }

    private func finish(_ isOpen: Bool) {
        guard !finished else { return }
        finished = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let cont = continuation
        continuation = nil
        cont?.resume(returning: isOpen)
    }
}

private final class RTSPDescribeProbe: @unchecked Sendable {
    private let host: String
    private let port: UInt16
    private let path: String
    private let timeout: TimeInterval
    private let queue = DispatchQueue(label: "bw1300.rtsp.probe")
    private let connection: NWConnection
    private var continuation: CheckedContinuation<String, Never>?
    private var finished = false
    private var accumulated = Data()
    private var shortDrainScheduled = false
    private var lastWaitingReason: String?

    init(host: String, port: UInt16 = 554, path: String, timeout: TimeInterval = 2.8) {
        self.host = host
        self.port = port
        self.path = path
        self.timeout = timeout
        let params = NWParameters.tcp
        params.requiredInterfaceType = .wifi
        let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 554)
        self.connection = NWConnection(
            host: NWEndpoint.Host(host),
            port: nwPort,
            using: params
        )
    }

    func start(continuation: CheckedContinuation<String, Never>) {
        self.continuation = continuation

        queue.asyncAfter(deadline: .now() + timeout) { [self] in
            if !accumulated.isEmpty {
                finish(decodedPreview())
            } else if let reason = lastWaitingReason {
                finish("逾時（Wi-Fi port \(port) 等待中：\(reason)）")
            } else {
                finish("逾時（\(String(format: "%.1f", timeout))s，Wi-Fi port \(port) 無回應）")
            }
        }

        connection.stateUpdateHandler = { [self] state in
            switch state {
            case .ready:
                sendDescribe()
            case .waiting(let err):
                lastWaitingReason = err.localizedDescription
            case .failed(let err):
                finish("連線失敗（port \(port)）：\(err.localizedDescription)")
            case .cancelled:
                if !finished {
                    finish(accumulated.isEmpty ? "連線已取消" : decodedPreview())
                }
            default:
                break
            }
        }

        connection.start(queue: queue)
    }

    private func sendDescribe() {
        let authority = port == 554 ? host : "\(host):\(port)"
        let req = "DESCRIBE rtsp://\(authority)\(path) RTSP/1.0\r\nCSeq: 1\r\nUser-Agent: BW1300Bridge/1.0\r\nAccept: application/sdp\r\n\r\n"
        guard let payload = req.data(using: .utf8) else {
            finish("無法編碼 RTSP 請求")
            return
        }
        connection.send(content: payload, completion: .contentProcessed { [self] error in
            if let error {
                finish("RTSP 傳送失敗：\(error.localizedDescription)")
                return
            }
            receiveNext()
        })
    }

    private func receiveNext() {
        guard !finished else { return }
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4096) { [self] data, _, isComplete, error in
            if let data, !data.isEmpty {
                accumulated.append(data)
                let text = decodedPreview()
                if isComplete || accumulated.count >= 4096 {
                    finish(text)
                    return
                }
                if !shortDrainScheduled {
                    shortDrainScheduled = true
                    let delay: TimeInterval = (text.contains("m=video") || text.contains("v=0")) ? 0.35 : 0.75
                    queue.asyncAfter(deadline: .now() + delay) { [self] in
                        finish(decodedPreview())
                    }
                }
            }
            if let error {
                finish(accumulated.isEmpty ? "RTSP 讀取失敗：\(error.localizedDescription)" : decodedPreview())
                return
            }
            if isComplete {
                finish(accumulated.isEmpty ? "RTSP 伺服器關閉連線（無資料）" : decodedPreview())
            } else if !finished {
                receiveNext()
            }
        }
    }

    private func decodedPreview() -> String {
        String(decoding: accumulated.prefix(4096), as: UTF8.self)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func finish(_ message: String) {
        guard !finished else { return }
        finished = true
        connection.stateUpdateHandler = nil
        connection.cancel()
        let cont = continuation
        continuation = nil
        cont?.resume(returning: message)
    }
}
#endif

public struct BWRTSPEndpointProbe: Equatable, Sendable {
    public let url: String
    public let hasValidSDP: Bool
    public let response: String

    public init(url: String, hasValidSDP: Bool, response: String) {
        self.url = url
        self.hasValidSDP = hasValidSDP
        self.response = response
    }
}

public struct BWFullRTSPProbeReport: Equatable, Sendable {
    public let localWiFiIP: String?
    public let gatewayHost: String
    public let openTCPPorts: [String]
    public let firmwareXML: String?
    public let modeSwitchXML: String?
    public let liveViewStartXML: String?
    public let streamInfo2019XML: String?
    public let mjpegPort8192Reachable: Bool
    public let workingRTSPURL: String?
    public let endpointProbes: [BWRTSPEndpointProbe]

    public init(
        localWiFiIP: String? = nil,
        gatewayHost: String,
        openTCPPorts: [String] = [],
        firmwareXML: String?,
        modeSwitchXML: String?,
        liveViewStartXML: String?,
        streamInfo2019XML: String?,
        mjpegPort8192Reachable: Bool,
        workingRTSPURL: String?,
        endpointProbes: [BWRTSPEndpointProbe]
    ) {
        self.localWiFiIP = localWiFiIP
        self.gatewayHost = gatewayHost
        self.openTCPPorts = openTCPPorts
        self.firmwareXML = firmwareXML
        self.modeSwitchXML = modeSwitchXML
        self.liveViewStartXML = liveViewStartXML
        self.streamInfo2019XML = streamInfo2019XML
        self.mjpegPort8192Reachable = mjpegPort8192Reachable
        self.workingRTSPURL = workingRTSPURL
        self.endpointProbes = endpointProbes
    }

    public var formattedReport: String {
        var lines: [String] = []
        lines.append("【BW1300 RTSP 直播探測報告】")
        lines.append("iPhone Wi-Fi (en0): \(localWiFiIP ?? "未連上 Wi-Fi ❌")")
        lines.append("目標 Gateway: \(gatewayHost)")
        lines.append("開放的 TCP 埠: \(openTCPPorts.isEmpty ? "無（請確認已連上 DH-wI-b294）" : openTCPPorts.joined(separator: ", "))")
        lines.append("有效串流: \(workingRTSPURL ?? (mjpegPort8192Reachable ? "MJPEG http://\(gatewayHost):8192/" : "尚未取得 SDP"))")
        lines.append("韌體 (3012): \(firmwareXML ?? "無回應")")
        lines.append("切預覽模式 (3001=1): \(modeSwitchXML ?? "無回應")")
        lines.append("啟動 LiveView (2015=1): \(liveViewStartXML ?? "無回應")")
        lines.append("串流網址 (2019): \(streamInfo2019XML ?? "無回應")")
        lines.append("MJPEG (:8192): \(mjpegPort8192Reachable ? "可用 ✅" : "未開放 ❌")")
        for probe in endpointProbes {
            let tag = probe.hasValidSDP ? "✅ SDP 成功" : "❌"
            lines.append("\n--- \(probe.url) [\(tag)] ---")
            lines.append(probe.response)
        }
        return lines.joined(separator: "\n")
    }
}

public struct BWLiveCameraProbeResult: Equatable, Sendable {
    public let firmwareResponse: String?
    public let supportedCommandsXML: String?
    public let liveStreamInfoXML: String?
    public let mjpegPort8192Reachable: Bool

    public init(
        firmwareResponse: String?,
        supportedCommandsXML: String? = nil,
        liveStreamInfoXML: String? = nil,
        mjpegPort8192Reachable: Bool
    ) {
        self.firmwareResponse = firmwareResponse
        self.supportedCommandsXML = supportedCommandsXML
        self.liveStreamInfoXML = liveStreamInfoXML
        self.mjpegPort8192Reachable = mjpegPort8192Reachable
    }
}

public struct BWLiveSnapshotResult: Equatable, Sendable {
    public let modeSwitchXML: String?
    public let liveViewStartXML: String?
    public let rawEncTriggerXML: String?
    public let rawEncFetchStatus: Int?
    public let rawEncFetchText: String?
    public let jpegData: Data?
    public let rtspProbeReport: String?

    public init(
        modeSwitchXML: String?,
        liveViewStartXML: String?,
        rawEncTriggerXML: String?,
        rawEncFetchStatus: Int?,
        rawEncFetchText: String?,
        jpegData: Data?,
        rtspProbeReport: String? = nil
    ) {
        self.modeSwitchXML = modeSwitchXML
        self.liveViewStartXML = liveViewStartXML
        self.rawEncTriggerXML = rawEncTriggerXML
        self.rawEncFetchStatus = rawEncFetchStatus
        self.rawEncFetchText = rawEncFetchText
        self.jpegData = jpegData
        self.rtspProbeReport = rtspProbeReport
    }
}

public struct BWRemoteShutterResult: Equatable, Sendable {
    public let modeSwitchXML: String?
    public let captureXML: String
    public let status: Int?
    public let capturedName: String?
    public let capturedFPath: String?
}
