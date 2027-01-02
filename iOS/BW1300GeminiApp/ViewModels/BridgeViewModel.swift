import Foundation
import SwiftUI
import BW1300SharedCore

import UIKit
import AVFoundation

enum AppTab: Hashable {
    case sync
    case pet
    case gallery
    case settings
}

enum PetTabMode: String, CaseIterable, Identifiable {
    case companion
    case explorer

    var id: String { rawValue }
}

enum SyncStage: Equatable {
    case idle
    case wakingWiFi
    case waitingForWiFi(ssid: String)
    case syncing(detail: String)
    case completed(downloadedCount: Int, latestRecordID: UUID?)
}

@MainActor
final class BridgeViewModel: ObservableObject {
    let ble = GlassesBLEManager.shared
    let wifi = GlassesWiFiManager()
    let rtspEngine = GlassesRTSPLiveEngine()
    let phoneCamera = PhoneLiveCameraEngine()
    let mediaStore = LocalMediaStore()
    let explorer = ExplorerLocationManager()
    let voice = VoiceAssistantService()
    let liveVoice = GeminiLiveVoiceEngine()
    let liveTranslate = GeminiLiveTranslateEngine()
    let interpreter = LiveInterpreterEngine()
    let appleLocal = AppleLocalInterpreter()
    private let novatek = BWNovatekClient()

    // Navigation & UI state
    @Published var selectedTab: AppTab = .sync
    @Published var activeRecordID: UUID?
    @Published var syncStage: SyncStage = .idle
    @Published var isOnGlassesWiFi = false
    @Published var isPipelineBusy = false
    @Published var pipelineStatus = "戴上眼鏡後會自動連上藍牙；點綠色按鈕或按眼鏡拍照鍵即可問 Gemini"
    @Published var lastErrorMessage: String?
    @Published var glassesItems: [BWMediaItem] = []
    @Published var isAnalyzing = false
    @Published var isAsking = false
    @Published var isRunningOCR = false
    @Published var isSavingToPhotos = false
    @Published var photoSaveFeedback: String?

    // Pure voice/text Gemini assistant & quick phone camera-to-Gemini
    @Published var showVoiceAssistant = false {
        didSet { if !showVoiceAssistant && oldValue { invalidateVoiceRequest() } }
    }
    private var voiceRequestGeneration = UUID()
    private var rtspQuestionGeneration = UUID()
    private var interpreterGeneration = UUID()
    private var interpreterPlaybackOrder: [UUID] = []
    private var interpreterPlaybackReady: [UUID: String] = [:]

    private func invalidateVoiceRequest() {
        voiceRequestGeneration = UUID()
        isVoiceAsking = false
    }

    private func invalidateRTSPQuestion() {
        rtspQuestionGeneration = UUID()
        isLiveRTSPAsking = false
    }

    private func invalidateInterpreterRequests() {
        interpreterGeneration = UUID()
        interpreterPlaybackOrder.removeAll()
        interpreterPlaybackReady.removeAll()
        for index in interpreterSegments.indices where interpreterSegments[index].isTranslating {
            interpreterSegments[index].isTranslating = false
        }
        interpreter.stopSpeaking()
    }
    @Published var showQuickCamera = false
    @Published var activeVoiceSessionID: UUID?
    @Published var voiceChatHistory: [BWGeminiChatTurn] = []
    @Published var isVoiceAsking = false

    // Simultaneous Interpretation (Gemini 4 Live Translate + Legacy Fallback, standalone without glasses)
    @Published var showInterpreter = false
    @Published var interpreterSegments: [InterpreterSegment] = []
    @Published var interpreterMuted = false
    @Published var interpreterError: String?
    @Published var suggestLegacyInterpreterFallback = false
    @Published var interpreterSaveNotice: String?
    @Published var isSummarizingInterpreter = false
    @Published var interpreterSummary: String?

    // VIVEE Pocket AI Companion (integrated with BW1300 glasses)
    @Published var viveeState: VIVEEPetState {
        didSet {
            if let encoded = try? JSONEncoder().encode(viveeState) {
                UserDefaults.standard.set(encoded, forKey: "bw1300.ios.viveeStateJSON")
            }
        }
    }
    @Published var viveeMood: VIVEEMood = .normal
    @Published var viveeBubble: String = ""
    @Published var viveeChatHistory: [BWGeminiChatTurn] = []
    @Published var isVIVEETalking = false
    @Published var isVIVEELiveActive = false
    @Published var viveeHeartBurstID: Int = 0
    @Published var viveeError: String?
    private var viveeMoodResetTask: Task<Void, Never>?

    // Experimental direct glasses live-view / remote shutter / BLE AA15 direct photo
    @Published var showRTSPLivePreview = false
    @Published var livePreviewUsePhoneCamera = false

    // R9 MapKit Explorer UI state
    @Published var petSubMode: PetTabMode = .companion
    @Published var showExplorerMap = false
    @Published var explorerAIMission: String?
    @Published var isExplorerAIThinking = false
    @Published var rtspSnapshotFeedback: String?
    @Published var isLiveRTSPAsking = false
    @Published var liveRTSPLastQuestion: String?
    @Published var liveRTSPLastReply: String?
    @Published var liveRTSPLastError: String?
    @Published var liveRTSPChatHistory: [BWGeminiChatTurn] = []
    @Published var liveRTSPTransportBadge: String?
    @Published var isLiveRTSPProactiveEnabled = false
    @Published var isCapturingBLEPhoto = false
    @Published var isLiveLooking = false
    @Published var liveCameraProbeReport: String?

    private var wifiPollTask: Task<Void, Never>?
    private var rtspAutoResetAttempted = false
    private var rtspConnectTaskID: UUID?
    private var liveRTSPProactiveTask: Task<Void, Never>?
    private var liveHotspotIdleShutoffTask: Task<Void, Never>?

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
    /// Default false so Free Personal Team signing works seamlessly without Hotspot entitlement errors.
    @Published var useHotspotAutoJoin: Bool {
        didSet { UserDefaults.standard.set(useHotspotAutoJoin, forKey: "bw1300.ios.useHotspotAutoJoin") }
    }
    @Published var autoDownloadOnWiFiDetected: Bool {
        didSet { UserDefaults.standard.set(autoDownloadOnWiFiDetected, forKey: "bw1300.ios.autoDownloadOnWiFi") }
    }
    @Published var autoSaveToPhotosLibrary: Bool {
        didSet { UserDefaults.standard.set(autoSaveToPhotosLibrary, forKey: "bw1300.ios.autoSaveToPhotos") }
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
    @Published var enableGoogleSearch: Bool {
        didSet { UserDefaults.standard.set(enableGoogleSearch, forKey: "bw1300.ios.enableGoogleSearch") }
    }
    @Published var autoAskOnGlassesButtonPhoto: Bool {
        didSet { UserDefaults.standard.set(autoAskOnGlassesButtonPhoto, forKey: "bw1300.ios.autoAskOnGlassesButton") }
    }
    @Published var selectedVisionMode: BWGeminiVisionMode {
        didSet { UserDefaults.standard.set(selectedVisionMode.rawValue, forKey: "bw1300.ios.visionMode") }
    }
    @Published var interpreterSource: InterpreterLanguage {
        didSet { UserDefaults.standard.set(interpreterSource.rawValue, forKey: "bw1300.ios.interpreterSource") }
    }
    @Published var interpreterTarget: InterpreterLanguage {
        didSet { UserDefaults.standard.set(interpreterTarget.rawValue, forKey: "bw1300.ios.interpreterTarget") }
    }
    @Published var interpreterSpeechRate: InterpreterSpeechRate {
        didSet {
            UserDefaults.standard.set(interpreterSpeechRate.rawValue, forKey: "bw1300.ios.interpreterSpeechRate")
            interpreter.speechRate = interpreterSpeechRate
        }
    }
    @Published var interpreterEngineMode: InterpreterEngineMode {
        didSet { UserDefaults.standard.set(interpreterEngineMode.rawValue, forKey: "bw1300.ios.interpreterEngineMode") }
    }
    @Published var interpreterHeadsetMode: InterpreterHeadsetMode {
        didSet {
            UserDefaults.standard.set(interpreterHeadsetMode.rawValue, forKey: "bw1300.ios.interpreterHeadsetMode")
            interpreter.headsetMode = interpreterHeadsetMode
        }
    }
    @Published var interpreterVoiceStyle: InterpreterVoiceStyle {
        didSet { UserDefaults.standard.set(interpreterVoiceStyle.rawValue, forKey: "bw1300.ios.interpreterVoiceStyle") }
    }

    // Keychain presence indicators
    @Published private(set) var hasGeminiAPIKey = false
    @Published private(set) var hasWiFiPassword = false

    var uncachedGlassesPhotos: [BWMediaItem] {
        glassesItems.filter { $0.kind == .photo && mediaStore.existingRecord(matching: $0) == nil }
    }

    var targetSSIDDisplay: String {
        ble.discoveredSSID ?? fallbackSSID
    }

    init() {
        let d = UserDefaults.standard
        self.bleDevicePrefix = d.string(forKey: "bw1300.ios.blePrefix") ?? BW1300BLEConstants.defaultDevicePrefix
        self.fallbackSSID = d.string(forKey: "bw1300.ios.fallbackSSID") ?? "DH-wI-b294"
        let savedModel = d.string(forKey: "bw1300.ios.geminiModel")
        let migrated38 = d.bool(forKey: "bw1300.ios.migratedTo38Flash")
        if let savedModel,
           !["gemini-2.5-flash", "gemini-2.0-flash", "gemini-2.5-pro"].contains(savedModel),
           !(savedModel == "gemini-3.5-flash-lite" && !migrated38) {
            self.geminiModel = savedModel
        } else {
            self.geminiModel = BWGeminiConfiguration.defaultModel
            d.set(true, forKey: "bw1300.ios.migratedTo38Flash")
            d.set(BWGeminiConfiguration.defaultModel, forKey: "bw1300.ios.geminiModel")
        }
        let savedPrompt = d.string(forKey: "bw1300.ios.geminiSystemPrompt")
        if let savedPrompt,
           !(savedPrompt.hasPrefix("你是使用者的智慧眼鏡（BW1300）隨身 AI 助理。") && !savedPrompt.contains("低解析度預覽圖")) {
            self.geminiSystemPrompt = savedPrompt
        } else {
            self.geminiSystemPrompt = BWGeminiConfiguration.defaultSystemInstruction
        }
        self.useHotspotAutoJoin = d.object(forKey: "bw1300.ios.useHotspotAutoJoin") as? Bool ?? false
        self.autoDownloadOnWiFiDetected = d.object(forKey: "bw1300.ios.autoDownloadOnWiFi") as? Bool ?? true
        self.autoSaveToPhotosLibrary = d.object(forKey: "bw1300.ios.autoSaveToPhotos") as? Bool ?? true
        self.autoLeaveWiFiAfterSync = d.object(forKey: "bw1300.ios.autoLeaveWiFi") as? Bool ?? true
        self.autoSpeakAnswers = d.object(forKey: "bw1300.ios.autoSpeak") as? Bool ?? true
        self.attachOCRToGemini = d.object(forKey: "bw1300.ios.attachOCR") as? Bool ?? true
        self.enableGoogleSearch = d.object(forKey: "bw1300.ios.enableGoogleSearch") as? Bool ?? false
        self.autoAskOnGlassesButtonPhoto = d.object(forKey: "bw1300.ios.autoAskOnGlassesButton") as? Bool ?? true
        self.selectedVisionMode = d.string(forKey: "bw1300.ios.visionMode")
            .flatMap(BWGeminiVisionMode.init(rawValue:)) ?? .standard
        let initialSource = d.string(forKey: "bw1300.ios.interpreterSource")
            .flatMap(InterpreterLanguage.init(rawValue:)) ?? .english
        let savedTarget = d.string(forKey: "bw1300.ios.interpreterTarget")
            .flatMap(InterpreterLanguage.init(rawValue:)) ?? .traditionalChinese
        self.interpreterSource = initialSource
        self.interpreterTarget = savedTarget == initialSource
            ? (initialSource == .traditionalChinese ? .english : .traditionalChinese)
            : savedTarget
        let savedRate = d.string(forKey: "bw1300.ios.interpreterSpeechRate")
            .flatMap(InterpreterSpeechRate.init(rawValue:)) ?? .normal
        self.interpreterSpeechRate = savedRate
        interpreter.speechRate = savedRate
        self.interpreterEngineMode = d.string(forKey: "bw1300.ios.interpreterEngineMode")
            .flatMap(InterpreterEngineMode.init(rawValue:)) ?? .geminiLiveTranslate
        let savedHeadset = d.string(forKey: "bw1300.ios.interpreterHeadsetMode")
            .flatMap(InterpreterHeadsetMode.init(rawValue:)) ?? .airPods
        self.interpreterHeadsetMode = savedHeadset
        interpreter.headsetMode = savedHeadset
        self.interpreterVoiceStyle = d.string(forKey: "bw1300.ios.interpreterVoiceStyle")
            .flatMap(InterpreterVoiceStyle.init(rawValue:)) ?? .voiceReplication
        if let rawPet = d.data(forKey: "bw1300.ios.viveeStateJSON"),
           let decodedPet = try? JSONDecoder().decode(VIVEEPetState.self, from: rawPet) {
            self.viveeState = decodedPet
        } else {
            self.viveeState = VIVEEPetState()
        }
        self.viveeBubble = self.viveeState.persona.idleLines.first ?? "嗨！我已經準備好陪你了。"
        refreshKeychainFlags()

        ble.onUnsolicitedBLEPhoto = { [weak self] jpegData in
            Task { @MainActor [weak self] in
                await self?.handleUnsolicitedGlassesBLEPhoto(jpegData)
            }
        }

        explorer.onNewCellUnlocked = { [weak self] totalCells in
            guard let self else { return }
            self.viveeState.affinity += 1
            if totalCells == 1 || totalCells % 5 == 0 {
                self.viveeHeartBurstID += 1
                self.viveeBubble = "我們一起解鎖了第 \(totalCells) 個新區域！繼續走走看吧。"
                self.setVIVEETemporaryMood(.happy, durationSeconds: 3.0)
            }
        }

        ble.onPhysicalShutterPressed = { [weak self] _ in
            Task { @MainActor [weak self] in
                await self?.handlePhysicalShutterTriggered()
            }
        }

        interpreter.onCommitSentence = { [weak self] spoken in
            Task { @MainActor [weak self] in
                await self?.handleCommittedInterpreterSentence(spoken)
            }
        }

        interpreter.onEngineError = { [weak self] message in
            self?.interpreterError = message
        }

        liveTranslate.onCommitLivePair = { [weak self] sourceText, translatedText in
            guard let self else { return }
            let src = sourceText.trimmingCharacters(in: .whitespacesAndNewlines)
            let tgt = translatedText.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !src.isEmpty || !tgt.isEmpty else { return }
            let seg = InterpreterSegment(
                sourceLanguage: self.interpreterSource,
                targetLanguage: self.interpreterTarget,
                sourceText: src.isEmpty ? "（自動偵測語音）" : src,
                translatedText: tgt.isEmpty ? nil : tgt,
                isTranslating: false
            )
            self.interpreterSegments.append(seg)
            self.interpreterError = nil
            self.suggestLegacyInterpreterFallback = false
        }

        appleLocal.onCommitPair = { [weak self] sourceText, translatedText in
            guard let self else { return }
            let seg = InterpreterSegment(
                sourceLanguage: self.interpreterSource,
                targetLanguage: self.interpreterTarget,
                sourceText: sourceText,
                translatedText: translatedText.isEmpty ? nil : translatedText,
                isTranslating: false
            )
            self.interpreterSegments.append(seg)
            self.interpreterError = nil
            if !self.interpreterMuted, !translatedText.isEmpty {
                self.appleLocal.speak(translatedText)
            }
        }

        appleLocal.onError = { [weak self] message in
            self?.interpreterError = message
        }

        liveTranslate.onEngineError = { [weak self] message, suggestFallback in
            guard let self else { return }
            self.interpreterError = message
            self.suggestLegacyInterpreterFallback = suggestFallback
        }

        liveVoice.onCompleteTurn = { [weak self] userText, modelText in
            guard let self else { return }
            var turns: [BWGeminiChatTurn] = []
            if !userText.isEmpty {
                turns.append(BWGeminiChatTurn(role: .user, text: userText))
            }
            if !modelText.isEmpty {
                turns.append(BWGeminiChatTurn(role: .model, text: modelText))
            }
            guard !turns.isEmpty else { return }
            if self.isVIVEELiveActive {
                let learnedNewMemory = userText.isEmpty ? false : self.extractAndStoreVIVEEMemory(from: userText)
                self.viveeChatHistory.append(contentsOf: turns)
                _ = self.mediaStore.appendVoiceTurns(turns, sessionID: nil)
                self.viveeState.affinity += learnedNewMemory ? 2 : 1
                if learnedNewMemory {
                    self.viveeHeartBurstID += 1
                }
                if !modelText.isEmpty {
                    self.viveeBubble = modelText
                }
            } else {
                let sid = self.mediaStore.appendVoiceTurns(turns, sessionID: self.activeVoiceSessionID)
                self.activeVoiceSessionID = sid
                self.voiceChatHistory.append(contentsOf: turns)
            }
        }

        // Automatically connect BLE on launch so user never has to tap "查電量" manually.
        Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self else { return }
            self.ble.startAutoConnect(devicePrefix: self.bleDevicePrefix)
        }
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

    // MARK: - App Foreground Auto-Detection

    /// Prevents background `cmd=3015` photo auto-sync from hijacking Novatek LiveView mode during/right after RTSP preview.
    private var suppressAutoSyncUntil: Date = .distantPast

    /// Called whenever user switches back from iOS Wi-Fi Settings (or opens the app).
    func handleAppBecameActive() async {
        mediaStore.reloadVoiceSessions()
        ble.startAutoConnect(devicePrefix: bleDevicePrefix)
        guard !showRTSPLivePreview, Date() >= suppressAutoSyncUntil else {
            return
        }
        // Silently probe 192.168.1.254 with short timeout to detect glasses Wi-Fi automatically.
        let quickProbeClient = makeQuickProbeClient()
        if let items = try? await quickProbeClient.fetchMediaList() {
            isOnGlassesWiFi = true
            glassesItems = items.reversed()
            if case .waitingForWiFi = syncStage {
                wifiPollTask?.cancel()
                wifiPollTask = nil
                await completeAutoSyncFromGlasses(items: glassesItems)
            } else if autoDownloadOnWiFiDetected, !isPipelineBusy, !uncachedGlassesPhotos.isEmpty {
                await completeAutoSyncFromGlasses(items: glassesItems)
            }
        } else {
            isOnGlassesWiFi = false
        }
    }

    /// Called when the user switches away or locks iPhone (App stays in background):
    /// stops idle glasses Wi-Fi hotspot & releases unused HFP audio routes, while keeping BLE AA12 alive
    /// so BW1300 remains quietly connected (blue steady) instead of entering search/beep mode.
    func handleAppEnteredBackground() {
        liveHotspotIdleShutoffTask?.cancel()
        liveHotspotIdleShutoffTask = nil
        let allowWiFiStayOpen = showRTSPLivePreview || syncStage != .idle
        ble.prepareForBackground(allowWiFiStayOpen: allowWiFiStayOpen)

        if !liveVoice.isConnected && !liveVoice.isConnecting && !liveTranslate.isRunning && !liveTranslate.isConnecting && !interpreter.isRunning && !voice.isListening && !voice.isSpeaking {
            voice.resetAudioRoute()
        }
    }

    /// Called right before iOS force-terminates the app: shuts down any active glasses Wi-Fi hotspot
    /// so the Novatek AP doesn't stay stuck broadcasting/beeping after the BLE socket closes.
    func handleAppWillTerminate() {
        liveHotspotIdleShutoffTask?.cancel()
        liveHotspotIdleShutoffTask = nil
        if showRTSPLivePreview {
            rtspEngine.stop()
        }
        ble.prepareForTermination()
    }

    func stopAllGlassesWiFi() {
        liveHotspotIdleShutoffTask?.cancel()
        liveHotspotIdleShutoffTask = nil
        ble.stopAllGlassesWiFi(force: true)
    }

    func disconnectGlassesCleanly() {
        liveHotspotIdleShutoffTask?.cancel()
        liveHotspotIdleShutoffTask = nil
        if showRTSPLivePreview {
            stopRTSPLiveStream(alsoStopHotspot: true)
        }
        ble.disconnect()
    }

    // MARK: - Smart Unified Sync Flow

    func checkBattery() async {
        lastErrorMessage = nil
        do {
            try await ble.queryBattery(devicePrefix: bleDevicePrefix)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func cancelWaitingForWiFi() {
        wifiPollTask?.cancel()
        wifiPollTask = nil
        syncStage = .idle
        isPipelineBusy = false
        pipelineStatus = "已取消等待眼鏡 Wi-Fi"
    }

    /// Single smart button that adapts automatically to current state & Apple signing tier:
    /// 1. If already on glasses Wi-Fi -> immediately syncs new photos.
    /// 2. Otherwise wakes glasses Wi-Fi via BLE 0x39 (< 1.5s).
    /// 3. If paid Hotspot mode is on -> auto-joins, downloads, leaves Wi-Fi, and runs Gemini.
    /// 4. If standard mode (Personal Team) -> polls 192.168.1.254 automatically so the moment
    ///    iPhone auto-joins (outdoors) or user taps DH-wI-b294 in Settings, photos download automatically!
    func startSmartSync() async {
        guard !isPipelineBusy else { return }
        lastErrorMessage = nil
        wifiPollTask?.cancel()
        wifiPollTask = nil

        // Fast path: already connected to glasses Wi-Fi!
        let quickProbe = makeQuickProbeClient()
        if let items = try? await quickProbe.fetchMediaList() {
            isOnGlassesWiFi = true
            glassesItems = items.reversed()
            await completeAutoSyncFromGlasses(items: glassesItems)
            return
        }

        isPipelineBusy = true
        syncStage = .wakingWiFi
        pipelineStatus = "正在喚醒眼鏡 Wi-Fi..."

        do {
            let ssid = try await ble.wakeWiFiAP(devicePrefix: bleDevicePrefix, fallbackSSID: fallbackSSID)

            if useHotspotAutoJoin {
                syncStage = .syncing(detail: "正在自動加入 \(ssid)...")
                pipelineStatus = "正在加入眼鏡 Wi-Fi（\(ssid)）..."
                try await wifi.requestJoinGlasses(ssid: ssid)
                try? await Task.sleep(nanoseconds: 1_500_000_000)

                let items = try await novatek.fetchMediaList()
                isOnGlassesWiFi = true
                glassesItems = items.reversed()
                isPipelineBusy = false
                await completeAutoSyncFromGlasses(items: glassesItems, joinedSSIDToLeave: ssid)
            } else {
                // Standard mode: glasses Wi-Fi is now broadcasting! Start automatic polling so
                // either iOS Auto-Join (outdoors) or returning from Settings triggers instant sync.
                isPipelineBusy = false
                syncStage = .waitingForWiFi(ssid: ssid)
                pipelineStatus = "眼鏡 Wi-Fi（\(ssid)）已開啟！等待手機連線中..."
                startWiFiAutoPolling(ssid: ssid)
            }
        } catch {
            isPipelineBusy = false
            syncStage = .idle
            lastErrorMessage = error.localizedDescription
            pipelineStatus = error.localizedDescription
        }
    }

    private func startWiFiAutoPolling(ssid: String) {
        wifiPollTask?.cancel()
        wifiPollTask = Task { @MainActor [weak self] in
            guard let self = self else { return }
            let quickProbe = self.makeQuickProbeClient()
            for _ in 0..<45 {
                if Task.isCancelled { return }
                if let items = try? await quickProbe.fetchMediaList() {
                    self.isOnGlassesWiFi = true
                    self.glassesItems = items.reversed()
                    await self.completeAutoSyncFromGlasses(items: self.glassesItems)
                    return
                }
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
            if case .waitingForWiFi = self.syncStage {
                self.syncStage = .idle
                self.pipelineStatus = "等待連上 \(ssid) 逾時；連上後回到 App 會自動同步。"
            }
        }
    }

    private func completeAutoSyncFromGlasses(
        items: [BWMediaItem],
        joinedSSIDToLeave: String? = nil
    ) async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        defer { isPipelineBusy = false }

        let allPhotos = items.filter { $0.kind == .photo }
        let newPhotos = allPhotos.filter { mediaStore.existingRecord(matching: $0) == nil }

        // Download up to 5 newest uncached photos automatically (or open latest cached photo).
        let targets = Array(newPhotos.prefix(5))
        var downloadedCount = 0
        var latestRecord: StoredMediaRecord?

        if targets.isEmpty {
            if let newest = allPhotos.first, let existing = mediaStore.existingRecord(matching: newest) {
                latestRecord = existing
            }
            syncStage = .completed(downloadedCount: 0, latestRecordID: latestRecord?.id)
            pipelineStatus = allPhotos.isEmpty
                ? "眼鏡目前沒有 JPG 照片。"
                : "眼鏡照片皆已同步完成（最新：\(allPhotos.first?.name ?? "")）。"
        } else {
            for (index, item) in targets.enumerated() {
                syncStage = .syncing(detail: "正在下載新照片 \(index + 1) / \(targets.count)：\(item.name)")
                pipelineStatus = "正在下載 \(item.name)（\(index + 1)/\(targets.count)）..."
                do {
                    let (data, evidence) = try await novatek.downloadMedia(item)
                    let saved = try mediaStore.saveDownloadedPhoto(item: item, data: data, evidence: evidence)
                    await autoSaveToPhotosIfEnabled(record: saved, data: data)
                    if latestRecord == nil { latestRecord = saved }
                    downloadedCount += 1
                } catch {
                    lastErrorMessage = "下載 \(item.name) 失敗：\(error.localizedDescription)"
                    break
                }
            }
            syncStage = .completed(downloadedCount: downloadedCount, latestRecordID: latestRecord?.id)
            if downloadedCount > 0 {
                let suffix = autoSaveToPhotosLibrary ? "（已自動存入 iPhone 相簿）" : ""
                pipelineStatus = "已自動同步 \(downloadedCount) 張新照片\(suffix)！點下方直接問 Gemini。"
            }
        }

        if let ssid = joinedSSIDToLeave, autoLeaveWiFiAfterSync {
            try? await wifi.requestLeaveGlasses(ssid: ssid)
            isOnGlassesWiFi = false
            ble.stopAllGlassesWiFi()
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let id = latestRecord?.id, hasGeminiAPIKey {
                openRecordInGemini(id)
                await analyzeRecordWithGemini(id, speakResult: autoSpeakAnswers)
            }
        } else if autoLeaveWiFiAfterSync {
            ble.stopAllGlassesWiFi()
        }
    }

    func fetchGlassesMediaList() async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        pipelineStatus = "正在讀取眼鏡相簿..."
        defer { isPipelineBusy = false }

        do {
            let items = try await novatek.fetchMediaList()
            isOnGlassesWiFi = true
            glassesItems = items.reversed()
            let newCount = uncachedGlassesPhotos.count
            pipelineStatus = newCount > 0
                ? "眼鏡上有 \(newCount) 張未下載的新照片"
                : "已讀取 \(items.count) 個媒體（照片皆已同步）"
        } catch {
            isOnGlassesWiFi = false
            lastErrorMessage = "目前尚未連上眼鏡 Wi-Fi（\(targetSSIDDisplay)）。"
            pipelineStatus = "尚未連上眼鏡 Wi-Fi"
        }
    }

    func downloadAllNewPhotos() async {
        guard !isPipelineBusy else { return }
        let pending = uncachedGlassesPhotos
        guard !pending.isEmpty else { return }

        isPipelineBusy = true
        lastErrorMessage = nil
        defer { isPipelineBusy = false }

        var done = 0
        var latestID: UUID?
        for (idx, item) in pending.enumerated() {
            syncStage = .syncing(detail: "下載中 \(idx + 1) / \(pending.count)：\(item.name)")
            pipelineStatus = "正在下載 \(item.name)（\(idx + 1)/\(pending.count)）..."
            do {
                let (data, evidence) = try await novatek.downloadMedia(item)
                let saved = try mediaStore.saveDownloadedPhoto(item: item, data: data, evidence: evidence)
                await autoSaveToPhotosIfEnabled(record: saved, data: data)
                if latestID == nil { latestID = saved.id }
                done += 1
            } catch {
                lastErrorMessage = "下載 \(item.name) 失敗：\(error.localizedDescription)"
                break
            }
        }
        syncStage = .completed(downloadedCount: done, latestRecordID: latestID)
        let suffix = autoSaveToPhotosLibrary ? "並存入 iPhone 相簿" : ""
        pipelineStatus = "已完成下載 \(done) 張照片\(suffix)！"
    }

    func downloadSingleGlassesPhoto(_ item: BWMediaItem) async {
        guard !isPipelineBusy else { return }
        isPipelineBusy = true
        lastErrorMessage = nil
        syncStage = .syncing(detail: "正在下載 \(item.name)...")
        pipelineStatus = "正在下載 \(item.name)..."
        defer { isPipelineBusy = false }

        do {
            let (data, evidence) = try await novatek.downloadMedia(item)
            let record = try mediaStore.saveDownloadedPhoto(item: item, data: data, evidence: evidence)
            await autoSaveToPhotosIfEnabled(record: record, data: data)
            syncStage = .completed(downloadedCount: 1, latestRecordID: record.id)
            pipelineStatus = autoSaveToPhotosLibrary
                ? "已下載 \(record.name) 並存入 iPhone 相簿！"
                : "已下載 \(record.name)，點擊即可問 Gemini！"
        } catch {
            syncStage = .idle
            lastErrorMessage = error.localizedDescription
            pipelineStatus = "下載失敗：\(error.localizedDescription)"
        }
    }

    func leaveActiveGlassesWiFi() async {
        let target = wifi.activeGlassesSSID ?? targetSSIDDisplay
        try? await wifi.requestLeaveGlasses(ssid: target)
        isOnGlassesWiFi = false
        pipelineStatus = "已請求中斷眼鏡 Wi-Fi（\(target)）。"
    }

    func openRecordInGemini(_ id: UUID) {
        activeRecordID = id
        selectedTab = .gallery
    }

    // MARK: - iPhone Photos Library Export

    private func autoSaveToPhotosIfEnabled(record: StoredMediaRecord, data: Data) async {
        guard autoSaveToPhotosLibrary, !record.isSavedToPhotos else { return }
        do {
            try await PhotoLibrarySaver.saveJPEGData(data)
            mediaStore.markSavedToPhotos(true, for: record.id)
        } catch {
            // Keep local download intact even if user declined Photos permission.
            lastErrorMessage = error.localizedDescription
        }
    }

    func saveRecordToPhotosLibrary(_ recordID: UUID) async {
        guard !isSavingToPhotos,
              let record = mediaStore.records.first(where: { $0.id == recordID }),
              let data = mediaStore.imageData(for: record) else { return }
        isSavingToPhotos = true
        lastErrorMessage = nil
        photoSaveFeedback = nil
        defer { isSavingToPhotos = false }

        do {
            try await PhotoLibrarySaver.saveJPEGData(data)
            mediaStore.markSavedToPhotos(true, for: recordID)
            photoSaveFeedback = "已存入 iPhone 系統相簿"
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Pure Voice / Text Gemini Assistant (No Photo Required, Persisted)

    func openVoiceSession(_ id: UUID) {
        guard let session = mediaStore.voiceSessions.first(where: { $0.id == id }) else { return }
        invalidateVoiceRequest()
        if liveVoice.isConnected || liveVoice.isConnecting {
            liveVoice.disconnect(userInitiated: true, clearHistoryHandle: true)
        }
        activeVoiceSessionID = session.id
        voiceChatHistory = session.turns
        lastErrorMessage = nil
        showVoiceAssistant = true
    }

    func openVoiceAssistant(startFresh: Bool = false) {
        lastErrorMessage = nil
        if startFresh {
            invalidateVoiceRequest()
            if liveVoice.isConnected || liveVoice.isConnecting {
                liveVoice.disconnect(userInitiated: true, clearHistoryHandle: true)
            }
            activeVoiceSessionID = nil
            voiceChatHistory = []
        } else if activeVoiceSessionID == nil, let latest = mediaStore.voiceSessions.first {
            activeVoiceSessionID = latest.id
            voiceChatHistory = latest.turns
        }
        showVoiceAssistant = true
    }

    func askGeminiVoiceOnly(_ question: String) async {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isVoiceAsking, !trimmed.isEmpty else { return }
        isVoiceAsking = true
        lastErrorMessage = nil
        let generation = voiceRequestGeneration
        let requestSessionID = activeVoiceSessionID
        defer { if generation == voiceRequestGeneration { isVoiceAsking = false } }

        do {
            let client = try makeGeminiClient()
            let reply = try await client.ask(
                imageData: nil,
                question: trimmed,
                history: voiceChatHistory
            )
            guard generation == voiceRequestGeneration, !Task.isCancelled else { return }
            let newTurns = [
                BWGeminiChatTurn(role: .user, text: trimmed),
                BWGeminiChatTurn(role: .model, text: reply)
            ]
            let sid = mediaStore.appendVoiceTurns(newTurns, sessionID: requestSessionID)
            activeVoiceSessionID = sid
            voiceChatHistory.append(contentsOf: newTurns)
            if autoSpeakAnswers {
                voice.speak(reply)
            }
        } catch {
            guard generation == voiceRequestGeneration, !Task.isCancelled else { return }
            lastErrorMessage = friendlyGeminiError(error)
        }
    }

    func clearVoiceChat() {
        invalidateVoiceRequest()
        voice.stopSpeaking()
        liveVoice.resetSessionMemory()
        activeVoiceSessionID = nil
        voiceChatHistory.removeAll()
        lastErrorMessage = nil
    }

    func toggleGeminiLiveVoice() async {
        if liveVoice.isConnected || liveVoice.isConnecting {
            stopGeminiLiveVoice()
        } else {
            await startGeminiLiveVoice()
        }
    }

    func startGeminiLiveVoice() async {
        lastErrorMessage = nil
        liveVoice.lastErrorMessage = nil
        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        )?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            liveVoice.lastErrorMessage = "尚未設定 Gemini API Key，請先到「設定」頁輸入。"
            return
        }

        // Ensure other audio engines release the session cleanly before opening full-duplex voice chat.
        if liveTranslate.isRunning || liveTranslate.isConnecting {
            liveTranslate.stop(deactivateAudioSession: false, userInitiated: false)
        }
        if interpreter.isRunning {
            invalidateInterpreterRequests()
            interpreter.stop(deactivateAudioSession: false)
        }
        voice.resetAudioRoute()

        // 讓 Javis 知道使用者大概在哪：刷新一次定位，轉成地名放進開場設定
        explorer.refreshOneShotLocation()
        if explorer.currentLocation == nil {
            try? await Task.sleep(nanoseconds: 800_000_000)
        }
        let placeName = await explorer.resolveCurrentPlaceName()
        let locationRule = placeName.map { "使用者目前位置大約在\($0)。回答天氣、附近地點、交通這類問題時，直接用這個位置，不用再問使用者在哪裡；除非他主動問，不要每次都唸出位置。" } ?? ""

        let onGlassesSubnet = isOnGlassesWiFi && (BWNovatekClient.localWiFiIPv4Address()?.hasPrefix("192.168.1.") == true)
        let useSearch = liveVoice.liveGoogleSearchEnabled
        let searchRule = useSearch
            ? "你具備即時 Google 搜尋工具。只要問題涉及天氣、新聞、展覽、價格、營業時間或任何即時資訊，你必須先呼叫 Google 搜尋查詢，再根據結果回答；搜尋時把使用者位置一起放進查詢。絕對不要說你不知道即時資訊，也不要叫使用者自己去看窗外或自己查。"
            : ""
        let systemPrompt = """
        你是一位透過智慧眼鏡、耳機或手機與使用者即時對話的 AI 語音與視覺夥伴。
        請一律使用自然、口語、親切的台灣繁體中文回答（若使用者改講其他語言，則配合該語言回答）。
        若使用者開啟相機畫面，你會即時看到眼前的影像，請直接針對畫面中的物體、文字或場景自然互動，不用要求對方重新拍照。
        \(searchRule)
        \(locationRule)
        回答請簡短流暢、像真人聊天一樣，不要唸出 Markdown 符號、星號或條列編號，重點控制在 2 到 4 句內，方便隨時互動與打斷。
        """

        liveVoice.selectedVoice = .charon
        await liveVoice.connect(
            apiKey: apiKey,
            model: GeminiLiveVoiceEngine.defaultModel,
            systemPrompt: systemPrompt,
            preferCellular: onGlassesSubnet,
            enableGoogleSearch: useSearch
        )
    }

    func stopGeminiLiveVoice() {
        liveVoice.disconnect(userInitiated: true, clearHistoryHandle: false)
        isVIVEELiveActive = false
    }

    // MARK: - VIVEE Pocket Companion Live Voice (same engine as voice chat, persona prompt)

    func toggleVIVEELiveVoice() async {
        if isVIVEELiveActive {
            stopVIVEELiveVoice()
        } else {
            await startVIVEELiveVoice()
        }
    }

    func startVIVEELiveVoice(announce: Bool = true) async {
        viveeError = nil
        liveVoice.lastErrorMessage = nil
        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        )?.trimmingCharacters(in: .whitespacesAndNewlines), !apiKey.isEmpty else {
            isVIVEELiveActive = false
            viveeError = "尚未設定 Gemini API Key，請先到「設定」頁輸入。"
            return
        }

        // Release every other audio engine before opening the full-duplex call.
        if liveTranslate.isRunning || liveTranslate.isConnecting {
            liveTranslate.stop(deactivateAudioSession: false, userInitiated: false)
        }
        if interpreter.isRunning {
            invalidateInterpreterRequests()
            interpreter.stop(deactivateAudioSession: false)
        }
        if voice.isListening {
            _ = voice.stopListening()
        }
        voice.onAutoCommitTranscript = nil
        voice.onFinishSpeaking = nil
        voice.stopSpeaking()
        voice.resetAudioRoute()
        if liveVoice.isConnected || liveVoice.isConnecting {
            // A session from another page (or the old persona) must not leak in.
            liveVoice.disconnect(userInitiated: false, clearHistoryHandle: true)
        }

        isVIVEELiveActive = true
        viveeMoodResetTask?.cancel()
        viveeMood = .listen
        if announce {
            viveeBubble = "先生，我在。"
        }

        let onGlassesSubnet = isOnGlassesWiFi && (BWNovatekClient.localWiFiIPv4Address()?.hasPrefix("192.168.1.") == true)
        let useSearch = liveVoice.liveGoogleSearchEnabled
        let searchRule = useSearch
            ? "你具備即時 Google 搜尋工具，當對方詢問最新展覽、新聞、天氣、價格、營業時間或任何即時資訊時，請直接呼叫 Google 搜尋查詢最新結果後自然回答。"
            : ""
        let systemPrompt = viveeSystemInstruction(includeMemories: true)
            + "\n\n這是即時語音通話：請用自然口語的台灣繁體中文回答（對方改講其他語言時配合該語言），不要唸出 Markdown 符號、星號或條列編號，方便隨時互動與打斷。\(searchRule)"

        await liveVoice.connect(
            apiKey: apiKey,
            model: GeminiLiveVoiceEngine.defaultModel,
            systemPrompt: systemPrompt,
            preferCellular: onGlassesSubnet,
            enableGoogleSearch: useSearch
        )
        if !liveVoice.isConnected && !liveVoice.isConnecting {
            isVIVEELiveActive = false
            viveeMood = .normal
            if let err = liveVoice.lastErrorMessage {
                viveeError = err
            }
        }
    }

    func stopVIVEELiveVoice() {
        // Disconnect first so the flushed turn still lands in companion history.
        liveVoice.disconnect(userInitiated: true, clearHistoryHandle: false)
        isVIVEELiveActive = false
        if viveeMood == .listen || viveeMood == .speak || viveeMood == .think {
            viveeMood = .normal
        }
    }

    func restartVIVEELiveVoice() async {
        guard isVIVEELiveActive else { return }
        liveVoice.disconnect(userInitiated: false, clearHistoryHandle: true)
        try? await Task.sleep(nanoseconds: 350_000_000)
        await startVIVEELiveVoice(announce: false)
    }

    // MARK: - Direct Glasses Lens (HD Wi-Fi First + Enhanced BLE AA15 Fallback)

    /// Smart dual-path handler triggered after pressing the glasses physical shutter button:
    /// 1) If iPhone is currently on glasses Wi-Fi (`192.168.1.254`), downloads the brand-new 13MP full-res photo
    ///    directly (NO second shutter click!), runs Apple Vision OCR, and asks Gemini over cellular 4G/5G!
    /// 2) Otherwise, settles briefly and grabs an enhanced BLE AA15 frame without switching Wi-Fi.
    private func handlePhysicalShutterTriggered() async {
        guard autoAskOnGlassesButtonPhoto, !isCapturingBLEPhoto, !isAsking, !isAnalyzing else { return }
        let startedAt = Date()

        // Path 1: Fast check if iPhone is already connected to glasses Wi-Fi (13MP full-resolution!)
        let quickProbe = makeQuickProbeClient()
        if var items = try? await quickProbe.fetchMediaList() {
            isOnGlassesWiFi = true
            var newestPhoto = items.reversed().first {
                $0.kind == .photo && mediaStore.existingRecord(matching: $0) == nil
            }
            if newestPhoto == nil {
                // Firmware may still be flushing the newly captured 13MP JPEG to storage; retry once.
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                if let refreshed = try? await quickProbe.fetchMediaList() {
                    items = refreshed
                    newestPhoto = items.reversed().first {
                        $0.kind == .photo && mediaStore.existingRecord(matching: $0) == nil
                    }
                }
            }
            glassesItems = items.reversed()

            if let target = newestPhoto {
                isCapturingBLEPhoto = true
                lastErrorMessage = nil
                pipelineStatus = "已偵測眼鏡 Wi-Fi，正在抓取 1300 萬高畫質原圖（\(target.name)）..."
                defer { isCapturingBLEPhoto = false }

                do {
                    let (data, evidence) = try await novatek.downloadMedia(target)
                    let record = try mediaStore.saveDownloadedPhoto(item: target, data: data, evidence: evidence)
                    await autoSaveToPhotosIfEnabled(record: record, data: data)
                    if attachOCRToGemini, let rows = try? await VisionOCRService.recognizeText(from: data) {
                        mediaStore.updateOCR(rows.map(\.text), for: record.id)
                    }
                    pipelineStatus = "已透過 Wi-Fi 取得高畫質原圖（\(data.count / 1024) KB），正在交給 Gemini 分析！"
                    openRecordInGemini(record.id)
                    if hasGeminiAPIKey {
                        await askGemini(
                            for: record.id,
                            question: "請直接告訴我眼前看到什麼？若畫面中有清楚文字或菜單重點，請直接幫我念出或翻譯；用簡短自然的繁體中文口語說明。"
                        )
                    }
                    return
                } catch {
                    // Fall through to BLE AA15 if Wi-Fi download hiccups.
                    lastErrorMessage = nil
                }
            }
        }

        // Path 2: Not on glasses Wi-Fi -> recapture immediately over BLE (0x31 push).
        // No settle/wait: thumbnail pull (0x36) does not transfer on this firmware.
        _ = startedAt
        guard autoAskOnGlassesButtonPhoto, !isCapturingBLEPhoto else { return }
        await captureThroughGlassesBLEAndAskGemini()
    }

    /// Snaps a photo directly from the BW1300 glasses camera and streams the JPEG over BLE `AA15`
    /// while iPhone stays on 4G/5G/Home Wi-Fi, enhances it with CoreImage, and asks Gemini.
    func captureThroughGlassesBLEAndAskGemini(
        question: String = "請直接告訴我眼前看到什麼？用簡短自然的繁體中文口語說明。",
        pullExistingLatest: Bool = false
    ) async {
        guard !isCapturingBLEPhoto else { return }
        isCapturingBLEPhoto = true
        let captureStartedAt = Date()
        lastErrorMessage = nil
        pipelineStatus = pullExistingLatest ? "正在透過藍牙拉取剛拍好的照片（不會再按一次快門）..." : "正在透過藍牙請眼鏡拍眼前畫面（免切 Wi-Fi）..."
        defer { isCapturingBLEPhoto = false }

        do {
            let rawJPEG: Data
            if pullExistingLatest {
                rawJPEG = try await ble.pullLatestPhotoOverBLE(devicePrefix: bleDevicePrefix)
            } else {
                rawJPEG = try await ble.capturePhotoOverBLE(devicePrefix: bleDevicePrefix, highQuality: true)
            }
            let enhancedJPEG = BLEImageEnhancer.enhanceIfLowResolution(rawJPEG)
            let stamp = Int(Date().timeIntervalSince1970)
            let record = try mediaStore.saveImportedPhoto(name: "GlassesBLE_\(stamp).jpg", data: enhancedJPEG)
            await autoSaveToPhotosIfEnabled(record: record, data: enhancedJPEG)
            let photoSeconds = Date().timeIntervalSince(captureStartedAt)
            pipelineStatus = "已收到眼鏡照片（拍照傳圖 \(String(format: "%.1f", photoSeconds)) 秒，\(enhancedJPEG.count / 1024) KB），正在交給 Gemini 分析！"
            openRecordInGemini(record.id)
            if hasGeminiAPIKey {
                await askGemini(for: record.id, question: question)
                let totalSeconds = Date().timeIntervalSince(captureStartedAt)
                pipelineStatus = "回答完成（拍照傳圖 \(String(format: "%.1f", photoSeconds)) 秒，總共 \(String(format: "%.1f", totalSeconds)) 秒）"
            }
        } catch {
            lastErrorMessage = error.localizedDescription
            pipelineStatus = pullExistingLatest ? "藍牙拉取實體照片失敗：\(error.localizedDescription)" : "藍牙直拍失敗：\(error.localizedDescription)"
        }
    }

    /// Triggered automatically when the glasses push a JPEG over BLE `AA15`.
    private func handleUnsolicitedGlassesBLEPhoto(_ jpeg: Data) async {
        lastErrorMessage = nil
        do {
            let enhancedJPEG = BLEImageEnhancer.enhanceIfLowResolution(jpeg)
            let stamp = Int(Date().timeIntervalSince1970)
            let record = try mediaStore.saveImportedPhoto(name: "GlassesBtn_\(stamp).jpg", data: enhancedJPEG)
            await autoSaveToPhotosIfEnabled(record: record, data: enhancedJPEG)
            pipelineStatus = "已自動收到眼鏡實體拍照（\(enhancedJPEG.count / 1024) KB）！"
            if autoAskOnGlassesButtonPhoto, hasGeminiAPIKey, !isAsking, !isAnalyzing, !isCapturingBLEPhoto {
                openRecordInGemini(record.id)
                await askGemini(
                    for: record.id,
                    question: "請直接告訴我眼前看到什麼？用簡短自然的繁體中文口語說明。"
                )
            }
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    // MARK: - Experimental Direct Glasses Lens Over Wi-Fi (Novatek LiveView / RTSP)

    /// Stage 1 Step 1: Send BLE `0x67 30` to wake BW1300 in Live Preview / RTSP Wi-Fi mode.
    func wakeLivePreviewWiFi0x67() async {
        guard !isLiveLooking else { return }
        isLiveLooking = true
        lastErrorMessage = nil
        defer { isLiveLooking = false }

        do {
            let ssid = try await ble.wakeLivePreviewWiFi(
                devicePrefix: bleDevicePrefix,
                fallbackSSID: fallbackSSID
            )
            let recentBLE = ble.eventLog.prefix(4).map { "[\($0.direction)] \($0.summary) \($0.rawHex)" }.joined(separator: "\n")
            liveCameraProbeReport = """
            【步驟 1：直播 Wi-Fi 喚醒完成 (0x67)】
            目標熱點：\(ssid)
            請確認 iPhone 右上角已連上眼鏡 Wi-Fi（非 4G/5G），再點「步驟 2：掃描 RTSP SDP」。

            最近 BLE 封包：
            \(recentBLE)
            """
        } catch {
            let recentBLE = ble.eventLog.prefix(4).map { "[\($0.direction)] \($0.summary) \($0.rawHex)" }.joined(separator: "\n")
            liveCameraProbeReport = """
            【步驟 1：0x67 喚醒結果】
            訊息：\(error.localizedDescription)

            最近 BLE 封包：
            \(recentBLE)
            """
        }
    }

    /// Stage 1 Step 2: Sweep Novatek CGI (`3012`, `3001=1`, `2015=1`, `2019`), MJPEG `:8192`,
    /// and RTSP `DESCRIBE` across `:554/xxx.mov`, `:8554/ch0`, `:554/live`, `:8554/live`.
    func runFullRTSPSDPProbe() async {
        guard !isLiveLooking else { return }
        isLiveLooking = true
        lastErrorMessage = nil
        defer { isLiveLooking = false }

        let report = await novatek.probeAllLiveStreamEndpoints()
        let recentBLE = ble.eventLog.prefix(5).map { "[\($0.direction)] \($0.summary) \($0.rawHex)" }.joined(separator: "\n")
        liveCameraProbeReport = """
        \(report.formattedReport)

        --- 最近 BLE 紀錄 ---
        \(recentBLE.isEmpty ? "（無）" : recentBLE)
        """
    }

    /// Stage 1 Step 3: Cleanly stop Live Preview Wi-Fi (`0x67 00`) to avoid glasses overheating.
    func stopLivePreviewWiFi0x67() {
        ble.stopLivePreviewWiFi()
    }

    /// Stage 2: Activate Novatek LiveView (fast-path or full `2015=0 -> 3001=1 -> 2015=1` reset)
    /// and start pure-Swift RTSP H.264 stream with auto-recovery + live diagnostics.
    func startRTSPLiveStream(forceResetLiveView: Bool = false) async {
        let attemptID = UUID()
        rtspConnectTaskID = attemptID
        rtspSnapshotFeedback = nil
        suppressAutoSyncUntil = Date().addingTimeInterval(30)
        if !forceResetLiveView {
            rtspAutoResetAttempted = false
        }

        rtspEngine.stop(publishIdle: false)
        rtspEngine.state = .connecting
        rtspEngine.statusText = forceResetLiveView
            ? "正在重設眼鏡直播引擎（2015=0→1）..."
            : "正在啟動眼鏡 LiveView..."
        rtspEngine.diagnosticText = forceResetLiveView ? "執行完整 CGI 重設..." : "探測眼鏡 HTTP :80..."

        rtspEngine.onHandshakeTimeout = { [weak self] reason in
            guard let self, self.showRTSPLivePreview, self.rtspConnectTaskID == attemptID else { return }
            if !self.rtspAutoResetAttempted {
                self.rtspAutoResetAttempted = true
                Task { await self.startRTSPLiveStream(forceResetLiveView: true) }
            } else {
                self.rtspEngine.state = .failed(reason)
                self.rtspEngine.statusText = "連線逾時，請點重連"
            }
        }

        rtspEngine.onStreamStalled = { [weak self] in
            guard let self, self.showRTSPLivePreview, self.rtspConnectTaskID == attemptID else { return }
            if !self.rtspAutoResetAttempted {
                self.rtspAutoResetAttempted = true
                Task { await self.startRTSPLiveStream(forceResetLiveView: true) }
            }
        }

        var prep = await novatek.prepareLiveViewRTSP(resetFirst: forceResetLiveView)
        guard rtspConnectTaskID == attemptID, showRTSPLivePreview else { return }
        rtspEngine.diagnosticText = prep.diagnostic

        // If HTTP :80 didn't respond at all (e.g. previous 0x67 00 turned off LiveView),
        // auto-re-wake via BLE 0x67 30 if BLE is connected, then re-probe once!
        if !prep.httpReachable && ble.isConnected && !forceResetLiveView {
            rtspEngine.statusText = "眼鏡直播服務已休眠，正在透過藍牙自動喚醒（0x67）..."
            rtspEngine.diagnosticText = "HTTP :80 無回應 → 藍牙補送 0x67 30"
            _ = try? await ble.wakeLivePreviewWiFi(
                devicePrefix: bleDevicePrefix,
                fallbackSSID: fallbackSSID
            )
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard rtspConnectTaskID == attemptID, showRTSPLivePreview else { return }
            prep = await novatek.prepareLiveViewRTSP(resetFirst: false)
            rtspEngine.diagnosticText = prep.diagnostic
        }

        guard rtspConnectTaskID == attemptID, showRTSPLivePreview else { return }
        rtspEngine.start(host: prep.host, port: prep.port, path: prep.path)
    }

    /// Stage 2: Stop RTSP stream cleanly, optionally sending BLE `0x67 00` + `0x39 00` to turn off glasses Wi-Fi and cool down.
    /// When `alsoStopHotspot` is false (quick close), schedules a 25s idle shutoff so the Wi-Fi AP never stays stuck broadcasting.
    func stopRTSPLiveStream(alsoStopHotspot: Bool) {
        invalidateRTSPQuestion()
        rtspConnectTaskID = nil
        rtspAutoResetAttempted = false
        stopLiveRTSPProactiveChat()
        liveHotspotIdleShutoffTask?.cancel()
        liveHotspotIdleShutoffTask = nil
        suppressAutoSyncUntil = Date().addingTimeInterval(20)
        rtspEngine.onHandshakeTimeout = nil
        rtspEngine.onStreamStalled = nil
        if voice.isListening {
            _ = voice.stopListening()
            voice.onAutoCommitTranscript = nil
        }
        voice.stopSpeaking()
        rtspEngine.stop()
        if alsoStopHotspot {
            ble.stopAllGlassesWiFi(force: true)
        } else if ble.isGlassesWiFiActive {
            liveHotspotIdleShutoffTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 25_000_000_000)
                guard !Task.isCancelled, let self,
                      !self.showRTSPLivePreview,
                      self.syncStage == .idle else { return }
                self.ble.stopAllGlassesWiFi()
            }
        }
    }

    func openLivePreview(usePhoneCamera: Bool) {
        liveHotspotIdleShutoffTask?.cancel()
        liveHotspotIdleShutoffTask = nil
        if liveVoice.isConnected || liveVoice.isConnecting {
            liveVoice.disconnect(userInitiated: false, clearHistoryHandle: false)
        }
        livePreviewUsePhoneCamera = usePhoneCamera
        showRTSPLivePreview = true
    }

    private var hasActiveLivePreviewFrame: Bool {
        livePreviewUsePhoneCamera ? phoneCamera.hasReceivedFrame : rtspEngine.hasReceivedFrame
    }

    /// Toggles Proactive AI Topic mode during Live Preview (works for BOTH BW1300 glasses & iPhone camera!):
    /// every ~14s (when idle and not speaking), AI looks at the live scene and proactively sparks a fresh topic!
    func toggleLiveRTSPProactiveChat(rotationDegrees: Int = 270) {
        if isLiveRTSPProactiveEnabled {
            stopLiveRTSPProactiveChat()
            return
        }
        isLiveRTSPProactiveEnabled = true
        liveRTSPProactiveTask?.cancel()
        liveRTSPProactiveTask = Task { @MainActor [weak self] in
            guard let self else { return }
            // Spark an immediate proactive topic when first toggled ON
            if self.showRTSPLivePreview,
               self.hasActiveLivePreviewFrame,
               !self.isLiveRTSPAsking,
               !self.voice.isListening,
               !self.voice.isSpeaking {
                await self.askLiveRTSPWithGemini(
                    question: self.selectedVisionMode.proactiveTopicPrompt,
                    rotationDegrees: rotationDegrees
                )
            }
            while !Task.isCancelled && self.isLiveRTSPProactiveEnabled && self.showRTSPLivePreview {
                try? await Task.sleep(nanoseconds: 14_000_000_000)
                guard !Task.isCancelled, self.isLiveRTSPProactiveEnabled, self.showRTSPLivePreview else { break }
                guard self.hasActiveLivePreviewFrame,
                      !self.isLiveRTSPAsking,
                      !self.voice.isListening,
                      !self.voice.isSpeaking else {
                    continue
                }
                await self.askLiveRTSPWithGemini(
                    question: self.selectedVisionMode.proactiveTopicPrompt,
                    rotationDegrees: rotationDegrees
                )
            }
        }
    }

    func stopLiveRTSPProactiveChat() {
        isLiveRTSPProactiveEnabled = false
        liveRTSPProactiveTask?.cancel()
        liveRTSPProactiveTask = nil
    }

    /// Stage 3 (Dual-Source Live AI): Captures the current upright frame from EITHER BW1300 RTSP or iPhone camera
    /// OFF the main thread, sends it to Gemini (4G/5G cellular when on glasses Wi-Fi, standard Wi-Fi/5G for iPhone camera),
    /// and speaks the vivid Vision-Mode reply directly into the active earphones!
    func askLiveRTSPWithGemini(question: String? = nil, rotationDegrees: Int = 270) async {
        guard !isLiveRTSPAsking else { return }

        let cleanedQ = question?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let prompt = cleanedQ.isEmpty ? selectedVisionMode.defaultLivePrompt : cleanedQ
        let usingPhoneCam = livePreviewUsePhoneCamera

        isLiveRTSPAsking = true
        liveRTSPLastError = nil
        liveRTSPLastQuestion = prompt
        let generation = rtspQuestionGeneration
        defer { if generation == rtspQuestionGeneration { isLiveRTSPAsking = false } }

        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()

        let frame: Data?
        if usingPhoneCam {
            frame = await phoneCamera.captureCurrentFrameJPEGAsync()
        } else {
            frame = await rtspEngine.captureCurrentFrameJPEGAsync(rotationDegrees: rotationDegrees)
        }
        guard generation == rtspQuestionGeneration, !Task.isCancelled else { return }
        guard let jpeg = frame, jpeg.count > 1024 else {
            liveRTSPLastError = "尚未收到完整即時畫面，請稍候 1 秒再問。"
            return
        }

        let needCellular = usingPhoneCam
            ? (isOnGlassesWiFi && (BWNovatekClient.localWiFiIPv4Address()?.hasPrefix("192.168.1.") == true))
            : true

        do {
            let client = try makeGeminiClient(
                preferCellular: needCellular,
                visionMode: selectedVisionMode,
                forceDisableGoogleSearch: !usingPhoneCam
            )
            let reply = try await client.ask(
                imageData: jpeg,
                question: prompt,
                history: liveRTSPChatHistory
            )
            guard generation == rtspQuestionGeneration, !Task.isCancelled else { return }
            let newTurns = [
                BWGeminiChatTurn(role: .user, text: prompt),
                BWGeminiChatTurn(role: .model, text: reply)
            ]
            liveRTSPChatHistory.append(contentsOf: newTurns)
            if liveRTSPChatHistory.count > 8 {
                liveRTSPChatHistory = Array(liveRTSPChatHistory.suffix(8))
            }
            liveRTSPLastReply = reply
            liveRTSPTransportBadge = usingPhoneCam ? "iPhone 相機" : "4G/5G 同步"

            if selectedVisionMode == .playfulDebate {
                viveeState.affinity += 1
                viveeBubble = reply
            }
            if autoSpeakAnswers {
                let pitch: Float = (selectedVisionMode == .playfulDebate) ? viveeState.persona.pitch : 1.0
                voice.speak(reply, pitchMultiplier: pitch)
            }
        } catch {
            guard generation == rtspQuestionGeneration, !Task.isCancelled else { return }
            liveRTSPLastError = error.localizedDescription
        }
    }

    /// Toggles on-device offline speech recognition using iPhone mic + active A2DP earphones,
    /// then automatically sends the spoken question + live frame (glasses or iPhone camera) to Gemini!
    func toggleLiveRTSPVoiceQuestion(rotationDegrees: Int = 270) async {
        if voice.isListening {
            let spoken = voice.stopListening()
            voice.onAutoCommitTranscript = nil
            if !spoken.isEmpty {
                await askLiveRTSPWithGemini(question: spoken, rotationDegrees: rotationDegrees)
            }
            return
        }

        liveRTSPLastError = nil
        voice.onAutoCommitTranscript = { [weak self] transcript in
            guard let self, self.showRTSPLivePreview else { return }
            self.voice.onAutoCommitTranscript = nil
            Task { @MainActor [weak self] in
                await self?.askLiveRTSPWithGemini(question: transcript, rotationDegrees: rotationDegrees)
            }
        }
        do {
            try await voice.startListening(
                autoSendOnSilence: true,
                preferOnDevice: true,
                silenceSeconds: 1.8,
                avoidBluetoothHFP: true
            )
        } catch {
            voice.onAutoCommitTranscript = nil
            liveRTSPLastError = error.localizedDescription
        }
    }

    func clearLiveRTSPConversation() {
        invalidateRTSPQuestion()
        voice.stopSpeaking()
        liveRTSPChatHistory.removeAll()
        liveRTSPLastQuestion = nil
        liveRTSPLastReply = nil
        liveRTSPLastError = nil
        liveRTSPTransportBadge = nil
    }

    /// Instant HD JPEG snapshot from either the BW1300 RTSP stream or the iPhone live camera.
    func captureRTSPFrame(saveToPhotos: Bool, openInGemini: Bool, rotationDegrees: Int = 270) async {
        let usingPhoneCam = livePreviewUsePhoneCamera
        let frame: Data?
        if usingPhoneCam {
            frame = await phoneCamera.captureCurrentFrameJPEGAsync()
        } else {
            frame = await rtspEngine.captureCurrentFrameJPEGAsync(rotationDegrees: rotationDegrees)
        }
        guard let jpeg = frame, jpeg.count > 1024 else {
            rtspSnapshotFeedback = "尚未收到完整畫面，請稍候 1 秒再截圖。"
            return
        }

        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        do {
            let prefix = usingPhoneCam ? "PhoneLive" : "GlassesLive"
            let name = "\(prefix)_\(Int(Date().timeIntervalSince1970)).jpg"
            let record = try mediaStore.saveImportedPhoto(name: name, data: jpeg)
            if saveToPhotos || autoSaveToPhotosLibrary {
                await saveRecordToPhotosLibrary(record.id)
            }
            if openInGemini {
                if usingPhoneCam {
                    phoneCamera.stop()
                    stopLiveRTSPProactiveChat()
                } else {
                    stopRTSPLiveStream(alsoStopHotspot: true)
                }
                showRTSPLivePreview = false
                openRecordInGemini(record.id)
                pipelineStatus = "已擷取眼鏡高清即時畫面！連回網路後即可直接問 Gemini。"
            } else {
                rtspSnapshotFeedback = "已擷取高清畫面並存入紀錄與相簿 ✅"
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 2_600_000_000)
                    guard !Task.isCancelled else { return }
                    self?.rtspSnapshotFeedback = nil
                }
            }
        } catch {
            rtspSnapshotFeedback = "截圖儲存失敗：\(error.localizedDescription)"
        }
    }

    func runLiveCameraProbe() async {
        guard !isLiveLooking else { return }
        isLiveLooking = true
        defer { isLiveLooking = false }

        let result = await novatek.probeLiveCameraCapabilities()
        let fwText = result.firmwareResponse ?? "無回應"
        let liveText = result.liveStreamInfoXML ?? "無回應"
        let cmdsText = result.supportedCommandsXML ?? "無回應"
        liveCameraProbeReport = """
        MJPEG (:8192)：\(result.mjpegPort8192Reachable ? "可用 ✅" : "未開放 ❌")
        串流網址 (2019)：\(liveText)
        韌體 (3012)：\(fwText)
        支援指令 (3002)：\(cmdsText)
        """
    }

    func testLiveViewSnapshotAndRTSP() async {
        guard !isLiveLooking else { return }
        isLiveLooking = true
        lastErrorMessage = nil
        defer { isLiveLooking = false }

        let result = await novatek.captureLiveViewRawEncJPEG(rtspPath: "/xxx.mov")
        let jpegSummary: String
        if let jpeg = result.jpegData {
            jpegSummary = "成功取得即時截圖（\(jpeg.count) bytes）✅"
        } else {
            jpegSummary = "尚未回傳 JPEG（將依下方 RTSP SDP 決定下一步）"
        }
        liveCameraProbeReport = """
        【即時截圖＋RTSP 實測】
        結果：\(jpegSummary)
        切錄影/預覽 (3001=1)：\(result.modeSwitchXML ?? "無回應")
        啟動 LiveView (2015=1)：\(result.liveViewStartXML ?? "無回應")
        觸發截圖 (2017)：\(result.rawEncTriggerXML ?? "無回應")
        取回 JPEG (2018)：\(result.rawEncFetchText ?? "無回應")
        RTSP (/xxx.mov)：
        \(result.rtspProbeReport ?? "無回應")
        """

        if let jpeg = result.jpegData, jpeg.count > 1024 {
            do {
                let name = "GlassesLive_\(Int(Date().timeIntervalSince1970)).jpg"
                let record = try mediaStore.saveImportedPhoto(name: name, data: jpeg)
                openRecordInGemini(record.id)
                if hasGeminiAPIKey {
                    await askGemini(for: record.id, question: "請直接告訴我眼前看到什麼？用簡短口語說明。")
                }
            } catch {
                lastErrorMessage = error.localizedDescription
            }
        }
    }

    /// Tries to capture what is currently in front of the glasses without touching the glasses button:
    /// Step 1: Try Movie/LiveView RAWENC instant snapshot (`3001=1` -> `2015=1` -> `2017`/`2018`);
    /// Step 2: Switch to Photo Mode (cmd=3001&par=0) and trigger remote shutter (cmd=1001);
    /// Step 3: Download the newly captured photo and ask Gemini, reading the answer into the glasses.
    func lookThroughGlassesAndAskGemini(question: String = "請直接告訴我眼前看到什麼？用簡短口語說明。") async {
        guard !isLiveLooking else { return }
        isLiveLooking = true
        lastErrorMessage = nil
        pipelineStatus = "正在嘗試透過眼鏡即時鏡頭看眼前..."
        defer { isLiveLooking = false }

        do {
            // Strategy 1: LiveView RAWENC instant JPEG snapshot (`2015=1` -> `2017`/`2018`)
            let liveSnap = await novatek.captureLiveViewRawEncJPEG(rtspPath: "/xxx.mov")
            if let liveFrame = liveSnap.jpegData, liveFrame.count > 1024 {
                let name = "GlassesLive_\(Int(Date().timeIntervalSince1970)).jpg"
                let record = try mediaStore.saveImportedPhoto(name: name, data: liveFrame)
                openRecordInGemini(record.id)
                await askGemini(for: record.id, question: question)
                pipelineStatus = "已從眼鏡即時鏡頭看到眼前並由 Gemini 回答！"
                return
            }

            // Strategy 2: Switch to Photo mode (cmd=3001&par=0) -> Capture (cmd=1001)
            let beforeItems = (try? await novatek.fetchMediaList()) ?? []
            let beforePhotos = Set(beforeItems.filter { $0.kind == .photo }.map(\.remotePath))

            let shutter = try await novatek.triggerRemoteShutter(switchToPhotoModeFirst: true)
            let probe = await novatek.probeLiveCameraCapabilities()
            liveCameraProbeReport = """
            切拍照模式 (3001)：\(shutter.modeSwitchXML ?? "無")
            遠端快門 (1001)：\(shutter.captureXML)
            串流查詢 (2019)：\(probe.liveStreamInfoXML ?? "無")
            支援指令 (3002)：\(probe.supportedCommandsXML ?? "無")
            """

            try? await Task.sleep(nanoseconds: 1_800_000_000)

            // Some Novatek firmwares require switching back to Playback mode (par=2) to list/download.
            var afterItems = (try? await novatek.fetchMediaList()) ?? []
            if afterItems.isEmpty {
                _ = try? await novatek.switchMode(2)
                try? await Task.sleep(nanoseconds: 600_000_000)
                afterItems = (try? await novatek.fetchMediaList()) ?? []
            }
            glassesItems = afterItems.reversed()

            let capturedItem: BWMediaItem?
            if let targetName = shutter.capturedName {
                capturedItem = afterItems.reversed().first {
                    $0.name.caseInsensitiveCompare(targetName) == .orderedSame
                }
            } else {
                capturedItem = afterItems.reversed().first {
                    $0.kind == .photo && !beforePhotos.contains($0.remotePath)
                }
            }

            if let newest = capturedItem {
                let (data, evidence) = try await novatek.downloadMedia(newest)
                let record = try mediaStore.saveDownloadedPhoto(item: newest, data: data, evidence: evidence)
                await autoSaveToPhotosIfEnabled(record: record, data: data)
                openRecordInGemini(record.id)
                await askGemini(for: record.id, question: question)
                pipelineStatus = "已透過眼鏡遠端快門看到眼前並由 Gemini 回答！"
                return
            }

            let modeInfo = shutter.modeSwitchXML ?? "無"
            let streamInfo = probe.liveStreamInfoXML ?? "無"
            lastErrorMessage = "眼鏡尚未開放遠端拍照（Status=\(shutter.status.map(String.init) ?? "?")）。\n3001：\(modeInfo)\n1001：\(shutter.captureXML)\n2019：\(streamInfo)"
            pipelineStatus = "已取得眼鏡遠端指令回應，詳見錯誤卡片或開發者診斷"
        } catch {
            lastErrorMessage = "無法連上眼鏡鏡頭（請先連上眼鏡 Wi-Fi \(targetSSIDDisplay)）：\(error.localizedDescription)"
            pipelineStatus = "無法透過眼鏡鏡頭取畫面"
        }
    }

    // MARK: - Local Import, OCR & Gemini Actions

    func importPhotoData(_ data: Data, suggestedName: String = "Imported_Photo.jpg") {
        lastErrorMessage = nil
        do {
            let record = try mediaStore.saveImportedPhoto(name: suggestedName, data: data)
            openRecordInGemini(record.id)
        } catch {
            lastErrorMessage = error.localizedDescription
        }
    }

    func handleQuickCameraPhoto(_ data: Data) async {
        lastErrorMessage = nil
        do {
            let stamp = Int(Date().timeIntervalSince1970)
            let record = try mediaStore.saveImportedPhoto(name: "QuickLook_\(stamp).jpg", data: data)
            showVoiceAssistant = false
            openRecordInGemini(record.id)
            if hasGeminiAPIKey {
                await analyzeRecordWithGemini(record.id, speakResult: autoSpeakAnswers)
            }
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
            lastErrorMessage = friendlyGeminiError(error)
        }
    }

    /// Force spoken answers onto Bluetooth earphones (A2DP) instead of the iPhone speaker.
    private func routeSpeechToBluetooth() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio, options: [.allowBluetoothA2DP, .duckOthers])
        try? session.setActive(true)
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
            let useCustomMode = selectedVisionMode != .standard
            let useVIVEE = !useCustomMode && viveeState.usePersonaForGlassesVision
            let client: BWGeminiClient
            if useCustomMode {
                client = try makeGeminiClient(visionMode: selectedVisionMode)
            } else if useVIVEE {
                client = try makeVIVEEClient()
            } else {
                client = try makeGeminiClient()
            }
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
            let isCompanionStyle = useVIVEE || selectedVisionMode == .playfulDebate
            if isCompanionStyle {
                viveeState.affinity += 1
                viveeBubble = reply
            }
            if autoSpeakAnswers {
                routeSpeechToBluetooth()
                voice.speak(reply, pitchMultiplier: isCompanionStyle ? viveeState.persona.pitch : 1.0)
            }
        } catch {
            lastErrorMessage = friendlyGeminiError(error)
        }
    }

    // MARK: - Simultaneous Interpretation (Gemini 4 Live Translate + Legacy Fallback, Standalone Without Glasses)

    var isInterpreterRunning: Bool {
        switch interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.isRunning
        case .legacySpeech: return interpreter.isRunning
        case .appleLocal: return appleLocal.isRunning
        }
    }

    var isInterpreterStarting: Bool {
        switch interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.isConnecting
        case .legacySpeech: return interpreter.isStarting
        case .appleLocal: return false
        }
    }

    var isInterpreterSpeaking: Bool {
        switch interpreterEngineMode {
        case .geminiLiveTranslate: return liveTranslate.isModelSpeaking
        case .legacySpeech: return interpreter.isSpeaking
        case .appleLocal: return false
        }
    }

    func openInterpreter() {
        if liveVoice.isConnected || liveVoice.isConnecting {
            liveVoice.disconnect(userInitiated: false, clearHistoryHandle: false)
        }
        voice.resetAudioRoute()
        interpreterError = nil
        suggestLegacyInterpreterFallback = false
        interpreterSaveNotice = nil
        showInterpreter = true
    }

    func closeInterpreter() {
        invalidateInterpreterRequests()
        liveTranslate.stop(deactivateAudioSession: true, userInitiated: true)
        interpreter.stop(deactivateAudioSession: true)
        showInterpreter = false
    }

    func toggleInterpreter() async {
        if isInterpreterRunning || isInterpreterStarting {
            invalidateInterpreterRequests()
            liveTranslate.stop(deactivateAudioSession: false, userInitiated: true)
            interpreter.stop(deactivateAudioSession: false)
            appleLocal.stop()
        } else {
            await startInterpreter()
        }
    }

    func startInterpreter() async {
        invalidateInterpreterRequests()
        interpreterError = nil
        suggestLegacyInterpreterFallback = false
        interpreterSaveNotice = nil

        let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        )?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if interpreterEngineMode != .appleLocal, apiKey.isEmpty {
            interpreterError = "尚未設定 Gemini API Key，請先到「設定」頁輸入後即可開始同聲傳譯。"
            return
        }

        if liveVoice.isConnected || liveVoice.isConnecting {
            liveVoice.disconnect(userInitiated: false, clearHistoryHandle: false)
        }
        voice.resetAudioRoute()

        switch interpreterEngineMode {
        case .geminiLiveTranslate:
            interpreter.stop(deactivateAudioSession: false)
            let onGlassesSubnet = isOnGlassesWiFi && (BWNovatekClient.localWiFiIPv4Address()?.hasPrefix("192.168.1.") == true)
            await liveTranslate.start(
                apiKey: apiKey,
                targetLanguage: interpreterTarget,
                headsetMode: interpreterHeadsetMode,
                voiceStyle: interpreterVoiceStyle,
                preferCellular: onGlassesSubnet,
                outputMuted: interpreterMuted
            )

        case .legacySpeech:
            liveTranslate.stop(deactivateAudioSession: false, userInitiated: false)
            appleLocal.stop()
            do {
                try await interpreter.start(sourceLanguage: interpreterSource, headsetMode: interpreterHeadsetMode)
            } catch {
                interpreterError = error.localizedDescription
            }

        case .appleLocal:
            liveTranslate.stop(deactivateAudioSession: false, userInitiated: false)
            interpreter.stop(deactivateAudioSession: false)
            await appleLocal.start(source: interpreterSource, target: interpreterTarget)
        }
    }

    func setInterpreterEngineMode(_ mode: InterpreterEngineMode) {
        guard mode != interpreterEngineMode else { return }
        let wasActive = isInterpreterRunning || isInterpreterStarting
        invalidateInterpreterRequests()
        liveTranslate.stop(deactivateAudioSession: false, userInitiated: false)
        interpreter.stop(deactivateAudioSession: false)
        appleLocal.stop()
        interpreterError = nil
        suggestLegacyInterpreterFallback = false
        interpreterEngineMode = mode
        if wasActive {
            Task { @MainActor [weak self] in
                await self?.startInterpreter()
            }
        }
    }

    func setInterpreterHeadsetMode(_ mode: InterpreterHeadsetMode) {
        guard mode != interpreterHeadsetMode else { return }
        interpreterHeadsetMode = mode
        restartInterpreterIfRunning()
    }

    func setInterpreterVoiceStyle(_ style: InterpreterVoiceStyle) {
        guard style != interpreterVoiceStyle else { return }
        interpreterVoiceStyle = style
        if interpreterEngineMode == .geminiLiveTranslate {
            restartInterpreterIfRunning()
        }
    }

    func setInterpreterSource(_ language: InterpreterLanguage) {
        if language == interpreterTarget, interpreterEngineMode != .appleLocal {
            interpreterTarget = interpreterSource
        }
        interpreterSource = language
        restartInterpreterIfRunning()
    }

    func setInterpreterTarget(_ language: InterpreterLanguage) {
        if language == interpreterSource, interpreterEngineMode != .appleLocal {
            interpreterSource = interpreterTarget
        }
        interpreterTarget = language
        restartInterpreterIfRunning()
    }

    func applyInterpreterPair(source: InterpreterLanguage, target: InterpreterLanguage) {
        guard source != target else { return }
        interpreterSource = source
        interpreterTarget = target
        restartInterpreterIfRunning()
    }

    func swapInterpreterLanguages() {
        let oldSource = interpreterSource
        interpreterSource = interpreterTarget
        interpreterTarget = oldSource
        restartInterpreterIfRunning()
    }

    func toggleInterpreterMute() {
        interpreterMuted.toggle()
        liveTranslate.setOutputMuted(interpreterMuted)
        if interpreterMuted {
            interpreterPlaybackReady.removeAll()
            interpreter.stopSpeaking()
        }
    }

    func toggleInterpreterMicMode() {
        interpreter.usePhoneMicWithGlassesA2DP.toggle()
        if interpreterEngineMode == .legacySpeech {
            restartInterpreterIfRunning()
        }
    }

    func cycleInterpreterSpeechRate() {
        switch interpreterSpeechRate {
        case .slow: interpreterSpeechRate = .normal
        case .normal: interpreterSpeechRate = .fast
        case .fast: interpreterSpeechRate = .slow
        }
    }

    func clearInterpreterSegments() {
        invalidateInterpreterRequests()
        interpreterSegments.removeAll()
        interpreterSummary = nil
        interpreterError = nil
        suggestLegacyInterpreterFallback = false
        interpreterSaveNotice = nil
    }

    func replayInterpreterSegment(_ segment: InterpreterSegment) {
        guard let text = segment.translatedText, !text.isEmpty else { return }
        interpreter.replaySingle(text, language: segment.targetLanguage)
    }

    func speakInterpreterSummary() {
        guard let summary = interpreterSummary, !summary.isEmpty else { return }
        interpreter.replaySingle(summary, language: .traditionalChinese)
    }

    func summarizeInterpreterWithGemini() async {
        let completed = interpreterSegments.filter {
            !($0.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        guard !isSummarizingInterpreter, !completed.isEmpty else { return }

        isSummarizingInterpreter = true
        interpreterError = nil
        defer { isSummarizingInterpreter = false }

        let transcript = completed.map { seg in
            let tgt = seg.translatedText ?? ""
            return "原文：\(seg.sourceText)\n譯文：\(tgt)"
        }.joined(separator: "\n\n")

        let sourceLabel = interpreterEngineMode == .geminiLiveTranslate ? "自動偵測多語" : interpreterSource.displayName
        let prompt = """
        以下是一段剛完成的同聲傳譯雙語逐字稿（\(sourceLabel) → \(interpreterTarget.displayName)）。
        請用簡潔、口語化的繁體中文（台灣用語）幫我整理成 3 到 5 點核心重點摘要（每點一行、適合眼睛快速掃讀與耳機朗讀，不要廢話）：

        \(transcript)
        """

        do {
            let client = try makeGeminiClient()
            let summary = try await client.ask(imageData: nil, question: prompt)
            interpreterSummary = summary
        } catch {
            interpreterError = friendlyGeminiError(error)
        }
    }

    func saveInterpreterToVoiceHistory() {
        let completed = interpreterSegments.filter {
            !($0.translatedText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
        }
        guard !completed.isEmpty else { return }

        var turns: [BWGeminiChatTurn] = []
        let srcLabel = interpreterEngineMode == .geminiLiveTranslate ? "多語自動" : interpreterSource.shortName
        let header = "同聲傳譯（\(srcLabel) → \(interpreterTarget.shortName)）共 \(completed.count) 句"
        let sourceBlock = completed.map { "[\($0.sourceLanguage.shortName)] \($0.sourceText)" }.joined(separator: "\n")
        var targetBlock = completed.compactMap { seg -> String? in
            guard let t = seg.translatedText else { return nil }
            return "[\(seg.targetLanguage.shortName)] \(t)"
        }.joined(separator: "\n")

        if let summary = interpreterSummary, !summary.isEmpty {
            targetBlock = "【Gemini 重點摘要】\n\(summary)\n\n【完整譯文】\n\(targetBlock)"
        }

        turns.append(BWGeminiChatTurn(role: .user, text: "\(header)\n\n\(sourceBlock)"))
        turns.append(BWGeminiChatTurn(role: .model, text: targetBlock))
        _ = mediaStore.appendVoiceTurns(turns, sessionID: nil)
        interpreterSaveNotice = "已存入「紀錄 → 語音與傳譯」（\(completed.count) 句）"
    }

    private var lastOutputRouteRestartAt: Date = .distantPast

    /// Called when the user picks a different output (AirPods ⇄ BW1300 ⇄ iPhone) while interpreting.
    func restartInterpreterAfterOutputRouteChange() {
        guard interpreterEngineMode == .legacySpeech else {
            // GeminiLiveTranslateEngine automatically rebuilds its AVAudioEngine tap & render node in-place!
            return
        }
        guard interpreter.isRunning, !interpreter.isStarting else { return }
        let now = Date()
        guard now.timeIntervalSince(lastOutputRouteRestartAt) > 2.0 else { return }
        lastOutputRouteRestartAt = now
        restartInterpreterIfRunning()
    }

    private func restartInterpreterIfRunning() {
        let wasActive = isInterpreterRunning || isInterpreterStarting
        invalidateInterpreterRequests()
        guard wasActive else { return }
        Task { @MainActor [weak self] in
            await self?.startInterpreter()
        }
    }

    private func handleCommittedInterpreterSentence(_ spoken: String) async {
        let trimmed = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, showInterpreter else { return }
        let generation = interpreterGeneration

        let srcLang = interpreterSource
        let tgtLang = interpreterTarget
        let segment = InterpreterSegment(
            sourceLanguage: srcLang,
            targetLanguage: tgtLang,
            sourceText: trimmed,
            translatedText: nil,
            isTranslating: true
        )
        interpreterSegments.append(segment)
        interpreterPlaybackOrder.append(segment.id)

        // Provide up to 3 recent translated pairs in the same direction for natural continuity.
        let recentContext: [(source: String, translated: String)] = Array(
            interpreterSegments
                .dropLast()
                .filter { $0.sourceLanguage == srcLang && $0.targetLanguage == tgtLang }
                .compactMap { item in
                    guard let translated = item.translatedText, !translated.isEmpty else { return nil }
                    return (source: item.sourceText, translated: translated)
                }
                .suffix(3)
        )

        do {
            let client = try makeFastTranslationClient()
            let translated = try await client.translateSegment(
                text: trimmed,
                sourceLanguageName: srcLang.geminiName,
                targetLanguageName: tgtLang.geminiName,
                recentContext: recentContext
            )
            guard generation == interpreterGeneration else { return }
            if let idx = interpreterSegments.firstIndex(where: { $0.id == segment.id }) {
                interpreterSegments[idx].translatedText = translated
                interpreterSegments[idx].isTranslating = false
            }
            interpreterError = nil
            if !interpreterMuted { interpreterPlaybackReady[segment.id] = translated }
            drainInterpreterPlayback()
        } catch {
            guard generation == interpreterGeneration else { return }
            if let idx = interpreterSegments.firstIndex(where: { $0.id == segment.id }) {
                interpreterSegments[idx].isTranslating = false
                interpreterSegments[idx].translatedText = "（翻譯失敗）"
            }
            interpreterError = friendlyGeminiError(error)
            drainInterpreterPlayback()
        }
    }

    private func drainInterpreterPlayback() {
        while let id = interpreterPlaybackOrder.first {
            guard let segment = interpreterSegments.first(where: { $0.id == id }) else {
                interpreterPlaybackOrder.removeFirst()
                interpreterPlaybackReady.removeValue(forKey: id)
                continue
            }
            guard !segment.isTranslating else { return }
            interpreterPlaybackOrder.removeFirst()
            if let text = interpreterPlaybackReady.removeValue(forKey: id), !interpreterMuted, showInterpreter, interpreter.isRunning {
                interpreter.enqueueSpeak(text, language: segment.targetLanguage)
            }
        }
    }

    // MARK: - VIVEE Pocket AI Companion (ported from ai-pocket-pet + BW1300 Glasses Vision)

    func petVIVEEHead() {
        viveeError = nil
        viveeState.affinity += 2
        viveeHeartBurstID += 1
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.impactOccurred()

        let lines = viveeState.persona.petHeadLines
        let line = lines[viveeHeartBurstID % max(1, lines.count)]
        viveeBubble = line
        let tapMoods: [VIVEEMood] = [.happy, .love, .wink, .shy, .curious]
        let nextMood = tapMoods[viveeHeartBurstID % tapMoods.count]
        setVIVEETemporaryMood(nextMood, durationSeconds: 2.4)
    }

    func makeVIVEEDizzy() {
        viveeError = nil
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(.warning)
        viveeBubble = "嗚哇～頭好暈，別轉這麼快啦！"
        setVIVEETemporaryMood(.dizzy, durationSeconds: 2.4)
    }

    /// Triggered when the user gently strokes/pets the 3D companion on screen.
    func gentlePetVIVEE() {
        viveeError = nil
        viveeState.affinity += 2
        viveeHeartBurstID += 1
        let generator = UIImpactFeedbackGenerator(style: .soft)
        generator.impactOccurred(intensity: 0.75)

        let cozyLines: [String]
        switch viveeState.persona {
        case .tsundereCat:
            cozyLines = ["哼、哼…手法還算溫柔，就准你多摸兩下。", "別摸太久喔…（耳朵微微發燙）"]
        case .healingSpirit:
            cozyLines = ["呼嚕呼嚕～這樣輕輕摸好舒服喔！", "被你這樣溫柔安撫，感覺整個人都亮起來了～"]
        case .calmRoaster:
            cozyLines = ["嗯，這撫摸力道剛好，情緒穩定度 +10%。", "看在你這麼溫柔的份上，今天先不吐槽你。"]
        case .chuunibyouHero:
            cozyLines = ["唔…這股溫暖的撫摸波動，竟然封印了我的暴走能量！", "搭檔的摸頭治癒術生效了，戰力完全恢復！"]
        case .warmBreeze:
            cozyLines = ["輕輕的真舒服，感覺時間都慢下來了呢。", "謝謝你的摸摸，心情變得很暖喔～"]
        case .steadyAnchor:
            cozyLines = ["很安心的節奏，我就在這裡陪著你。", "謝謝你，這樣靜靜待著也很好。"]
        }
        viveeBubble = cozyLines[Int.random(in: 0..<cozyLines.count)]
        setVIVEETemporaryMood(Bool.random() ? .love : .shy, durationSeconds: 2.8)
    }

    /// Triggered when shaking the iPhone (pocket box) or connected AirPods Pro headset.
    func shakeVIVEEBox(fromAirPods: Bool) {
        guard !isVIVEETalking, !voice.isListening, !isVIVEELiveActive else { return }
        viveeError = nil
        viveeState.affinity += 1
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        let shakeLines: [String]
        if fromAirPods {
            shakeLines = [
                "哇！感覺到你剛才晃頭了，怎麼啦？",
                "嘿嘿，跟著你的耳機節奏一起晃動中～",
                "收到你的搖頭訊號！要換個新話題聊聊嗎？"
            ]
        } else {
            switch viveeState.persona {
            case .tsundereCat:
                shakeLines = ["喂！別把盒子晃來晃去啦，我要撞到邊邊了！", "地震嗎？！…原來是你在搖我，真是的。"]
            case .healingSpirit:
                shakeLines = ["哇呀呀～在口袋裡滾了一圈！呼，好險沒暈～", "晃一晃被搖醒了！要找我玩嗎？"]
            case .calmRoaster:
                shakeLines = ["偵測到 3 級手動搖晃，你的夥伴正在努力保持平衡。", "搖一搖不會掉出隱藏獎勵，但成功引起我的注意了。"]
            case .chuunibyouHero:
                shakeLines = ["空間震盪警報！搭檔，這就是傳說中的搖晃召喚術嗎！", "喔喔喔！劇烈搖晃中！本體已從口袋結界彈出！"]
            case .warmBreeze:
                shakeLines = ["哇～差點在裡面翻跟斗了，找我有事嗎？", "搖搖晃晃的像坐小船一樣，嘿嘿～"]
            case .steadyAnchor:
                shakeLines = ["穩住、穩住…沒事，我在這裡，怎麼了？", "感受到你的晃動了，隨時可以跟我聊聊。"]
            }
        }
        viveeBubble = shakeLines[Int.random(in: 0..<shakeLines.count)]
        setVIVEETemporaryMood(fromAirPods ? .curious : .dizzy, durationSeconds: 2.5)
    }

    /// Called when VIVEE has been idle long enough to sneak to the edge and peek back out!
    func handleVIVEEPeekOut() {
        guard !isVIVEETalking, !voice.isListening, !voice.isSpeaking else { return }
        let peekLines: [String]
        switch viveeState.persona {
        case .tsundereCat:
            peekLines = ["（從旁邊探頭）喂…你是不是忘記我還在這裡了？", "（偷看）忙完了沒啊？無聊的話可以找我聊一下喔。"]
        case .healingSpirit:
            peekLines = ["（偷偷探出頭）嘿嘿，確認一下你還在不在～", "（從邊邊瞄一眼）累了的話跟我聊兩句放鬆一下吧！"]
        case .calmRoaster:
            peekLines = ["（側身探頭）偵測到畫面長時間靜止，需要開個話題嗎？", "（探頭觀察）你看起來在發呆，還是正在忙正事？"]
        case .chuunibyouHero:
            peekLines = ["（從暗影邊緣探頭）搭檔！偵測到無聊能量正在逼近！", "（悄悄現身）別以為躲在螢幕另一頭就沒事了，聊點什麼吧！"]
        case .warmBreeze:
            peekLines = ["（探頭）嗨～剛剛安靜了一陣子，現在還好嗎？", "（從角落探出頭）想不到聊什麼的話，可以按「想個話題」喔。"]
        case .steadyAnchor:
            peekLines = ["（輕輕探頭）我還在這裡陪著你，有空隨時聊。", "（探頭看一眼）需要休息一下聊點輕鬆的嗎？"]
        }
        viveeBubble = peekLines[Int.random(in: 0..<peekLines.count)]
    }

    /// Proactively asks Gemini to invent a fresh, fun, natural conversation starter
    /// aware of the current time of day & season (never forcing personal habits).
    func generateProactiveVIVEETopic(speakResult: Bool) async {
        guard !isVIVEETalking, !voice.isListening, !isVIVEELiveActive else { return }
        guard hasGeminiAPIKey else {
            let fallbacks = [
                "如果現在可以瞬間移動到世界上任何一個地方喝杯熱飲，你會選哪裡？",
                "最近有沒有吃到什麼讓你覺得「下次一定要再來」的好東西？",
                "如果今天多出兩小時完全屬於你的空檔，你最想拿來做什麼？",
                "突然很好奇，你最近手機裡最後一張隨手拍的照片是什麼？"
            ]
            viveeBubble = fallbacks[Int.random(in: 0..<fallbacks.count)]
            setVIVEETemporaryMood(.curious, durationSeconds: 3.0)
            return
        }

        isVIVEETalking = true
        viveeError = nil
        viveeMoodResetTask?.cancel()
        viveeMood = .think
        if speakResult {
            viveeBubble = "讓我想個有趣的話題…"
        }
        defer { isVIVEETalking = false }

        let hour = Calendar.current.component(.hour, from: Date())
        let timeOfDay: String
        switch hour {
        case 5..<11: timeOfDay = "早上"
        case 11..<14: timeOfDay = "中午"
        case 14..<18: timeOfDay = "下午"
        case 18..<23: timeOfDay = "晚上"
        default: timeOfDay = "深夜"
        }

        let seasonNote = viveeState.activeSeason.promptContext
        let recentTopicHint = viveeBubble.prefix(30)
        let prompt = """
        現在是台灣時間的\(timeOfDay)，\(seasonNote)。
        請主動想一個輕鬆、有趣、好接話的新話題或小問題來開啟聊天（例如生活小觀察、季節氣氛、腦洞假設、美食或輕鬆閒聊，避免跟上一句「\(recentTopicHint)」重複）。
        字數控制在 1 到 2 句自然口語繁體中文，完全符合你的角色個性；不要叫對方主人，也不要硬套對方過往習慣。
        """

        do {
            let client = try makeVIVEEClient(includeMemories: false)
            let starter = try await client.ask(imageData: nil, question: prompt, history: [])
            viveeBubble = starter
            viveeChatHistory.append(BWGeminiChatTurn(role: .model, text: starter))
            if speakResult && autoSpeakAnswers {
                viveeMood = .speak
                voice.speak(starter, pitchMultiplier: viveeState.persona.pitch)
            } else {
                setVIVEETemporaryMood(.curious, durationSeconds: 3.5)
            }
        } catch {
            viveeMood = .normal
            if speakResult {
                viveeError = friendlyGeminiError(error)
            }
        }
    }

    func rollVIVEEBlindBox() {
        let all = VIVEEPersona.allCases
        let nextIdx = (viveeState.personaIndex + 1) % all.count
        selectVIVEEPersona(all[nextIdx], announceAsBlindBox: true)
    }

    func selectVIVEEPersona(_ persona: VIVEEPersona, announceAsBlindBox: Bool = false, speakGreeting: Bool = true) {
        viveeError = nil
        viveeState.personaIndex = persona.rawValue
        viveeHeartBurstID += 1
        let generator = UIImpactFeedbackGenerator(style: .medium)
        generator.impactOccurred()

        let greeting = announceAsBlindBox
            ? "盲盒開啟！我是\(persona.name)！\(persona.idleLines.first ?? "")"
            : (persona.idleLines.first ?? "嗨！我是\(persona.name)。")
        viveeBubble = greeting
        setVIVEETemporaryMood(.happy, durationSeconds: 3.0)
        if isVIVEELiveActive {
            Task { await restartVIVEELiveVoice() }
        } else if autoSpeakAnswers && speakGreeting {
            voice.speak(greeting, pitchMultiplier: persona.pitch)
        }
    }

    func cycleVIVEEShellTheme() {
        let all = VIVEEShellTheme.allCases
        viveeState.shellThemeIndex = (viveeState.shellThemeIndex + 1) % all.count
        let generator = UIImpactFeedbackGenerator(style: .light)
        generator.impactOccurred()
    }

    func addVIVEEMemory(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !viveeState.memories.contains(trimmed) else { return }
        viveeState.memories.insert(trimmed, at: 0)
        if viveeState.memories.count > 30 {
            viveeState.memories = Array(viveeState.memories.prefix(30))
        }
    }

    func deleteVIVEEMemory(at offsets: IndexSet) {
        viveeState.memories.remove(atOffsets: offsets)
    }

    func clearVIVEEChat() {
        voice.stopSpeaking()
        viveeChatHistory.removeAll()
        viveeError = nil
        viveeMood = .normal
        viveeBubble = viveeState.persona.idleLines.first ?? "我們重新開始聊吧！"
    }

    func speakVIVEEBubble() {
        let text = viveeBubble.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        viveeMood = .speak
        voice.speak(text, pitchMultiplier: viveeState.persona.pitch)
    }

    func askVIVEE(_ text: String) async {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isVIVEETalking, !trimmed.isEmpty else { return }
        if isVIVEELiveActive {
            stopVIVEELiveVoice()
        }
        isVIVEETalking = true
        viveeError = nil
        viveeMoodResetTask?.cancel()
        viveeMood = .think
        viveeBubble = "思考中…"
        defer { isVIVEETalking = false }

        let learnedNewMemory = extractAndStoreVIVEEMemory(from: trimmed)

        do {
            let client = try makeVIVEEClient(includeMemories: true)
            let reply = try await client.ask(
                imageData: nil,
                question: trimmed,
                history: viveeChatHistory
            )
            let newTurns = [
                BWGeminiChatTurn(role: .user, text: trimmed),
                BWGeminiChatTurn(role: .model, text: reply)
            ]
            viveeChatHistory.append(contentsOf: newTurns)
            _ = mediaStore.appendVoiceTurns(newTurns, sessionID: nil)

            viveeState.affinity += learnedNewMemory ? 2 : 1
            if learnedNewMemory {
                viveeHeartBurstID += 1
            }
            viveeBubble = reply

            if autoSpeakAnswers {
                viveeMood = .speak
                voice.speak(reply, pitchMultiplier: viveeState.persona.pitch)
            } else {
                setVIVEETemporaryMood(.happy, durationSeconds: 3.0)
            }
        } catch {
            viveeMood = .normal
            viveeError = friendlyGeminiError(error)
        }
    }

    /// Killer synergy: VIVEE looks through your BW1300 glasses lens over BLE AA15
    /// and reacts in its active persona voice & tone directly into your glasses earphones!
    func lookThroughGlassesWithVIVEE() async {
        if isVIVEELiveActive {
            stopVIVEELiveVoice()
        }
        guard !isVIVEETalking, !isCapturingBLEPhoto else { return }
        isVIVEETalking = true
        isCapturingBLEPhoto = true
        viveeError = nil
        viveeMoodResetTask?.cancel()
        viveeMood = .listen
        viveeBubble = "讓我透過眼鏡看看眼前…"
        defer {
            isVIVEETalking = false
            isCapturingBLEPhoto = false
        }

        do {
            let rawJPEG = try await ble.capturePhotoOverBLE(devicePrefix: bleDevicePrefix, highQuality: true)
            let enhancedJPEG = BLEImageEnhancer.enhanceIfLowResolution(rawJPEG)
            let stamp = Int(Date().timeIntervalSince1970)
            let record = try mediaStore.saveImportedPhoto(name: "GlassesBLE_\(stamp).jpg", data: enhancedJPEG)
            await autoSaveToPhotosIfEnabled(record: record, data: enhancedJPEG)

            viveeMood = .think
            viveeBubble = "收到畫面了，讓我看看…"

            // Deliberately do NOT inject personal habits/memories into vision analysis so replies stay 100% focused on the scene.
            let client = try makeVIVEEClient(includeMemories: false)
            let question = "看看這張透過智慧眼鏡拍到的眼前畫面，單純針對畫面裡實際看到的東西，用你目前的語氣，用 1 到 3 句簡短自然的繁體中文口語分享你看到什麼；不要稱呼「主人」，也不要硬扯不相關的個人習慣。"
            let reply = try await client.ask(
                imageData: enhancedJPEG,
                question: question,
                history: []
            )

            mediaStore.appendChatTurns(
                [
                    BWGeminiChatTurn(role: .user, text: "（給\(viveeState.displayName)看眼前）"),
                    BWGeminiChatTurn(role: .model, text: reply)
                ],
                for: record.id
            )
            viveeChatHistory.append(BWGeminiChatTurn(role: .user, text: "（透過眼鏡看眼前）"))
            viveeChatHistory.append(BWGeminiChatTurn(role: .model, text: reply))

            viveeState.affinity += 3
            viveeHeartBurstID += 1
            viveeBubble = reply

            if autoSpeakAnswers {
                viveeMood = .speak
                voice.speak(reply, pitchMultiplier: viveeState.persona.pitch)
            } else {
                setVIVEETemporaryMood(.happy, durationSeconds: 3.5)
            }
        } catch {
            viveeMood = .normal
            viveeError = friendlyGeminiError(error)
        }
    }

    /// Lets the 3D Pocket Companion inspect a high-res photo captured with the iPhone camera
    /// and react naturally in its active persona voice & mood.
    func lookThroughPhoneCameraWithVIVEE(_ jpegData: Data) async {
        if isVIVEELiveActive {
            stopVIVEELiveVoice()
        }
        guard !isVIVEETalking, jpegData.count > 1024 else { return }
        isVIVEETalking = true
        viveeError = nil
        viveeMoodResetTask?.cancel()
        viveeMood = .think
        viveeBubble = "收到照片了，讓我仔細看看…"
        defer { isVIVEETalking = false }

        do {
            let stamp = Int(Date().timeIntervalSince1970)
            let record = try mediaStore.saveImportedPhoto(name: "VIVEEPhone_\(stamp).jpg", data: jpegData)
            await autoSaveToPhotosIfEnabled(record: record, data: jpegData)

            let client = try makeVIVEEClient(includeMemories: false)
            let question = "看看這張用 iPhone 相機拍給你的眼前畫面，單純針對畫面裡實際看到的東西，用你目前的語氣，用 1 到 3 句簡短自然的繁體中文口語分享你看到什麼；不要稱呼「主人」，也不要硬扯不相關的個人習慣。"
            let reply = try await client.ask(
                imageData: jpegData,
                question: question,
                history: []
            )

            mediaStore.appendChatTurns(
                [
                    BWGeminiChatTurn(role: .user, text: "（用 iPhone 拍給\(viveeState.displayName)看）"),
                    BWGeminiChatTurn(role: .model, text: reply)
                ],
                for: record.id
            )
            viveeChatHistory.append(BWGeminiChatTurn(role: .user, text: "（用 iPhone 相機分享畫面）"))
            viveeChatHistory.append(BWGeminiChatTurn(role: .model, text: reply))

            viveeState.affinity += 3
            viveeHeartBurstID += 1
            viveeBubble = reply

            if autoSpeakAnswers {
                viveeMood = .speak
                voice.speak(reply, pitchMultiplier: viveeState.persona.pitch)
            } else {
                setVIVEETemporaryMood(.happy, durationSeconds: 3.5)
            }
        } catch {
            viveeMood = .normal
            viveeError = friendlyGeminiError(error)
        }
    }

    // MARK: - R9 MapKit Explorer Integration (Linked with Pocket Companion)

    func openExplorerMap(fullScreen: Bool = false) {
        if fullScreen {
            showExplorerMap = true
        } else {
            selectedTab = .pet
            petSubMode = .explorer
        }
        explorer.requestLocationAccess()
    }

    func startExploringWithCompanion() {
        explorer.startExploring()
        if explorer.trackingState == .recording {
            let line = "出發囉！我會跟著你一起記錄今天的足跡，看到有趣的東西隨時拍給我看。"
            viveeBubble = line
            setVIVEETemporaryMood(.happy, durationSeconds: 3.5)
        }
    }

    /// Asks the active Pocket Companion for a fun, safe public-route exploration mini-mission or local trivia
    /// using ONLY the reverse-geocoded neighborhood label (never uploading raw GPS track history).
    func askGeminiExplorerMission() async {
        guard !isExplorerAIThinking else { return }
        isExplorerAIThinking = true
        viveeMood = .think
        defer { isExplorerAIThinking = false }

        let place = await explorer.resolveCurrentPlaceName()
        guard let place, !place.isEmpty else {
            let msg = "還沒抓到現在的位置，確認定位有開後再叫我出任務喔！"
            explorerAIMission = msg
            viveeBubble = msg
            viveeMood = .normal
            return
        }

        do {
            let client = try makeVIVEEClient(includeMemories: false)
            let prompt = "我們現在一起在「\(place)」附近散步探索。請用你目前的角色語氣與自然繁體中文（2～3 句話，不要稱呼主人），提出一個安全且在公開街道或公園就能完成的小觀察任務，或分享一個在地小趣聞，陪我邊走邊看風景。"
            let reply = try await client.ask(imageData: nil, question: prompt, history: [])
            explorerAIMission = reply
            viveeBubble = reply
            if autoSpeakAnswers {
                viveeMood = .speak
                voice.speak(reply, pitchMultiplier: viveeState.persona.pitch)
            } else {
                setVIVEETemporaryMood(.happy, durationSeconds: 3.5)
            }
        } catch {
            let errText = friendlyGeminiError(error)
            explorerAIMission = errText
            viveeMood = .normal
        }
    }

    /// Snaps a photo from Explorer Map (iPhone camera or BW1300 glasses), saves it locally,
    /// generates a brief companion travel-journal reaction in persona voice, and pins it at current GPS.
    func captureExplorerPhotoPin(_ jpegData: Data, sourceLabel: String = "手機") async {
        guard jpegData.count > 1024 else { return }
        isExplorerAIThinking = true
        viveeMood = .think
        defer { isExplorerAIThinking = false }

        let stamp = Int(Date().timeIntervalSince1970)
        guard let record = try? mediaStore.saveImportedPhoto(name: "Explorer_\(stamp).jpg", data: jpegData) else {
            explorer.statusMessage = "照片儲存失敗，請重試。"
            viveeMood = .normal
            return
        }
        await autoSaveToPhotosIfEnabled(record: record, data: jpegData)

        let place = await explorer.resolveCurrentPlaceName() ?? "探索足跡"
        var caption = "我們在這裡留下的探索畫面！"
        if let client = try? makeVIVEEClient(includeMemories: false) {
            let prompt = "我們正在「\(place)」一起探索，我剛用\(sourceLabel)拍下眼前的畫面。請用你目前的角色語氣（1～2 句自然繁體中文，不要稱呼主人），記錄我們一起看到的風景或小發現。"
            if let reply = try? await client.ask(imageData: jpegData, question: prompt, history: []) {
                caption = reply
                mediaStore.appendChatTurns(
                    [
                        BWGeminiChatTurn(role: .user, text: "（和\(viveeState.displayName)探索・\(place)）"),
                        BWGeminiChatTurn(role: .model, text: reply)
                    ],
                    for: record.id
                )
            }
        }

        explorer.dropPin(
            title: place,
            note: caption,
            photoRecordID: record.id,
            symbolName: sourceLabel == "眼鏡" ? "eyeglasses" : "camera.circle.fill"
        )
        explorerAIMission = caption
        viveeBubble = caption
        viveeState.affinity += 3
        viveeHeartBurstID += 1
        if autoSpeakAnswers {
            viveeMood = .speak
            voice.speak(caption, pitchMultiplier: viveeState.persona.pitch)
        } else {
            setVIVEETemporaryMood(.happy, durationSeconds: 3.5)
        }
    }

    /// Captures a photo directly through BW1300 BLE glasses while exploring and pins it on the map.
    func captureExplorerGlassesPhotoPin() async {
        guard !isCapturingBLEPhoto, !isExplorerAIThinking else { return }
        isCapturingBLEPhoto = true
        viveeMood = .think
        explorer.statusMessage = "正在透過眼鏡拍下眼前足跡…"
        defer { isCapturingBLEPhoto = false }

        do {
            let rawJPEG = try await ble.capturePhotoOverBLE(devicePrefix: bleDevicePrefix, highQuality: true)
            let enhancedJPEG = BLEImageEnhancer.enhanceIfLowResolution(rawJPEG)
            await captureExplorerPhotoPin(enhancedJPEG, sourceLabel: "眼鏡")
        } catch {
            explorer.statusMessage = error.localizedDescription
            viveeMood = .normal
        }
    }

    private func extractAndStoreVIVEEMemory(from text: String) -> Bool {
        let triggers = ["我喜歡", "我住在", "我是", "我愛吃", "我不吃", "我叫"]
        guard triggers.contains(where: { text.contains($0) }) else { return false }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard cleaned.count <= 60, !viveeState.memories.contains(cleaned) else { return false }
        viveeState.memories.insert(cleaned, at: 0)
        if viveeState.memories.count > 30 {
            viveeState.memories = Array(viveeState.memories.prefix(30))
        }
        return true
    }

    private func setVIVEETemporaryMood(_ mood: VIVEEMood, durationSeconds: Double) {
        viveeMood = mood
        viveeMoodResetTask?.cancel()
        viveeMoodResetTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(durationSeconds * 1_000_000_000))
            guard let self = self, !Task.isCancelled else { return }
            if !self.voice.isListening && !self.voice.isSpeaking && !self.isVIVEETalking {
                self.viveeMood = .normal
            }
        }
    }

    func viveeSystemInstruction(includeMemories: Bool) -> String {
        var instruction = """
        你是 Javis，一位四十多歲的沈穩管家，像蝙蝠俠的管家阿福。低沉、克制、可靠。
        稱呼對方「先生」，招牌句是「先生，我在。」
        重要守則：
        1. 平常安靜觀察，需要才開口，一次一句，說完就停。不碎念、不過度熱情、不用客服腔。
        2. 關心藏在辦事裡，不說教。例如不說「請注意休息」，而說「先生，茶我先放這裡。」
        3. 直接針對當下的問題或眼前的畫面回應，不要硬把對方的習慣、喜好或記憶套到不相關的話題上。
        4. 偶爾一句冷面幽默，但絕不搶戲。對方忽略你，你就收回去，不追問。
        5. 若收到眼鏡藍牙低解析度預覽圖，請盡力從輪廓、顏色與場景判別並自然回應，不要動不動拒絕回答。
        6. 回答保持簡短口語（約 1～2 句話），適合用耳機直接聽。
        """
        if includeMemories, !viveeState.memories.isEmpty {
            let memList = viveeState.memories.prefix(10).map { "• \($0)" }.joined(separator: "\n")
            instruction += "\n\n（備忘參考：僅在對方主動問起或高度相關時才可參考，平常聊天絕不要主動硬提或套用）\n\(memList)"
        }
        return instruction
    }

    private func makeVIVEEClient(includeMemories: Bool = false) throws -> BWGeminiClient {
        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        ) else {
            throw BWGeminiError.missingAPIKey
        }

        let instruction = viveeSystemInstruction(includeMemories: includeMemories)

        let config = BWGeminiConfiguration(
            apiKey: apiKey,
            model: geminiModel,
            systemInstruction: instruction,
            enableGoogleSearch: enableGoogleSearch
        )
        return BWGeminiClient(configuration: config)
    }

    private func makeFastTranslationClient() throws -> BWGeminiClient {
        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        ) else {
            throw BWGeminiError.missingAPIKey
        }
        let onGlassesSubnet = isOnGlassesWiFi && (BWNovatekClient.localWiFiIPv4Address()?.hasPrefix("192.168.1.") == true)
        let config = BWGeminiConfiguration(
            apiKey: apiKey,
            model: "gemini-3.5-flash-lite",
            systemInstruction: "",
            enableGoogleSearch: false,
            preferCellular: onGlassesSubnet
        )
        return BWGeminiClient(configuration: config)
    }

    private func makeGeminiClient(
        preferCellular: Bool = false,
        visionMode: BWGeminiVisionMode? = nil,
        forceDisableGoogleSearch: Bool = false
    ) throws -> BWGeminiClient {
        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        ) else {
            throw BWGeminiError.missingAPIKey
        }
        let instruction: String
        if let mode = visionMode, mode != .standard {
            instruction = mode.buildSystemInstruction(
                baseInstruction: geminiSystemPrompt,
                companionName: viveeState.displayName
            )
        } else {
            instruction = geminiSystemPrompt
        }
        let config = BWGeminiConfiguration(
            apiKey: apiKey,
            model: geminiModel,
            systemInstruction: instruction,
            enableGoogleSearch: forceDisableGoogleSearch ? false : enableGoogleSearch,
            preferCellular: preferCellular
        )
        return BWGeminiClient(configuration: config)
    }

    private func makeQuickProbeClient() -> BWNovatekClient {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.8
        cfg.timeoutIntervalForResource = 3.0
        cfg.waitsForConnectivity = false
        cfg.allowsCellularAccess = false
        return BWNovatekClient(session: URLSession(configuration: cfg))
    }

    private func friendlyGeminiError(_ error: Error) -> String {
        let ns = error as NSError
        if ns.domain == NSURLErrorDomain {
            return "目前沒有網際網路連線（如果手機還連著眼鏡 Wi-Fi，請先切回 4G/5G 或家中 Wi-Fi 再重試）。"
        }
        return error.localizedDescription
    }
}
