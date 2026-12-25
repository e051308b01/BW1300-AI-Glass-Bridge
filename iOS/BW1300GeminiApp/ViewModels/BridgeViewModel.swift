import Foundation
import SwiftUI
import BW1300SharedCore

enum AppTab: Hashable {
    case sync
    case gallery
    case settings
}

@MainActor
final class BridgeViewModel: ObservableObject {
    let ble = GlassesBLEManager()
    let wifi = GlassesWiFiManager()
    let mediaStore = LocalMediaStore()
    let voice = VoiceAssistantService()
    private let novatek = BWNovatekClient()

    // Navigation & UI state
    @Published var selectedTab: AppTab = .sync
    @Published var activeRecordID: UUID?
    @Published var isPipelineBusy = false
    @Published var pipelineStatus = "就緒：可一鍵同步眼鏡照片並呼叫 Gemini"
    @Published var lastErrorMessage: String?
    @Published var glassesItems: [BWMediaItem] = []
    @Published var isAnalyzing = false
    @Published var isAsking = false
    @Published var isRunningOCR = false

    // Non-secret persisted preferences
    @Published var bleDevicePrefix: String {
        didSet { UserDefaults.standard.set(bleDevicePrefix, forKey: "bw1300.ios.blePrefix") }
    }
    @Published var fallbackSSID: String {
        didSet { UserDefaults.standard.set(fallbackSSID, forKey: "bw1300.ios.fallbackSSID") }
    }
    @Published var geminiModel: String {
        didSet { UserDefaults.standard.set(geminiModel, forKey: "bw1300.ios.geminiModel") }
    }
    @Published var geminiSystemPrompt: String {
        didSet { UserDefaults.standard.set(geminiSystemPrompt, forKey: "bw1300.ios.geminiSystemPrompt") }
    }
    @Published var autoLeaveWiFiAfterSync: Bool {
        didSet { UserDefaults.standard.set(autoLeaveWiFiAfterSync, forKey: "bw1300.ios.autoLeaveWiFi") }
    }
    @Published var autoSpeakAnswers: Bool {
        didSet { UserDefaults.standard.set(autoSpeakAnswers, forKey: "bw1300.ios.autoSpeak") }
    }
    @Published var attachOCRToGemini: Bool {
        didSet { UserDefaults.standard.set(attachOCRToGemini, forKey: "bw1300.ios.attachOCR") }
    }

    // Keychain presence indicators (actual secrets never stored in Published strings)
    @Published private(set) var hasGeminiAPIKey = false
    @Published private(set) var hasWiFiPassword = false

    init() {
        let d = UserDefaults.standard
        self.bleDevicePrefix = d.string(forKey: "bw1300.ios.blePrefix") ?? BW1300BLEConstants.defaultDevicePrefix
        self.fallbackSSID = d.string(forKey: "bw1300.ios.fallbackSSID") ?? "DH-wI-b294"
        let savedModel = d.string(forKey: "bw1300.ios.geminiModel")
        if let savedModel, !["gemini-2.5-flash", "gemini-2.0-flash", "gemini-2.5-pro"].contains(savedModel) {
            self.geminiModel = savedModel
        } else {
            self.geminiModel = BWGeminiConfiguration.defaultModel
        }
        self.geminiSystemPrompt = d.string(forKey: "bw1300.ios.geminiSystemPrompt")
            ?? BWGeminiConfiguration.defaultSystemInstruction
        self.autoLeaveWiFiAfterSync = d.object(forKey: "bw1300.ios.autoLeaveWiFi") as? Bool ?? true
        self.autoSpeakAnswers = d.object(forKey: "bw1300.ios.autoSpeak") as? Bool ?? true
        self.attachOCRToGemini = d.object(forKey: "bw1300.ios.attachOCR") as? Bool ?? true
        refreshKeychainFlags()
    }

    func refreshKeychainFlags() {
        hasGeminiAPIKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        ) != nil
        hasWiFiPassword = KeychainStore.read(
            service: KeychainSecretKey.wifiService,
            account: KeychainSecretKey.wifiAccount
        ) != nil
    }

    func saveGeminiAPIKey(_ key: String) throws {
        try KeychainStore.save(key, service: KeychainSecretKey.geminiService, account: KeychainSecretKey.geminiAccount)
        refreshKeychainFlags()
    }

    func clearGeminiAPIKey() {
        KeychainStore.delete(service: KeychainSecretKey.geminiService, account: KeychainSecretKey.geminiAccount)
        refreshKeychainFlags()
    }

    func saveWiFiPassword(_ password: String) throws {
        try KeychainStore.save(password, service: KeychainSecretKey.wifiService, account: KeychainSecretKey.wifiAccount)
        refreshKeychainFlags()
    }

    func clearWiFiPassword() {
        KeychainStore.delete(service: KeychainSecretKey.wifiService, account: KeychainSecretKey.wifiAccount)
        refreshKeychainFlags()
    }

    // MARK: - BLE & Wi-Fi Actions

    func checkBattery() async {
        lastErrorMessage = nil
        do {
            try await ble.queryBattery(devicePrefix: bleDevicePrefix)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    /// Wakes glasses Wi-Fi via BLE 0x39 without calling NEHotspotConfigurationManager.
    /// Ideal for Personal Team signing: wake AP -> join in iOS Settings -> read media list.
    func wakeGlassesWiFiOnly() async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        pipelineStatus = "正在透過 BLE 喚醒眼鏡 Wi-Fi..."
        defer { isPipelineBusy = false }

        do {
            let ssid = try await ble.wakeWiFiAP(devicePrefix: bleDevicePrefix, fallbackSSID: fallbackSSID)
            pipelineStatus = "眼鏡 Wi-Fi 已開啟（SSID：\(ssid)）！請到 iOS 設定連上後再按「直接讀取眼鏡清單」。"
        } catch {
            lastErrorMessage = error.localizedDescription
            pipelineStatus = "喚醒眼鏡 Wi-Fi 失敗：\(error.localizedDescription)"
        }
    }

    func wakeAndJoinGlassesWiFi() async throws -> String {
        pipelineStatus = "步驟 1/4：透過 BLE 喚醒眼鏡 Wi-Fi..."
        let ssid = try await ble.wakeWiFiAP(devicePrefix: bleDevicePrefix, fallbackSSID: fallbackSSID)
        pipelineStatus = "步驟 2/4：加入眼鏡 Wi-Fi（\(ssid)）..."
        try await wifi.requestJoinGlasses(ssid: ssid)
        // Brief pause for DHCP lease on 192.168.1.x
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        return ssid
    }

    func fetchGlassesMediaList() async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        pipelineStatus = "正在讀取眼鏡媒體清單（192.168.1.254）..."
        defer { isPipelineBusy = false }

        do {
            let items = try await novatek.fetchMediaList()
            glassesItems = items.reversed()
            let photoCount = items.filter { $0.kind == .photo }.count
            pipelineStatus = "已讀取 \(items.count) 個媒體（其中 \(photoCount) 張照片）"
        } catch {
            lastErrorMessage = error.localizedDescription
            pipelineStatus = "讀取清單失敗（請確認 iPhone 已連上眼鏡 Wi-Fi）"
        }
    }

    /// Headline workflow: Wake Wi-Fi -> Join -> Download latest verified JPG -> Leave Wi-Fi -> Gemini Analyze.
    func syncLatestPhotoAndAnalyzeWithGemini() async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        defer { isPipelineBusy = false }

        var joinedSSID: String?
        do {
            let ssid = try await wakeAndJoinGlassesWiFi()
            joinedSSID = ssid

            pipelineStatus = "步驟 3/4：讀取清單並下載最新照片..."
            let items = try await novatek.fetchMediaList()
            glassesItems = items.reversed()

            let photos = items.filter { $0.kind == .photo }
            guard let latest = photos.last else {
                pipelineStatus = "眼鏡目前沒有 JPG 照片。"
                return
            }

            let record: StoredMediaRecord
            if let existing = mediaStore.existingRecord(matching: latest) {
                record = existing
                pipelineStatus = "最新照片 \(latest.name) 已存在本機快取。"
            } else {
                let (data, evidence) = try await novatek.downloadMedia(latest)
                record = try mediaStore.saveDownloadedPhoto(item: latest, data: data, evidence: evidence)
                pipelineStatus = "已安全下載並驗證 \(latest.name)（\(evidence.bytes) bytes）。"
            }

            if autoLeaveWiFiAfterSync, let activeSSID = joinedSSID {
                pipelineStatus = "步驟 4/4：中斷眼鏡 Wi-Fi 以恢復網路並呼叫 Gemini..."
                try? await wifi.requestLeaveGlasses(ssid: activeSSID)
                joinedSSID = nil
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }

            activeRecordID = record.id
            selectedTab = .gallery

            if hasGeminiAPIKey {
                await analyzeRecordWithGemini(record.id, speakResult: autoSpeakAnswers)
                pipelineStatus = "完成：已同步 \(record.name) 並完成 Gemini 分析。"
            } else {
                pipelineStatus = "已同步 \(record.name)！請先到「設定」填入 Gemini API Key 即可分析。"
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            pipelineStatus = "同步流程中斷：\(error.localizedDescription)"
            if autoLeaveWiFiAfterSync, let activeSSID = joinedSSID {
                try? await wifi.requestLeaveGlasses(ssid: activeSSID)
            }
        }
    }

    func downloadSingleGlassesPhoto(_ item: BWMediaItem) async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        pipelineStatus = "正在下載 \(item.name)..."
        defer { isPipelineBusy = false }

        do {
            let (data, evidence) = try await novatek.downloadMedia(item)
            let record = try mediaStore.saveDownloadedPhoto(item: item, data: data, evidence: evidence)
            pipelineStatus = "已下載 \(record.name) 至本機快取。"
            activeRecordID = record.id
        } catch {
            lastErrorMessage = error.localizedDescription
            pipelineStatus = "下載失敗：\(error.localizedDescription)"
        }
    }

    func leaveActiveGlassesWiFi() async {
        let target = wifi.activeGlassesSSID ?? ble.discoveredSSID ?? fallbackSSID
        try? await wifi.requestLeaveGlasses(ssid: target)
        pipelineStatus = "已請求離開眼鏡 Wi-Fi（\(target)）。"
    }

    // MARK: - Local Import, OCR & Gemini Actions

    func importPhotoData(_ data: Data, suggestedName: String = "Imported_Photo.jpg") {
        lastErrorMessage = nil
        do {
            let record = try mediaStore.saveImportedPhoto(name: suggestedName, data: data)
            activeRecordID = record.id
            selectedTab = .gallery
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func runOCR(for recordID: UUID) async {
        guard !isRunningOCR,
              let record = mediaStore.records.first(where: { $0.id == recordID }),
              let data = mediaStore.imageData(for: record) else { return }
        isRunningOCR = true
        lastErrorMessage = nil
        defer { isRunningOCR = false }

        do {
            let rows = try await VisionOCRService.recognizeText(from: data)
            mediaStore.updateOCR(rows.map(\.text), for: recordID)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func analyzeRecordWithGemini(_ recordID: UUID, speakResult: Bool = false) async {
        guard !isAnalyzing,
              let record = mediaStore.records.first(where: { $0.id == recordID }),
              let data = mediaStore.imageData(for: record) else { return }
        isAnalyzing = true
        lastErrorMessage = nil
        defer { isAnalyzing = false }

        do {
            let client = try makeGeminiClient()
            let analysis = try await client.analyze(
                imageData: data,
                mediaID: record.remotePath ?? record.name
            )
            mediaStore.updateAnalysis(analysis, for: recordID)
            if speakResult {
                voice.speak(analysis.observedDescription)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func askGemini(for recordID: UUID, question: String) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isAsking, !trimmed.isEmpty,
              let record = mediaStore.records.first(where: { $0.id == recordID }),
              let data = mediaStore.imageData(for: record) else { return }

        isAsking = true
        lastErrorMessage = nil
        defer { isAsking = false }

        do {
            let client = try makeGeminiClient()
            let ocrHints = attachOCRToGemini ? record.ocrLines : []
            let reply = try await client.ask(
                imageData: data,
                question: trimmed,
                history: record.chatHistory,
                ocrContext: ocrHints
            )
            mediaStore.appendChatTurns(
                [
                    BWGeminiChatTurn(role: .user, text: trimmed),
                    BWGeminiChatTurn(role: .model, text: reply)
                ],
                for: recordID
            )
            if autoSpeakAnswers {
                voice.speak(reply)
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    private func makeGeminiClient() throws -> BWGeminiClient {
        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        ) else {
            throw BWGeminiError.missingAPIKey
        }
        let config = BWGeminiConfiguration(
            apiKey: apiKey,
            model: geminiModel,
            systemInstruction: geminiSystemPrompt
        )
        return BWGeminiClient(configuration: config)
    }
}
