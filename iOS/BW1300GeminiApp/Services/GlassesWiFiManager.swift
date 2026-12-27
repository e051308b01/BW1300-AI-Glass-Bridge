import Foundation
import NetworkExtension
import Network
import Darwin
import AVFoundation
import CoreMedia
import VideoToolbox
import CoreVideo
import CoreImage
import UIKit
import BW1300SharedCore

enum GlassesWiFiError: Error, LocalizedError {
    case missingPassphrase
    case userDenied
    case hotspotEntitlementRequired(String)
    case joinFailed(String)

    var errorDescription: String? {
        switch self {
        case .missingPassphrase:
            return "尚未在「設定」儲存眼鏡 Wi-Fi 密碼。"
        case .userDenied:
            return "你已取消加入眼鏡 Wi-Fi。"
        case .hotspotEntitlementRequired(let ssid):
            return "目前的簽章尚未啟用 HotspotConfiguration 權限（免費開發者帳號不支援自動切換 Wi-Fi）。請手動到 iOS「設定 → Wi-Fi」連上「\(ssid)」後返回 App。"
        case .joinFailed(let detail):
            return "無法加入眼鏡 Wi-Fi：\(detail)"
        }
    }
}

/// iOS Wi-Fi AP adapter using `NEHotspotConfigurationManager` with graceful fallback
/// when signing without the paid HotspotConfiguration entitlement.
@MainActor
final class GlassesWiFiManager: ObservableObject, BWWiFiAdapter {
    @Published var activeGlassesSSID: String?
    @Published var statusText = "尚未連線眼鏡 Wi-Fi"

    func requestJoinGlasses(ssid: String) async throws {
        guard let passphrase = KeychainStore.read(
            service: KeychainSecretKey.wifiService,
            account: KeychainSecretKey.wifiAccount
        ) else {
            throw GlassesWiFiError.missingPassphrase
        }

        statusText = "正在要求 iOS 加入眼鏡 Wi-Fi（\(ssid)）..."
        let configuration = NEHotspotConfiguration(ssid: ssid, passphrase: passphrase, isWEP: false)
        configuration.joinOnce = true

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(configuration) { error in
                if let nsError = error as NSError? {
                    if nsError.domain == NEHotspotConfigurationErrorDomain {
                        let code = NEHotspotConfigurationError(rawValue: nsError.code)
                        if code == .alreadyAssociated {
                            cont.resume()
                            return
                        }
                        if code == .userDenied {
                            cont.resume(throwing: GlassesWiFiError.userDenied)
                            return
                        }
                        if code == .invalid || code == .internal {
                            cont.resume(throwing: GlassesWiFiError.hotspotEntitlementRequired(ssid))
                            return
                        }
                    }
                    cont.resume(throwing: GlassesWiFiError.joinFailed(nsError.localizedDescription))
                } else {
                    cont.resume()
                }
            }
        }

        activeGlassesSSID = ssid
        statusText = "已連上眼鏡 Wi-Fi：\(ssid)"
    }

    func requestLeaveGlasses(ssid: String) async throws {
        NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: ssid)
        if activeGlassesSSID == ssid {
            activeGlassesSSID = nil
        }
        statusText = "已中斷眼鏡 Wi-Fi（系統將恢復原本網路／5G）"
    }
}

// MARK: - Pure-Swift Hardware-Accelerated BW1300 RTSP H.264 Live Preview Engine

/// Zero-dependency RTSP-over-TCP (LIVE555 interleaved) + RFC 6184 H.264 depacketizer
/// + Apple VideoToolbox hardware decoder + AVSampleBufferDisplayLayer renderer
/// with instant HD JPEG frame capture for Gemini Vision & Photos saving.
final class GlassesRTSPLiveEngine: ObservableObject, @unchecked Sendable {
    enum StreamState: Equatable {
        case idle
        case connecting
        case streaming
        case failed(String)
    }

    @Published var state: StreamState = .idle
    @Published var statusText: String = "尚未連線"
    @Published var diagnosticText: String = ""
    @Published var videoDimensionsText: String = ""
    @Published var transportModeLabel: String = "UDP"
    @Published var currentFPS: Int = 0
    @Published var elapsedSeconds: Int = 0
    @Published var hasReceivedFrame: Bool = false

    /// Attached by the SwiftUI `UIViewRepresentable` display layer host.
    weak var displayLayer: AVSampleBufferDisplayLayer?

    /// Invoked on the main queue when RTSP handshake stalls or LIVE555 rejects setup,
    /// allowing the caller to reset Novatek LiveView (`2015=0 -> 2015=1`) and retry once.
    var onHandshakeTimeout: ((String) -> Void)?
    /// Invoked on the main queue if an active stream drops to 0 fps for 5 consecutive seconds.
    var onStreamStalled: (() -> Void)?

    private enum RTSPPhase {
        case idle
        case awaitingDescribe
        case awaitingSetup
        case awaitingPlay
        case playing
    }

    private let queue = DispatchQueue(label: "bw1300.rtsp.live.engine", qos: .userInteractive)
    private let gopLock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var connection: NWConnection?
    private var keepaliveTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var udpWatchdogWorkItem: DispatchWorkItem?
    private var handshakeWatchdogWorkItem: DispatchWorkItem?
    private var phase: RTSPPhase = .idle

    // Transport mode: UDP primary (Novatek LIVE555 native 30fps!) with automatic TCP interleaved fallback
    private var preferUDP: Bool = true
    private var rtpSocketFD: Int32 = -1
    private var rtcpSocketFD: Int32 = -1
    private var rtpReadSource: DispatchSourceRead?
    private var rtcpReadSource: DispatchSourceRead?
    private var clientRTPPort: UInt16 = 0
    private var clientRTCPPort: UInt16 = 0
    private var nextUDPPortCandidate: UInt16 = 56_000
    private var udpPacketsReceived: Int = 0
    private var udpReadScratch = [UInt8](repeating: 0, count: 65_536)

    private var host: String = BWNovatekClient.defaultGatewayHost
    private var port: UInt16 = 554
    private var path: String = "/xxx.mov"
    private var rtspURL: String = "rtsp://192.168.1.254/xxx.mov"
    private var contentBase: String = "rtsp://192.168.1.254/xxx.mov"
    private var videoControlURL: String = "rtsp://192.168.1.254/xxx.mov/track1"
    private var sessionID: String?
    private var videoChannel: UInt8 = 0
    private var cseq: Int = 0

    // Zero-copy read buffer with O(1) cursor (avoids memmove on every RTP packet!)
    private var receiveBuffer = Data()
    private var readOffset: Int = 0

    // H.264 RFC 6184 depacketization state
    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?

    // Lightweight latest-GOP ring buffer for zero-overhead live playback + instant on-demand HD snapshots
    private var latestGOPFormat: CMVideoFormatDescription?
    private var latestGOPFrames: [Data] = []

    private var fuBuffer = Data()
    private var isAssemblingFU = false
    private var lastRTPSequence: UInt16?
    private var accessUnitAVCC = Data()
    private var currentFrameIsIDR = false
    private var currentTimestamp: UInt32?
    private var hasDecodedFirstIDR = false

    private var framesInCurrentSecond: Int = 0
    private var consecutiveZeroFPSSeconds: Int = 0
    private var streamStartDate: Date?

    deinit {
        stop()
    }

    func start(
        host: String = BWNovatekClient.defaultGatewayHost,
        port: UInt16 = 554,
        path: String = "/xxx.mov",
        useUDP: Bool = true
    ) {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let authority = port == 554 ? host : "\(host):\(port)"
        let urlString = "rtsp://\(authority)\(normalizedPath)"

        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked(sendRTSPTeardown: true)

            self.host = host
            self.port = port
            self.path = normalizedPath
            self.preferUDP = useUDP
            self.rtspURL = urlString
            self.contentBase = urlString
            self.videoControlURL = urlString
            self.phase = .awaitingDescribe
            self.cseq = 0
            self.receiveBuffer.removeAll(keepingCapacity: true)
            self.receiveBuffer.reserveCapacity(262_144)
            self.readOffset = 0
            self.spsData = nil
            self.ppsData = nil
            self.lastRTPSequence = nil
            self.hasDecodedFirstIDR = false
            self.framesInCurrentSecond = 0
            self.consecutiveZeroFPSSeconds = 0
            self.udpPacketsReceived = 0
            self.streamStartDate = nil

            DispatchQueue.main.async {
                self.transportModeLabel = useUDP ? "UDP" : "TCP"
                self.diagnosticText = "連線 \(host):\(port) (\(useUDP ? "UDP" : "TCP"))..."
            }
            self.publishState(.connecting, status: useUDP ? "正在連線眼鏡 RTSP（UDP 高速模式）..." : "正在連線眼鏡 RTSP（TCP 備援模式）...")

            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.noDelay = true
            let params = NWParameters(tls: nil, tcp: tcpOptions)
            params.requiredInterfaceType = .wifi
            let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 554)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.connection = conn

            // Watchdog: Novatek LIVE555 only allows 1 session at a time; if DESCRIBE/SETUP/PLAY stalls,
            // trigger clean teardown + automatic Novatek 2015=0->1 reset instead of spinning forever.
            let watchdog = DispatchWorkItem { [weak self] in
                guard let self, self.connection === conn, self.phase != .playing, self.phase != .idle else { return }
                let stuckPhase: String
                switch self.phase {
                case .awaitingDescribe: stuckPhase = "DESCRIBE 無回應"
                case .awaitingSetup: stuckPhase = "SETUP 無回應"
                case .awaitingPlay: stuckPhase = "PLAY 無回應"
                default: stuckPhase = "協商逾時"
                }
                self.teardownLocked(sendRTSPTeardown: false)
                self.publishDiagnostic("逾時：\(stuckPhase)")
                let reason = "眼鏡 RTSP 協商逾時（\(stuckPhase)），請確認仍連著眼鏡 Wi-Fi 後點「重連」。"
                if let cb = self.onHandshakeTimeout {
                    DispatchQueue.main.async { cb(reason) }
                } else {
                    self.publishState(.failed(reason), status: "協商逾時")
                }
            }
            self.handshakeWatchdogWorkItem = watchdog
            self.queue.asyncAfter(deadline: .now() + 4.5, execute: watchdog)

            conn.stateUpdateHandler = { [weak self] newState in
                guard let self, self.connection === conn else { return }
                switch newState {
                case .ready:
                    self.publishDiagnostic("TCP✓ → 送出 DESCRIBE")
                    self.publishState(.connecting, status: "已連上眼鏡，正在協商 H.264 串流...")
                    self.sendDescribeLocked()
                    self.receiveLoopLocked()
                case .waiting(let err):
                    self.publishDiagnostic("TCP 等待 Wi-Fi：\(err.localizedDescription)")
                    self.publishState(.connecting, status: "等待眼鏡 Wi-Fi 回應（\(err.localizedDescription)）...")
                case .failed(let err):
                    let wasHandshaking = (self.phase != .playing && self.phase != .idle)
                    self.teardownLocked(sendRTSPTeardown: false)
                    self.publishDiagnostic("TCP 失敗：\(err.localizedDescription)")
                    let reason = "RTSP 連線失敗：\(err.localizedDescription)"
                    if wasHandshaking, let cb = self.onHandshakeTimeout {
                        DispatchQueue.main.async { cb(reason) }
                    } else {
                        self.publishState(.failed(reason), status: "連線失敗")
                    }
                default:
                    break
                }
            }

            conn.start(queue: self.queue)
        }
    }

    func stop(publishIdle: Bool = true) {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked(sendRTSPTeardown: true)
            if publishIdle {
                self.publishState(.idle, status: "已停止預覽")
            }
            DispatchQueue.main.async {
                self.currentFPS = 0
                self.elapsedSeconds = 0
                self.hasReceivedFrame = false
                self.videoDimensionsText = ""
            }
        }
    }

    /// Background-thread wrapper for `captureCurrentFrameJPEG` so taking a snapshot for Gemini
    /// never blocks the MainActor or stalls the live `AVSampleBufferDisplayLayer`.
    func captureCurrentFrameJPEGAsync(rotationDegrees: Int = 0) async -> Data? {
        await Task.detached(priority: .userInitiated) { [weak self] in
            self?.captureCurrentFrameJPEG(rotationDegrees: rotationDegrees)
        }.value
    }

    /// On-demand hardware decode of the latest cached IDR/short-GOP into a crisp upright JPEG.
    /// Caps decode work so it completes in <20ms without starving the live `AVSampleBufferDisplayLayer`.
    func captureCurrentFrameJPEG(rotationDegrees: Int = 0) -> Data? {
        gopLock.lock()
        let fmt = latestGOPFormat
        let frames = latestGOPFrames
        gopLock.unlock()

        guard let formatDesc = fmt, !frames.isEmpty else { return nil }

        // If the GOP has grown long (>16 frames), decode just the clean IDR keyframe (`frames[0]`, <1s old)
        // so VideoToolbox finishes in ~8ms instead of competing with the live hardware renderer!
        let decodeSequence = frames.count <= 16 ? frames : [frames[0]]

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var vtOut: VTDecompressionSession?
        guard VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: formatDesc,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &vtOut
        ) == noErr, let vt = vtOut else {
            return nil
        }
        defer { VTDecompressionSessionInvalidate(vt) }

        var decodedPixelBuffer: CVPixelBuffer?
        for avcc in decodeSequence {
            guard let sb = createSampleBuffer(fromAVCC: avcc, formatDescription: formatDesc) else { continue }
            _ = VTDecompressionSessionDecodeFrame(
                vt,
                sampleBuffer: sb,
                flags: [],
                infoFlagsOut: nil
            ) { status, _, imageBuffer, _, _ in
                if status == noErr, let pb = imageBuffer {
                    decodedPixelBuffer = pb
                }
            }
        }

        guard let pixelBuffer = decodedPixelBuffer else { return nil }
        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let normRot = ((rotationDegrees % 360) + 360) % 360
        switch normRot {
        case 90:
            ciImage = ciImage.oriented(.right)
        case 180:
            ciImage = ciImage.oriented(.down)
        case 270:
            ciImage = ciImage.oriented(.left)
        default:
            break
        }
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        let uiImage = UIImage(cgImage: cgImage)
        return uiImage.jpegData(compressionQuality: 0.88)
    }

    // MARK: - POSIX UDP RTP / RTCP Receivers (Zero-Stall Novatek LIVE555 Mode)

    private func openUDPPairLocked() -> Bool {
        closeUDPPairLocked()
        // Rotate client UDP port pair across reconnects so LIVE555 never collides with a closing session!
        var attempts = 0
        var candidate = nextUDPPortCandidate
        while attempts < 200 {
            if candidate < 56_000 || candidate >= 56_400 {
                candidate = 56_000
            }
            let rtpPort = candidate
            let rtcpPort = candidate + 1
            candidate = (candidate + 2 >= 56_400) ? 56_000 : (candidate + 2)
            attempts += 1

            if let fd1 = createBoundUDPSocket(port: rtpPort) {
                if let fd2 = createBoundUDPSocket(port: rtcpPort) {
                    rtpSocketFD = fd1
                    rtcpSocketFD = fd2
                    clientRTPPort = rtpPort
                    clientRTCPPort = rtcpPort
                    nextUDPPortCandidate = candidate
                    startUDPReadSourcesLocked()
                    return true
                }
                Darwin.close(fd1)
            }
        }
        return false
    }

    private func createBoundUDPSocket(port: UInt16) -> Int32? {
        let fd = Darwin.socket(AF_INET, SOCK_DGRAM, IPPROTO_UDP)
        guard fd >= 0 else { return nil }

        var reuse: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var rcvBuf: Int32 = 524_288
        _ = setsockopt(fd, SOL_SOCKET, SO_RCVBUF, &rcvBuf, socklen_t(MemoryLayout<Int32>.size))

        // CRITICAL: Pin UDP socket strictly to Wi-Fi `en0` so punch packets and inbound RTP
        // continue flowing even after iOS switches the default route / status bar to 4G/5G!
        var en0Index = if_nametoindex("en0")
        if en0Index > 0 {
            _ = setsockopt(fd, IPPROTO_IP, IP_BOUND_IF, &en0Index, socklen_t(MemoryLayout<UInt32>.size))
        }

        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = port.bigEndian
        if let localIP = BWNovatekClient.localWiFiIPv4Address(),
           inet_pton(AF_INET, localIP, &addr.sin_addr) == 1 {
            // Bound directly to en0's 192.168.1.x interface address
        } else {
            addr.sin_addr = in_addr(s_addr: INADDR_ANY.bigEndian)
        }

        let bindRes = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        if bindRes == 0 {
            return fd
        }
        Darwin.close(fd)
        return nil
    }

    private func startUDPReadSourcesLocked() {
        let fd1 = rtpSocketFD
        if fd1 >= 0 {
            let src = DispatchSource.makeReadSource(fileDescriptor: fd1, queue: queue)
            src.setEventHandler { [weak self] in
                guard let self, self.rtpSocketFD >= 0 else { return }
                while true {
                    let count = self.udpReadScratch.withUnsafeMutableBytes { rawBuf -> Int in
                        guard let base = rawBuf.baseAddress else { return -1 }
                        return Darwin.recv(self.rtpSocketFD, base, rawBuf.count, 0)
                    }
                    if count <= 0 { break }
                    self.udpPacketsReceived += 1
                    let packet = Data(bytes: self.udpReadScratch, count: count)
                    self.handleRTPVideoPacketLocked(packet)
                }
            }
            src.setCancelHandler {
                Darwin.close(fd1)
            }
            src.resume()
            rtpReadSource = src
        }

        // Drain RTCP packets so iOS never emits ICMP Port Unreachable back to LIVE555!
        let fd2 = rtcpSocketFD
        if fd2 >= 0 {
            let src2 = DispatchSource.makeReadSource(fileDescriptor: fd2, queue: queue)
            src2.setEventHandler {
                var discard = [UInt8](repeating: 0, count: 2048)
                while true {
                    let n = discard.withUnsafeMutableBytes { rawBuf -> Int in
                        guard let base = rawBuf.baseAddress else { return -1 }
                        return Darwin.recv(fd2, base, rawBuf.count, 0)
                    }
                    if n <= 0 { break }
                }
            }
            src2.setCancelHandler {
                Darwin.close(fd2)
            }
            src2.resume()
            rtcpReadSource = src2
        }
    }

    private func sendUDPPunchPacket(fd: Int32, remoteHost: String, remotePort: UInt16) {
        guard fd >= 0, remotePort > 0 else { return }
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = remotePort.bigEndian
        guard inet_pton(AF_INET, remoteHost, &addr.sin_addr) == 1 else { return }

        var punch: [UInt8] = [0x80, 0x00, 0x00, 0x00]
        _ = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { sa in
                Darwin.sendto(fd, &punch, punch.count, 0, sa, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private func closeUDPPairLocked() {
        if let src = rtpReadSource {
            rtpSocketFD = -1
            rtpReadSource = nil
            src.cancel()
        } else if rtpSocketFD >= 0 {
            Darwin.close(rtpSocketFD)
            rtpSocketFD = -1
        }

        if let src2 = rtcpReadSource {
            rtcpSocketFD = -1
            rtcpReadSource = nil
            src2.cancel()
        } else if rtcpSocketFD >= 0 {
            Darwin.close(rtcpSocketFD)
            rtcpSocketFD = -1
        }
        clientRTPPort = 0
        clientRTCPPort = 0
    }

    // MARK: - RTSP Control Plane (DESCRIBE -> SETUP -> PLAY -> Keepalive -> TEARDOWN)

    private func sendDescribeLocked() {
        cseq += 1
        let req = "DESCRIBE \(rtspURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nAccept: application/sdp\r\n\r\n"
        sendTextLocked(req)
    }

    private func sendSetupLocked() {
        phase = .awaitingSetup
        cseq += 1
        if preferUDP && openUDPPairLocked() {
            let req = "SETUP \(videoControlURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nTransport: RTP/AVP;unicast;client_port=\(clientRTPPort)-\(clientRTCPPort)\r\n\r\n"
            sendTextLocked(req)
        } else {
            preferUDP = false
            DispatchQueue.main.async { self.transportModeLabel = "TCP" }
            let req = "SETUP \(videoControlURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n"
            sendTextLocked(req)
        }
    }

    private func sendPlayLocked() {
        guard let sid = sessionID else { return }
        phase = .awaitingPlay
        cseq += 1
        let req = "PLAY \(contentBase) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nSession: \(sid)\r\nRange: npt=0.000-\r\n\r\n"
        sendTextLocked(req)
    }

    private func sendKeepaliveLocked() {
        guard phase == .playing, let sid = sessionID else { return }
        cseq += 1
        let req = "OPTIONS \(contentBase) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nSession: \(sid)\r\n\r\n"
        sendTextLocked(req)
    }

    private func sendTextLocked(_ text: String) {
        guard let data = text.data(using: .utf8), let conn = connection else { return }
        conn.send(content: data, completion: .contentProcessed { _ in })
    }

    private func startTimersLocked() {
        keepaliveTimer?.cancel()
        let ka = DispatchSource.makeTimerSource(queue: queue)
        ka.schedule(deadline: .now() + 15, repeating: 15)
        ka.setEventHandler { [weak self] in
            self?.sendKeepaliveLocked()
        }
        ka.resume()
        keepaliveTimer = ka

        statsTimer?.cancel()
        let st = DispatchSource.makeTimerSource(queue: queue)
        st.schedule(deadline: .now() + 1, repeating: 1)
        st.setEventHandler { [weak self] in
            guard let self else { return }
            let fps = self.framesInCurrentSecond
            self.framesInCurrentSecond = 0
            let elapsed = self.streamStartDate.map { Int(Date().timeIntervalSince($0)) } ?? 0

            if self.phase == .playing {
                if fps > 0 {
                    self.consecutiveZeroFPSSeconds = 0
                } else if !self.hasReceivedFrame && elapsed >= 6 {
                    // Never spin forever on PLAY 200 (TCP/UDP) with zero video frames
                    self.teardownLocked(sendRTSPTeardown: true)
                    self.publishDiagnostic("PLAY 200 但 6 秒內無影像封包")
                    self.publishState(
                        .failed("已連上眼鏡但未收到影像封包（0 fps），請點「重連」重設鏡頭串流。"),
                        status: "未收到影像封包"
                    )
                    return
                } else if elapsed >= 3 {
                    self.consecutiveZeroFPSSeconds += 1
                    if self.consecutiveZeroFPSSeconds == 2 && self.hasDecodedFirstIDR {
                        // Proactively flush display layer in case audio/VT triggered silent stall
                        self.hasDecodedFirstIDR = false
                        DispatchQueue.main.async { [weak self] in
                            self?.displayLayer?.sampleBufferRenderer.flush()
                        }
                        self.publishDiagnostic("畫面短暫停格，已自動重置解碼圖層...")
                    } else if self.consecutiveZeroFPSSeconds == 6 && self.hasReceivedFrame {
                        self.publishDiagnostic("串流中斷 6 秒（0 fps），嘗試自動重連...")
                        if let cb = self.onStreamStalled {
                            DispatchQueue.main.async { cb() }
                        }
                    }
                }
            }

            DispatchQueue.main.async {
                self.currentFPS = fps
                self.elapsedSeconds = elapsed
            }
        }
        st.resume()
        statsTimer = st

        udpWatchdogWorkItem?.cancel()
        if preferUDP {
            let item = DispatchWorkItem { [weak self] in
                guard let self, self.phase == .playing, self.preferUDP, self.udpPacketsReceived == 0 else { return }
                // Automatic fallback to TCP interleaved if UDP was blocked
                self.publishDiagnostic("UDP 2.8s 0 封包 → 自動切換 TCP")
                self.start(host: self.host, port: self.port, path: self.path, useUDP: false)
            }
            udpWatchdogWorkItem = item
            queue.asyncAfter(deadline: .now() + 2.8, execute: item)
        }
    }

    private func teardownLocked(sendRTSPTeardown: Bool) {
        udpWatchdogWorkItem?.cancel()
        udpWatchdogWorkItem = nil
        handshakeWatchdogWorkItem?.cancel()
        handshakeWatchdogWorkItem = nil
        consecutiveZeroFPSSeconds = 0

        let oldConn = connection
        let oldSessionID = sessionID
        oldConn?.stateUpdateHandler = nil
        connection = nil

        if sendRTSPTeardown, let sid = oldSessionID, let conn = oldConn {
            cseq += 1
            let req = "TEARDOWN \(contentBase) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nSession: \(sid)\r\n\r\n"
            if let data = req.data(using: .utf8) {
                // Wait for TEARDOWN to actually flush onto Wi-Fi before closing TCP (cancel once only).
                let fallbackCancel = DispatchWorkItem {
                    conn.cancel()
                }
                conn.send(content: data, completion: .contentProcessed { _ in
                    fallbackCancel.cancel()
                    conn.cancel()
                })
                queue.asyncAfter(deadline: .now() + 0.25, execute: fallbackCancel)
            } else {
                conn.cancel()
            }
        } else {
            oldConn?.cancel()
        }

        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        statsTimer?.cancel()
        statsTimer = nil
        closeUDPPairLocked()

        phase = .idle
        sessionID = nil
        receiveBuffer.removeAll(keepingCapacity: false)
        readOffset = 0
        fuBuffer.removeAll(keepingCapacity: false)
        isAssemblingFU = false
        lastRTPSequence = nil
        accessUnitAVCC.removeAll(keepingCapacity: false)
        currentFrameIsIDR = false
        currentTimestamp = nil
        hasDecodedFirstIDR = false
        formatDescription = nil

        gopLock.lock()
        latestGOPFormat = nil
        latestGOPFrames.removeAll(keepingCapacity: false)
        gopLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    // MARK: - Zero-Copy TCP Interleaved ($) + RTSP Text Framing Loop

    private func receiveLoopLocked() {
        guard let conn = connection else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 131_072) { [weak self] data, _, isComplete, error in
            guard let self, self.connection === conn else { return }
            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.processBufferLocked()
            }
            if let error {
                if self.phase != .idle {
                    let wasHandshaking = (self.phase != .playing)
                    self.teardownLocked(sendRTSPTeardown: false)
                    let reason = "串流中斷：\(error.localizedDescription)"
                    if wasHandshaking, let cb = self.onHandshakeTimeout {
                        DispatchQueue.main.async { cb(reason) }
                    } else {
                        self.publishState(.failed(reason), status: "串流已中斷")
                    }
                }
                return
            }
            if isComplete {
                if self.phase != .idle {
                    let wasHandshaking = (self.phase != .playing)
                    self.teardownLocked(sendRTSPTeardown: false)
                    let reason = "眼鏡結束了 RTSP 串流連線"
                    if wasHandshaking, let cb = self.onHandshakeTimeout {
                        DispatchQueue.main.async { cb(reason) }
                    } else {
                        self.publishState(.failed(reason), status: "連線已結束")
                    }
                }
                return
            }
            if self.phase != .idle, self.connection === conn {
                self.receiveLoopLocked()
            }
        }
    }

    private func processBufferLocked() {
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        let rtspPrefix = Data("RTSP/".utf8)

        while readOffset < receiveBuffer.count {
            let remaining = receiveBuffer.count - readOffset
            let first = receiveBuffer[readOffset]

            // Case 1: RTSP Interleaved Binary Frame: `$` (0x24) + channel(1) + length(2) + payload
            if first == 0x24 {
                guard remaining >= 4 else { break }
                let channel = receiveBuffer[readOffset + 1]
                let len = (Int(receiveBuffer[readOffset + 2]) << 8) | Int(receiveBuffer[readOffset + 3])
                guard remaining >= 4 + len else { break }

                let payloadStart = readOffset + 4
                let payloadEnd = payloadStart + len
                readOffset = payloadEnd

                if channel == videoChannel && len >= 13 {
                    let payload = receiveBuffer.subdata(in: payloadStart..<payloadEnd)
                    handleRTPVideoPacketLocked(payload)
                }
                continue
            }

            // Case 2: RTSP Text Response (`RTSP/1.0 200 OK...`)
            if remaining >= 5 &&
               receiveBuffer[readOffset] == 0x52 && // R
               receiveBuffer[readOffset + 1] == 0x54 && // T
               receiveBuffer[readOffset + 2] == 0x53 && // S
               receiveBuffer[readOffset + 3] == 0x50 && // P
               receiveBuffer[readOffset + 4] == 0x2F {  // /
                let searchRange = readOffset..<receiveBuffer.count
                guard let sepRange = receiveBuffer.range(of: headerSep, in: searchRange) else { break }
                let headerData = receiveBuffer.subdata(in: readOffset..<sepRange.lowerBound)
                let headerText = String(decoding: headerData, as: UTF8.self)
                let contentLength = parseContentLength(from: headerText)
                let bodyEnd = sepRange.upperBound + contentLength
                guard bodyEnd <= receiveBuffer.count else { break }

                let bodyText = contentLength > 0
                    ? String(decoding: receiveBuffer.subdata(in: sepRange.upperBound..<bodyEnd), as: UTF8.self)
                    : ""
                readOffset = bodyEnd
                handleRTSPResponseLocked(headers: headerText, body: bodyText)
                continue
            }

            // Case 3: Resync forward to next `$` (0x24) or `RTSP/`
            let searchRange = (readOffset + 1)..<receiveBuffer.count
            let nextDollar = receiveBuffer[searchRange].firstIndex(of: 0x24)
            let nextRTSP = receiveBuffer.range(of: rtspPrefix, in: searchRange)?.lowerBound
            if let cut = [nextDollar, nextRTSP].compactMap({ $0 }).min() {
                readOffset = cut
            } else {
                // Keep at most 4 trailing bytes in case "RTSP/" spans packets
                if remaining > 4 {
                    readOffset = receiveBuffer.count - 4
                }
                break
            }
        }

        // Compact buffer in O(1) amortized fashion while guaranteeing startIndex == 0
        if readOffset >= receiveBuffer.count {
            receiveBuffer.removeAll(keepingCapacity: true)
            readOffset = 0
        } else if readOffset >= 65_536 {
            receiveBuffer = Data(receiveBuffer.dropFirst(readOffset))
            readOffset = 0
        }
    }

    private func handleRTSPResponseLocked(headers: String, body: String) {
        let firstLine = headers.components(separatedBy: "\r\n").first ?? ""
        if !firstLine.contains("200") {
            // If UDP SETUP was rejected (e.g. 461 Unsupported Transport), seamlessly retry with TCP!
            if phase == .awaitingSetup && preferUDP {
                publishDiagnostic("UDP SETUP 被拒(\(firstLine)) → 改用 TCP")
                closeUDPPairLocked()
                preferUDP = false
                sendSetupLocked()
                return
            }
            let wasHandshaking = (phase != .playing && phase != .idle)
            teardownLocked(sendRTSPTeardown: false)
            publishDiagnostic("RTSP 拒絕：\(firstLine)")
            let reason = "RTSP 伺服器回應異常：\(firstLine)"
            if wasHandshaking, let cb = onHandshakeTimeout {
                DispatchQueue.main.async { cb(reason) }
            } else {
                publishState(.failed(reason), status: firstLine)
            }
            return
        }

        switch phase {
        case .awaitingDescribe:
            if let cb = parseHeader("Content-Base", in: headers) {
                contentBase = cb
            }
            parseVideoSDP(body)
            publishDiagnostic("DESCRIBE 200✓ → 送出 SETUP")
            publishState(.connecting, status: "取得 H.264 SDP，建立串流通道...")
            sendSetupLocked()

        case .awaitingSetup:
            if let rawSession = parseHeader("Session", in: headers) {
                sessionID = rawSession.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces)
            }
            if let transport = parseHeader("Transport", in: headers) {
                if let range = transport.range(of: "interleaved=") {
                    let tail = transport[range.upperBound...]
                    let digits = tail.prefix(while: { $0.isNumber })
                    if let ch = UInt8(digits) {
                        videoChannel = ch
                    }
                } else if preferUDP, let range = transport.range(of: "server_port=") {
                    let tail = String(transport[range.upperBound...])
                    let portPart = tail.split(separator: ";").first.map(String.init) ?? tail
                    let parts = portPart.split(separator: "-").compactMap { UInt16($0.trimmingCharacters(in: .whitespaces)) }
                    if let srvRTP = parts.first {
                        sendUDPPunchPacket(fd: rtpSocketFD, remoteHost: host, remotePort: srvRTP)
                        if parts.count > 1 {
                            sendUDPPunchPacket(fd: rtcpSocketFD, remoteHost: host, remotePort: parts[1])
                        }
                    }
                }
            }
            publishDiagnostic(preferUDP ? "SETUP UDP:\(clientRTPPort)✓ → PLAY" : "SETUP TCP✓ → PLAY")
            sendPlayLocked()

        case .awaitingPlay:
            handshakeWatchdogWorkItem?.cancel()
            handshakeWatchdogWorkItem = nil
            phase = .playing
            streamStartDate = Date()
            startTimersLocked()
            publishDiagnostic(preferUDP ? "PLAY 200✓ (UDP:\(clientRTPPort))" : "PLAY 200✓ (TCP)")
            publishState(.streaming, status: "眼鏡即時串流中")

        case .playing, .idle:
            break
        }
    }

    private func parseVideoSDP(_ sdp: String) {
        let lines = sdp.replacingOccurrences(of: "\r\n", with: "\n").split(separator: "\n").map(String.init)
        var inVideoSection = false
        for line in lines {
            if line.hasPrefix("m=") {
                inVideoSection = line.hasPrefix("m=video")
                continue
            }
            guard inVideoSection else { continue }

            if line.hasPrefix("a=control:") {
                let ctrl = String(line.dropFirst("a=control:".count)).trimmingCharacters(in: .whitespaces)
                if ctrl.lowercased().hasPrefix("rtsp://") {
                    videoControlURL = ctrl
                } else {
                    let base = contentBase.hasSuffix("/") ? contentBase : contentBase + "/"
                    videoControlURL = base + ctrl
                }
            } else if line.contains("sprop-parameter-sets=") {
                if let range = line.range(of: "sprop-parameter-sets=") {
                    let rest = String(line[range.upperBound...])
                    let paramPart = rest.split(separator: ";").first.map(String.init) ?? rest
                    let sets = paramPart.split(separator: ",").map(String.init)
                    if sets.count >= 2,
                       let sps = Data(base64Encoded: sets[0].trimmingCharacters(in: .whitespacesAndNewlines)),
                       let pps = Data(base64Encoded: sets[1].trimmingCharacters(in: .whitespacesAndNewlines)) {
                        spsData = sps
                        ppsData = pps
                        rebuildFormatDescriptionIfReadyLocked()
                    }
                }
            }
        }
    }

    private func parseHeader(_ name: String, in headers: String) -> String? {
        let target = name.lowercased() + ":"
        for line in headers.components(separatedBy: "\r\n") {
            if line.lowercased().hasPrefix(target) {
                return String(line.dropFirst(target.count)).trimmingCharacters(in: .whitespaces)
            }
        }
        return nil
    }

    private func parseContentLength(from headers: String) -> Int {
        guard let val = parseHeader("Content-Length", in: headers),
              let n = Int(val) else { return 0 }
        return max(0, n)
    }

    // MARK: - RFC 6184 H.264 RTP Depacketizer

    private func handleRTPVideoPacketLocked(_ packet: Data) {
        guard packet.count >= 13 else { return }
        let b0 = packet[0]
        guard (b0 & 0xC0) == 0x80 else { return } // RTP v2

        let hasPadding = (b0 & 0x20) != 0
        let hasExtension = (b0 & 0x10) != 0
        let csrcCount = Int(b0 & 0x0F)
        let marker = (packet[1] & 0x80) != 0
        let seq = (UInt16(packet[2]) << 8) | UInt16(packet[3])
        let timestamp = (UInt32(packet[4]) << 24) | (UInt32(packet[5]) << 16) | (UInt32(packet[6]) << 8) | UInt32(packet[7])

        // If a UDP packet was dropped mid-FU-A, drop the partial fragment cleanly instead of feeding corrupt data
        if let prevSeq = lastRTPSequence, seq != prevSeq &+ 1 {
            if isAssemblingFU {
                isAssemblingFU = false
                fuBuffer.removeAll(keepingCapacity: true)
            }
        }
        lastRTPSequence = seq

        var offset = 12 + csrcCount * 4
        if hasExtension {
            guard packet.count >= offset + 4 else { return }
            let extWords = (Int(packet[offset + 2]) << 8) | Int(packet[offset + 3])
            offset += 4 + extWords * 4
        }

        var end = packet.count
        if hasPadding, end > offset {
            let padLen = Int(packet[end - 1])
            if padLen <= end - offset {
                end -= padLen
            }
        }
        guard end > offset else { return }

        if let prevTS = currentTimestamp, prevTS != timestamp, !accessUnitAVCC.isEmpty {
            flushAccessUnitLocked()
        }
        currentTimestamp = timestamp

        let nalPayload = packet.subdata(in: offset..<end)
        let nalHeader = nalPayload[0]
        let nalType = nalHeader & 0x1F

        switch nalType {
        case 1...23:
            isAssemblingFU = false
            appendNALULocked(nalPayload)

        case 24: // STAP-A
            isAssemblingFU = false
            var pos = 1
            while pos + 2 <= nalPayload.count {
                let unitLen = (Int(nalPayload[pos]) << 8) | Int(nalPayload[pos + 1])
                pos += 2
                guard unitLen > 0, pos + unitLen <= nalPayload.count else { break }
                appendNALULocked(nalPayload.subdata(in: pos..<(pos + unitLen)))
                pos += unitLen
            }

        case 28: // FU-A
            guard nalPayload.count >= 2 else { return }
            let fuIndicator = nalPayload[0]
            let fuHeader = nalPayload[1]
            let isStart = (fuHeader & 0x80) != 0
            let isEnd = (fuHeader & 0x40) != 0
            let reconstructedHeader = (fuIndicator & 0xE0) | (fuHeader & 0x1F)

            if isStart {
                fuBuffer.removeAll(keepingCapacity: true)
                fuBuffer.append(reconstructedHeader)
                if nalPayload.count > 2 {
                    fuBuffer.append(nalPayload.subdata(in: 2..<nalPayload.count))
                }
                isAssemblingFU = true
            } else if isAssemblingFU {
                if nalPayload.count > 2 {
                    fuBuffer.append(nalPayload.subdata(in: 2..<nalPayload.count))
                }
            }

            if isEnd && isAssemblingFU {
                isAssemblingFU = false
                appendNALULocked(fuBuffer)
                fuBuffer.removeAll(keepingCapacity: true)
            }

        default:
            break
        }

        if marker && !accessUnitAVCC.isEmpty {
            flushAccessUnitLocked()
        }
    }

    private func appendNALULocked(_ nalu: Data) {
        guard !nalu.isEmpty else { return }
        let naluType = nalu[0] & 0x1F
        if naluType == 7 { // SPS
            if spsData != nalu {
                spsData = nalu
                rebuildFormatDescriptionIfReadyLocked()
            }
            return
        }
        if naluType == 8 { // PPS
            if ppsData != nalu {
                ppsData = nalu
                rebuildFormatDescriptionIfReadyLocked()
            }
            return
        }
        if naluType == 5 {
            currentFrameIsIDR = true
        }
        // Only emit VCL slice NALUs (1 = non-IDR, 5 = IDR) into the AVCC access unit
        guard naluType == 1 || naluType == 5 else { return }

        var bigLen = UInt32(nalu.count).bigEndian
        withUnsafeBytes(of: &bigLen) { accessUnitAVCC.append(contentsOf: $0) }
        accessUnitAVCC.append(nalu)
    }

    private func rebuildFormatDescriptionIfReadyLocked() {
        guard let sps = spsData, let pps = ppsData else { return }

        var fmtOut: CMVideoFormatDescription?
        let status: OSStatus = sps.withUnsafeBytes { spsRaw in
            pps.withUnsafeBytes { ppsRaw in
                guard let spsPtr = spsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self),
                      let ppsPtr = ppsRaw.baseAddress?.assumingMemoryBound(to: UInt8.self) else {
                    return -1
                }
                let ptrs: [UnsafePointer<UInt8>] = [spsPtr, ppsPtr]
                let sizes: [Int] = [sps.count, pps.count]
                return ptrs.withUnsafeBufferPointer { pBuf in
                    sizes.withUnsafeBufferPointer { sBuf in
                        CMVideoFormatDescriptionCreateFromH264ParameterSets(
                            allocator: kCFAllocatorDefault,
                            parameterSetCount: 2,
                            parameterSetPointers: pBuf.baseAddress!,
                            parameterSetSizes: sBuf.baseAddress!,
                            nalUnitHeaderLength: 4,
                            formatDescriptionOut: &fmtOut
                        )
                    }
                }
            }
        }
        guard status == noErr, let fmt = fmtOut else { return }
        formatDescription = fmt

        let dims = CMVideoFormatDescriptionGetDimensions(fmt)
        DispatchQueue.main.async { [weak self] in
            self?.videoDimensionsText = "\(dims.width)×\(dims.height)"
        }
    }

    private func flushAccessUnitLocked() {
        let avcc = accessUnitAVCC
        let isIDR = currentFrameIsIDR
        accessUnitAVCC.removeAll(keepingCapacity: true)
        currentFrameIsIDR = false

        guard !avcc.isEmpty, let fmt = formatDescription else { return }
        if !hasDecodedFirstIDR {
            guard isIDR else { return }
            hasDecodedFirstIDR = true
        }

        // Cache compressed GOP frames in RAM (zero CPU/GPU decode work until snapshot is requested!)
        gopLock.lock()
        latestGOPFormat = fmt
        if isIDR {
            latestGOPFrames.removeAll(keepingCapacity: true)
        }
        if latestGOPFrames.count < 90 {
            latestGOPFrames.append(avcc)
        }
        gopLock.unlock()

        guard let sampleBuffer = createSampleBuffer(fromAVCC: avcc, formatDescription: fmt) else {
            return
        }

        framesInCurrentSecond += 1

        // Direct hardware rendering on Apple's media engine (AVSampleBufferDisplayLayer)
        if let renderer = displayLayer?.sampleBufferRenderer {
            if renderer.status == .failed || renderer.requiresFlushToResumeDecoding {
                renderer.flush()
                if !isIDR {
                    hasDecodedFirstIDR = false
                    return
                }
            }
            if renderer.isReadyForMoreMediaData {
                renderer.enqueue(sampleBuffer)
            }
        }
        if !hasReceivedFrame {
            DispatchQueue.main.async { [weak self] in
                self?.hasReceivedFrame = true
            }
        }
    }

    private func createSampleBuffer(fromAVCC avcc: Data, formatDescription fmt: CMVideoFormatDescription) -> CMSampleBuffer? {
        var blockBuffer: CMBlockBuffer?
        let length = avcc.count
        guard CMBlockBufferCreateWithMemoryBlock(
            allocator: kCFAllocatorDefault,
            memoryBlock: nil,
            blockLength: length,
            blockAllocator: kCFAllocatorDefault,
            customBlockSource: nil,
            offsetToData: 0,
            dataLength: length,
            flags: 0,
            blockBufferOut: &blockBuffer
        ) == kCMBlockBufferNoErr, let block = blockBuffer else {
            return nil
        }

        let copyStatus: OSStatus = avcc.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.baseAddress else { return -1 }
            return CMBlockBufferReplaceDataBytes(
                with: base,
                blockBuffer: block,
                offsetIntoDestination: 0,
                dataLength: length
            )
        }
        guard copyStatus == kCMBlockBufferNoErr else { return nil }

        var sampleBuffer: CMSampleBuffer?
        var sampleSize = length
        var timing = CMSampleTimingInfo(
            duration: .invalid,
            presentationTimeStamp: .zero,
            decodeTimeStamp: .invalid
        )
        guard CMSampleBufferCreateReady(
            allocator: kCFAllocatorDefault,
            dataBuffer: block,
            formatDescription: fmt,
            sampleCount: 1,
            sampleTimingEntryCount: 1,
            sampleTimingArray: &timing,
            sampleSizeEntryCount: 1,
            sampleSizeArray: &sampleSize,
            sampleBufferOut: &sampleBuffer
        ) == noErr, let sb = sampleBuffer else {
            return nil
        }

        if let attachments = CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: true) {
            let dict = unsafeBitCast(CFArrayGetValueAtIndex(attachments, 0), to: CFMutableDictionary.self)
            CFDictionarySetValue(
                dict,
                Unmanaged.passUnretained(kCMSampleAttachmentKey_DisplayImmediately).toOpaque(),
                Unmanaged.passUnretained(kCFBooleanTrue).toOpaque()
            )
        }
        return sb
    }

    private func publishState(_ newState: StreamState, status: String) {
        DispatchQueue.main.async {
            self.state = newState
            self.statusText = status
        }
    }

    private func publishDiagnostic(_ text: String) {
        DispatchQueue.main.async {
            self.diagnosticText = text
        }
    }
}

// MARK: - iPhone Live Camera Engine (Shared by Gemini Live Video + Dual-Source Live Viewfinder)

final class PhoneLiveCameraEngine: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var isRunning = false
    @Published private(set) var hasReceivedFrame = false
    @Published private(set) var isFrontCamera = false
    @Published private(set) var errorMessage: String?

    let session = AVCaptureSession()

    private let sessionQueue = DispatchQueue(label: "bw1300.phone.camera.session", qos: .userInitiated)
    private let videoQueue = DispatchQueue(label: "bw1300.phone.camera.video", qos: .userInitiated)
    private let frameLock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var videoOutput = AVCaptureVideoDataOutput()
    private var currentPosition: AVCaptureDevice.Position = .back
    private var latestJPEGData: Data?
    private var liveFrameCallback: ((Data) -> Void)?
    private var lastEncodedAt: TimeInterval = 0
    private var lastLiveEmittedAt: TimeInterval = 0
    private var didPublishFirstFrame = false

    func setLiveFrameHandler(_ handler: ((Data) -> Void)?) {
        frameLock.lock()
        liveFrameCallback = handler
        lastLiveEmittedAt = 0
        frameLock.unlock()
    }

    func start(front: Bool? = nil) {
        let targetPosition: AVCaptureDevice.Position = {
            if let front { return front ? .front : .back }
            return currentPosition
        }()

        let status = AVCaptureDevice.authorizationStatus(for: .video)
        switch status {
        case .authorized:
            startSessionOnQueue(position: targetPosition)
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                guard let self else { return }
                if granted {
                    self.startSessionOnQueue(position: targetPosition)
                } else {
                    DispatchQueue.main.async {
                        self.errorMessage = "尚未授權相機權限，請至 iOS「設定」開啟。"
                        self.isRunning = false
                    }
                }
            }
        default:
            DispatchQueue.main.async {
                self.errorMessage = "尚未授權相機權限，請至 iOS「設定」開啟。"
                self.isRunning = false
            }
        }
    }

    func stop() {
        frameLock.lock()
        liveFrameCallback = nil
        latestJPEGData = nil
        didPublishFirstFrame = false
        frameLock.unlock()

        sessionQueue.async { [weak self] in
            guard let self else { return }
            if self.session.isRunning {
                self.session.stopRunning()
            }
            DispatchQueue.main.async {
                self.isRunning = false
                self.hasReceivedFrame = false
            }
        }
    }

    func flipCamera() {
        let nextPosition: AVCaptureDevice.Position = (currentPosition == .back) ? .front : .back
        startSessionOnQueue(position: nextPosition)
    }

    func captureCurrentFrameJPEGAsync() async -> Data? {
        for _ in 0..<10 {
            frameLock.lock()
            let data = latestJPEGData
            frameLock.unlock()
            if let data, data.count > 1024 {
                return data
            }
            try? await Task.sleep(nanoseconds: 80_000_000)
        }
        return nil
    }

    private func startSessionOnQueue(position: AVCaptureDevice.Position) {
        sessionQueue.async { [weak self] in
            guard let self else { return }
            self.session.beginConfiguration()
            self.session.sessionPreset = .hd1280x720

            for input in self.session.inputs {
                self.session.removeInput(input)
            }

            guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: position)
                    ?? AVCaptureDevice.default(for: .video) else {
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.errorMessage = "找不到可用的 iPhone 相機鏡頭。"
                    self.isRunning = false
                }
                return
            }

            do {
                let input = try AVCaptureDeviceInput(device: device)
                if self.session.canAddInput(input) {
                    self.session.addInput(input)
                }
            } catch {
                self.session.commitConfiguration()
                DispatchQueue.main.async {
                    self.errorMessage = "無法啟動 iPhone 相機：\(error.localizedDescription)"
                    self.isRunning = false
                }
                return
            }

            if !self.session.outputs.contains(self.videoOutput) {
                self.videoOutput.videoSettings = [
                    kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
                ]
                self.videoOutput.alwaysDiscardsLateVideoFrames = true
                self.videoOutput.setSampleBufferDelegate(self, queue: self.videoQueue)
                if self.session.canAddOutput(self.videoOutput) {
                    self.session.addOutput(self.videoOutput)
                }
            }

            if let conn = self.videoOutput.connection(with: .video) {
                if conn.isVideoRotationAngleSupported(90) {
                    conn.videoRotationAngle = 90
                }
                if conn.isVideoMirroringSupported {
                    conn.isVideoMirrored = (position == .front)
                }
            }

            self.session.commitConfiguration()
            self.currentPosition = position

            if !self.session.isRunning {
                self.session.startRunning()
            }

            DispatchQueue.main.async {
                self.isFrontCamera = (position == .front)
                self.isRunning = self.session.isRunning
                self.errorMessage = nil
            }
        }
    }

    func captureOutput(
        _ output: AVCaptureOutput,
        didOutput sampleBuffer: CMSampleBuffer,
        from connection: AVCaptureConnection
    ) {
        let now = Date().timeIntervalSinceReferenceDate
        frameLock.lock()
        let needEncode = (now - lastEncodedAt) >= 0.65 || latestJPEGData == nil
        let callback = liveFrameCallback
        let shouldEmitLive = (callback != nil) && ((now - lastLiveEmittedAt) >= 1.0)
        frameLock.unlock()

        guard needEncode || shouldEmitLive else { return }
        guard let pixelBuffer = CMSampleBufferGetImageBuffer(sampleBuffer) else { return }

        var ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        let extent = ciImage.extent
        let maxSide = max(extent.width, extent.height)
        if maxSide > 960 {
            let scale = 960.0 / maxSide
            ciImage = ciImage.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        }

        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent),
              let jpeg = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.72) else {
            return
        }

        var notifyFirst = false
        frameLock.lock()
        latestJPEGData = jpeg
        lastEncodedAt = now
        if !didPublishFirstFrame {
            didPublishFirstFrame = true
            notifyFirst = true
        }
        let emitNow = (liveFrameCallback != nil) && ((now - lastLiveEmittedAt) >= 1.0)
        if emitNow {
            lastLiveEmittedAt = now
        }
        let activeCallback = liveFrameCallback
        frameLock.unlock()

        if notifyFirst {
            DispatchQueue.main.async {
                self.hasReceivedFrame = true
            }
        }

        if emitNow, let activeCallback {
            activeCallback(jpeg)
        }
    }
}

