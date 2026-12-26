import Foundation
import NetworkExtension
import Network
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
    @Published var videoDimensionsText: String = ""
    @Published var currentFPS: Int = 0
    @Published var elapsedSeconds: Int = 0
    @Published var hasReceivedFrame: Bool = false

    /// Attached by the SwiftUI `UIViewRepresentable` display layer host.
    weak var displayLayer: AVSampleBufferDisplayLayer?

    private enum RTSPPhase {
        case idle
        case awaitingDescribe
        case awaitingSetup
        case awaitingPlay
        case playing
    }

    private let queue = DispatchQueue(label: "bw1300.rtsp.live.engine", qos: .userInteractive)
    private let pixelLock = NSLock()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private var connection: NWConnection?
    private var keepaliveTimer: DispatchSourceTimer?
    private var statsTimer: DispatchSourceTimer?
    private var phase: RTSPPhase = .idle

    private var host: String = BWNovatekClient.defaultGatewayHost
    private var port: UInt16 = 554
    private var rtspURL: String = "rtsp://192.168.1.254/xxx.mov"
    private var contentBase: String = "rtsp://192.168.1.254/xxx.mov"
    private var videoControlURL: String = "rtsp://192.168.1.254/xxx.mov/track1"
    private var sessionID: String?
    private var videoChannel: UInt8 = 0
    private var cseq: Int = 0
    private var receiveBuffer = Data()

    // H.264 RFC 6184 depacketization & VideoToolbox state
    private var spsData: Data?
    private var ppsData: Data?
    private var formatDescription: CMVideoFormatDescription?
    private var decompressionSession: VTDecompressionSession?
    private var latestPixelBuffer: CVPixelBuffer?

    private var fuBuffer = Data()
    private var isAssemblingFU = false
    private var accessUnitAVCC = Data()
    private var currentFrameIsIDR = false
    private var currentTimestamp: UInt32?
    private var hasDecodedFirstIDR = false

    private var framesInCurrentSecond: Int = 0
    private var streamStartDate: Date?

    deinit {
        stop()
    }

    func start(host: String = BWNovatekClient.defaultGatewayHost, port: UInt16 = 554, path: String = "/xxx.mov") {
        let normalizedPath = path.hasPrefix("/") ? path : "/\(path)"
        let authority = port == 554 ? host : "\(host):\(port)"
        let urlString = "rtsp://\(authority)\(normalizedPath)"

        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked(sendRTSPTeardown: false)

            self.host = host
            self.port = port
            self.rtspURL = urlString
            self.contentBase = urlString
            self.videoControlURL = urlString
            self.phase = .awaitingDescribe
            self.cseq = 0
            self.receiveBuffer.removeAll(keepingCapacity: true)
            self.spsData = nil
            self.ppsData = nil
            self.hasDecodedFirstIDR = false
            self.framesInCurrentSecond = 0
            self.streamStartDate = nil

            self.publishState(.connecting, status: "正在連線眼鏡 RTSP 串流...")

            let params = NWParameters.tcp
            params.requiredInterfaceType = .wifi
            let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port(integerLiteral: 554)
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            self.connection = conn

            conn.stateUpdateHandler = { [weak self] newState in
                guard let self else { return }
                switch newState {
                case .ready:
                    self.publishState(.connecting, status: "已連上眼鏡，正在協商 H.264 串流...")
                    self.sendDescribeLocked()
                    self.receiveLoopLocked()
                case .waiting(let err):
                    self.publishState(.connecting, status: "等待眼鏡 Wi-Fi 回應（\(err.localizedDescription)）...")
                case .failed(let err):
                    self.publishState(.failed("RTSP 連線失敗：\(err.localizedDescription)"), status: "連線失敗")
                    self.teardownLocked(sendRTSPTeardown: false)
                default:
                    break
                }
            }

            conn.start(queue: self.queue)
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.teardownLocked(sendRTSPTeardown: true)
            self.publishState(.idle, status: "已停止預覽")
            DispatchQueue.main.async {
                self.currentFPS = 0
                self.elapsedSeconds = 0
                self.hasReceivedFrame = false
                self.videoDimensionsText = ""
            }
        }
    }

    /// Captures the latest hardware-decoded live video frame as a crisp JPEG (0.90 quality).
    func captureCurrentFrameJPEG() -> Data? {
        pixelLock.lock()
        let pb = latestPixelBuffer
        pixelLock.unlock()

        guard let pixelBuffer = pb else { return nil }
        let ciImage = CIImage(cvPixelBuffer: pixelBuffer)
        guard let cgImage = ciContext.createCGImage(ciImage, from: ciImage.extent) else {
            return nil
        }
        let uiImage = UIImage(cgImage: cgImage)
        return uiImage.jpegData(compressionQuality: 0.90)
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
        let req = "SETUP \(videoControlURL) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nTransport: RTP/AVP/TCP;unicast;interleaved=0-1\r\n\r\n"
        sendTextLocked(req)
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
        ka.schedule(deadline: .now() + 25, repeating: 25)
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
            DispatchQueue.main.async {
                self.currentFPS = fps
                self.elapsedSeconds = elapsed
            }
        }
        st.resume()
        statsTimer = st
    }

    private func teardownLocked(sendRTSPTeardown: Bool) {
        if sendRTSPTeardown, let sid = sessionID, let conn = connection {
            cseq += 1
            let req = "TEARDOWN \(contentBase) RTSP/1.0\r\nCSeq: \(cseq)\r\nUser-Agent: BW1300Bridge/1.0\r\nSession: \(sid)\r\n\r\n"
            if let data = req.data(using: .utf8) {
                conn.send(content: data, completion: .contentProcessed { _ in })
            }
        }
        keepaliveTimer?.cancel()
        keepaliveTimer = nil
        statsTimer?.cancel()
        statsTimer = nil

        connection?.stateUpdateHandler = nil
        connection?.cancel()
        connection = nil
        phase = .idle
        sessionID = nil
        receiveBuffer.removeAll(keepingCapacity: false)
        fuBuffer.removeAll(keepingCapacity: false)
        isAssemblingFU = false
        accessUnitAVCC.removeAll(keepingCapacity: false)
        currentFrameIsIDR = false
        currentTimestamp = nil
        hasDecodedFirstIDR = false

        if let vt = decompressionSession {
            VTDecompressionSessionInvalidate(vt)
            decompressionSession = nil
        }
        formatDescription = nil
        pixelLock.lock()
        latestPixelBuffer = nil
        pixelLock.unlock()

        DispatchQueue.main.async { [weak self] in
            self?.displayLayer?.sampleBufferRenderer.flush(removingDisplayedImage: true, completionHandler: nil)
        }
    }

    // MARK: - Unified TCP Interleaved ($) + RTSP Text Framing Loop

    private func receiveLoopLocked() {
        guard let conn = connection else { return }
        conn.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] data, _, isComplete, error in
            guard let self else { return }
            if let data, !data.isEmpty {
                self.receiveBuffer.append(data)
                self.processBufferLocked()
            }
            if let error {
                if self.phase != .idle {
                    self.publishState(.failed("串流中斷：\(error.localizedDescription)"), status: "串流已中斷")
                    self.teardownLocked(sendRTSPTeardown: false)
                }
                return
            }
            if isComplete {
                if self.phase != .idle {
                    self.publishState(.failed("眼鏡結束了 RTSP 串流連線"), status: "連線已結束")
                    self.teardownLocked(sendRTSPTeardown: false)
                }
                return
            }
            if self.phase != .idle {
                self.receiveLoopLocked()
            }
        }
    }

    private func processBufferLocked() {
        let headerSep = Data([0x0D, 0x0A, 0x0D, 0x0A]) // \r\n\r\n
        let rtspPrefix = Data("RTSP/".utf8)

        while !receiveBuffer.isEmpty {
            let first = receiveBuffer[receiveBuffer.startIndex]

            // Case 1: RTSP Interleaved Binary Frame: `$` (0x24) + channel(1) + length(2) + payload
            if first == 0x24 {
                guard receiveBuffer.count >= 4 else { return }
                let s = receiveBuffer.startIndex
                let channel = receiveBuffer[s + 1]
                let len = (Int(receiveBuffer[s + 2]) << 8) | Int(receiveBuffer[s + 3])
                guard receiveBuffer.count >= 4 + len else { return }

                let payload = receiveBuffer.subdata(in: (s + 4)..<(s + 4 + len))
                receiveBuffer.removeSubrange(s..<(s + 4 + len))

                if channel == videoChannel {
                    handleRTPVideoPacketLocked(payload)
                }
                continue
            }

            // Case 2: RTSP Text Response (`RTSP/1.0 200 OK...`)
            if receiveBuffer.count >= 5,
               receiveBuffer.prefix(5) == rtspPrefix {
                guard let sepRange = receiveBuffer.range(of: headerSep) else { return }
                let headerData = receiveBuffer.subdata(in: receiveBuffer.startIndex..<sepRange.lowerBound)
                let headerText = String(decoding: headerData, as: UTF8.self)
                let contentLength = parseContentLength(from: headerText)
                let totalLen = receiveBuffer.distance(from: receiveBuffer.startIndex, to: sepRange.upperBound) + contentLength
                guard receiveBuffer.count >= totalLen else { return }

                let bodyStart = sepRange.upperBound
                let bodyEnd = receiveBuffer.index(bodyStart, offsetBy: contentLength)
                let bodyText = contentLength > 0
                    ? String(decoding: receiveBuffer.subdata(in: bodyStart..<bodyEnd), as: UTF8.self)
                    : ""
                receiveBuffer.removeSubrange(receiveBuffer.startIndex..<bodyEnd)

                handleRTSPResponseLocked(headers: headerText, body: bodyText)
                continue
            }

            // Case 3: Resync forward to next `$` (0x24) or `RTSP/`
            let nextDollar = receiveBuffer.dropFirst().firstIndex(of: 0x24)
            let nextRTSP = receiveBuffer.dropFirst().range(of: rtspPrefix)?.lowerBound
            if let cut = [nextDollar, nextRTSP].compactMap({ $0 }).min() {
                receiveBuffer.removeSubrange(receiveBuffer.startIndex..<cut)
            } else {
                // Keep up to 4 trailing bytes in case "RTSP/" spans packets
                if receiveBuffer.count > 4 {
                    receiveBuffer.removeFirst(receiveBuffer.count - 4)
                }
                return
            }
        }
    }

    private func handleRTSPResponseLocked(headers: String, body: String) {
        let firstLine = headers.components(separatedBy: "\r\n").first ?? ""
        guard firstLine.contains("200") else {
            publishState(.failed("RTSP 伺服器回應異常：\(firstLine)"), status: firstLine)
            teardownLocked(sendRTSPTeardown: false)
            return
        }

        switch phase {
        case .awaitingDescribe:
            if let cb = parseHeader("Content-Base", in: headers) {
                contentBase = cb
            }
            parseVideoSDP(body)
            publishState(.connecting, status: "取得 H.264 SDP，建立串流通道...")
            sendSetupLocked()

        case .awaitingSetup:
            if let rawSession = parseHeader("Session", in: headers) {
                sessionID = rawSession.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces)
            }
            if let transport = parseHeader("Transport", in: headers),
               let range = transport.range(of: "interleaved=") {
                let tail = transport[range.upperBound...]
                let digits = tail.prefix(while: { $0.isNumber })
                if let ch = UInt8(digits) {
                    videoChannel = ch
                }
            }
            sendPlayLocked()

        case .awaitingPlay:
            phase = .playing
            streamStartDate = Date()
            startTimersLocked()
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
                        rebuildDecoderIfReadyLocked()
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
        let timestamp = (UInt32(packet[4]) << 24) | (UInt32(packet[5]) << 16) | (UInt32(packet[6]) << 8) | UInt32(packet[7])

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
                rebuildDecoderIfReadyLocked()
            }
            return
        }
        if naluType == 8 { // PPS
            if ppsData != nalu {
                ppsData = nalu
                rebuildDecoderIfReadyLocked()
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

    private func rebuildDecoderIfReadyLocked() {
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

        if let oldVT = decompressionSession {
            VTDecompressionSessionInvalidate(oldVT)
            decompressionSession = nil
        }

        let attrs: [CFString: Any] = [
            kCVPixelBufferPixelFormatTypeKey: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey: [:] as [String: Any]
        ]
        var vtOut: VTDecompressionSession?
        if VTDecompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            formatDescription: fmt,
            decoderSpecification: nil,
            imageBufferAttributes: attrs as CFDictionary,
            outputCallback: nil,
            decompressionSessionOut: &vtOut
        ) == noErr {
            decompressionSession = vtOut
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

        guard let sampleBuffer = createSampleBuffer(fromAVCC: avcc, formatDescription: fmt) else {
            return
        }

        framesInCurrentSecond += 1

        // 1. Hardware render directly into AVSampleBufferDisplayLayer (zero-copy, ultra-low latency)
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if let renderer = self.displayLayer?.sampleBufferRenderer {
                if renderer.status == .failed {
                    renderer.flush()
                }
                if renderer.isReadyForMoreMediaData {
                    renderer.enqueue(sampleBuffer)
                }
            }
            if !self.hasReceivedFrame {
                self.hasReceivedFrame = true
            }
        }

        // 2. Hardware decode latest frame into CVPixelBuffer for instant HD snapshots
        if let vt = decompressionSession {
            _ = VTDecompressionSessionDecodeFrame(
                vt,
                sampleBuffer: sampleBuffer,
                flags: [],
                infoFlagsOut: nil
            ) { [weak self] decodeStatus, _, imageBuffer, _, _ in
                guard let self, decodeStatus == noErr, let pb = imageBuffer else { return }
                self.pixelLock.lock()
                self.latestPixelBuffer = pb
                self.pixelLock.unlock()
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
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30),
            presentationTimeStamp: now,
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
}

