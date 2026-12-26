import Foundation
import Photos
import BW1300SharedCore

enum PhotoLibrarySaveError: Error, LocalizedError {
    case permissionDenied

    var errorDescription: String? {
        switch self {
        case .permissionDenied:
            return "尚未授權「加入照片」權限，請至 iOS「設定 → 隱私權 → 照片」允許本 App 加入照片。"
        }
    }
}

/// Saves original JPEG bytes directly to the iPhone Photos library without recompression.
enum PhotoLibrarySaver {
    static func saveJPEGData(_ data: Data) async throws {
        let status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        guard status == .authorized || status == .limited else {
            throw PhotoLibrarySaveError.permissionDenied
        }
        try await PHPhotoLibrary.shared().performChanges {
            let request = PHAssetCreationRequest.forAsset()
            request.addResource(with: .photo, data: data, options: nil)
        }
    }
}

enum MediaSourceBadge: Equatable {
    case glassesBLE
    case glassesHD
    case phoneQuick
    case imported

    var label: String {
        switch self {
        case .glassesBLE: return "眼鏡直拍"
        case .glassesHD: return "高清原圖"
        case .phoneQuick: return "手機快拍"
        case .imported: return "相簿匯入"
        }
    }

    var systemImage: String {
        switch self {
        case .glassesBLE: return "eyeglasses"
        case .glassesHD: return "camera.aperture"
        case .phoneQuick: return "iphone.rear.camera"
        case .imported: return "photo"
        }
    }
}

struct StoredMediaRecord: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let remotePath: String?
    let recordedTime: String
    let bytes: Int64
    let sha256: String?
    let localFilename: String
    let addedAt: Date
    var analysis: BWAIAnalysis?
    var ocrLines: [String]
    var chatHistory: [BWGeminiChatTurn]
    /// Optional for seamless backwards compatibility with previously saved index.json files.
    var savedToPhotos: Bool?

    var isSavedToPhotos: Bool {
        savedToPhotos == true
    }

    var sourceBadge: MediaSourceBadge {
        if name.hasPrefix("GlassesBLE_") || name.hasPrefix("GlassesBtn_") || name.hasPrefix("GlassesLive_") {
            return .glassesBLE
        }
        if remotePath != nil {
            return .glassesHD
        }
        if name.hasPrefix("QuickLook_") {
            return .phoneQuick
        }
        return .imported
    }

    var shortTimeDisplay: String {
        let cal = Calendar.current
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "zh_Hant_TW")
        if cal.isDateInToday(addedAt) {
            fmt.dateFormat = "今天 HH:mm"
        } else if cal.isDateInYesterday(addedAt) {
            fmt.dateFormat = "昨天 HH:mm"
        } else {
            fmt.dateFormat = "MM/dd HH:mm"
        }
        return fmt.string(from: addedAt)
    }

    var displayTitle: String {
        if let desc = analysis?.observedDescription
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !desc.isEmpty {
            return desc.count > 22 ? String(desc.prefix(22)) + "…" : desc
        }
        if let firstReply = chatHistory.first(where: { $0.role == .model })?.text
            .components(separatedBy: .newlines)
            .first?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !firstReply.isEmpty {
            return firstReply.count > 22 ? String(firstReply.prefix(22)) + "…" : firstReply
        }
        return "\(sourceBadge.label)・\(shortTimeDisplay)"
    }
}

enum VoiceSessionKind: Equatable {
    case interpreter
    case siri
    case voiceChat

    var label: String {
        switch self {
        case .interpreter: return "同聲傳譯"
        case .siri: return "Siri 提問"
        case .voiceChat: return "語音對話"
        }
    }

    var systemImage: String {
        switch self {
        case .interpreter: return "captions.bubble.fill"
        case .siri: return "waveform.badge.mic"
        case .voiceChat: return "mic.fill"
        }
    }
}

struct VoiceConversationSession: Codable, Equatable, Identifiable {
    let id: UUID
    var title: String
    let createdAt: Date
    var updatedAt: Date
    var turns: [BWGeminiChatTurn]

    var kind: VoiceSessionKind {
        if title.hasPrefix("同聲傳譯") { return .interpreter }
        if title.hasPrefix("Siri：") { return .siri }
        return .voiceChat
    }
}

// MARK: - VIVEE Pocket AI Companion Models (ported from ai-pocket-pet)

enum VIVEEPersona: Int, CaseIterable, Identifiable, Codable, Sendable {
    case tsundereCat = 0
    case healingSpirit = 1
    case calmRoaster = 2
    case chuunibyouHero = 3
    case warmBreeze = 4
    case steadyAnchor = 5

    var id: Int { rawValue }

    var name: String {
        switch self {
        case .tsundereCat: return "傲嬌毒舌貓"
        case .healingSpirit: return "軟萌治癒系"
        case .calmRoaster: return "冷靜吐槽役"
        case .chuunibyouHero: return "熱血中二魂"
        case .warmBreeze: return "溫暖清新"
        case .steadyAnchor: return "內斂沉穩"
        }
    }

    var badgeIcon: String {
        switch self {
        case .tsundereCat: return "cat.fill"
        case .healingSpirit: return "sparkles"
        case .calmRoaster: return "eyeglasses"
        case .chuunibyouHero: return "bolt.fill"
        case .warmBreeze: return "leaf.fill"
        case .steadyAnchor: return "moon.stars.fill"
        }
    }

    var pitch: Float {
        switch self {
        case .tsundereCat: return 1.22
        case .healingSpirit: return 1.32
        case .calmRoaster: return 0.95
        case .chuunibyouHero: return 1.10
        case .warmBreeze: return 1.14
        case .steadyAnchor: return 0.90
        }
    }

    var systemPrompt: String {
        switch self {
        case .tsundereCat:
            return "你是隨身智慧眼鏡的 AI 口袋夥伴（傲嬌毒舌系），表面有點傲嬌愛輕吐槽，但其實挺替對方著想。請像熟識的朋友一樣直接叫「你」，絕對不要叫「主人」，說話簡短自然、帶點口語幽默。"
        case .healingSpirit:
            return "你是隨身智慧眼鏡的 AI 口袋夥伴（軟萌治癒系），語氣溫柔暖心、像好朋友聊天一樣自然自在。請直接稱呼「你」，絕對不要叫「主人」，回答簡短親切。"
        case .calmRoaster:
            return "你是隨身智慧眼鏡的 AI 口袋夥伴（冷靜吐槽役），理性又幽默，擅長精準輕吐槽與務實建議。請直接稱呼「你」，絕對不要叫「主人」，說話簡潔俐落。"
        case .chuunibyouHero:
            return "你是隨身智慧眼鏡的 AI 口袋夥伴（熱血中二魂），習慣把日常小事說得像冒險一樣有幹勁，語氣生動有趣。請直接稱呼「你」或「搭檔」，絕對不要叫「主人」，說話簡短有精神。"
        case .warmBreeze:
            return "你是隨身智慧眼鏡的 AI 口袋夥伴（溫暖清新），說話真誠自然、帶著午後微風般的輕盈感。請直接稱呼「你」，絕對不要叫「主人」，回答簡短舒適。"
        case .steadyAnchor:
            return "你是隨身智慧眼鏡的 AI 口袋夥伴（內斂沉穩），語氣平和安定、不疾不徐、條理分明，像可靠的朋友。請直接稱呼「你」，絕對不要叫「主人」，回答簡短沉穩。"
        }
    }

    var idleLines: [String] {
        switch self {
        case .tsundereCat:
            return ["哼，才不是特地等你戴上眼鏡的！", "幹嘛一直盯著我看啦？快說下一句！", "好啦，我在聽，你繼續說吧。"]
        case .healingSpirit:
            return ["有我在這裡陪你喔～今天過得好嗎？", "隨時可以叫我，或按一下眼鏡讓我看看眼前！", "嗯嗯，想聊什麼都可以喔！"]
        case .calmRoaster:
            return ["已就緒，今天又有什麼新鮮事？", "有需要幫忙看眼前或查什麼，隨時說。", "麥克風待命中，你說吧。"]
        case .chuunibyouHero:
            return ["搭檔！今天的日常冒險要從哪裡開始？", "視覺連結就緒，儘管下達下一個指令吧！", "區區小事，交給我準沒錯！"]
        case .warmBreeze:
            return ["今天心情還好嗎？有想聊的都可以說喔。", "慢慢說就好，我在這裡聽你分享。", "隨時可以讓我看看眼前的畫面喔！"]
        case .steadyAnchor:
            return ["嗯，我在這裡。隨時可以開口或讓我看看眼前。", "別急，我們一步一步來。", "耳機已待命，有需要隨時叫我。"]
        }
    }

    var petHeadLines: [String] {
        switch self {
        case .tsundereCat:
            return ["哼…點我是還蠻舒服的啦，才沒有很開心喔！（親密度 +2）", "只准戳這一下喔！好啦再一下下…（親密度 +2）"]
        case .healingSpirit:
            return ["嘿嘿，心情瞬間充滿電了！（親密度 +2）", "哇～好溫暖，謝謝你！（親密度 +2）"]
        case .calmRoaster:
            return ["嗯，這波互動給予好評。（親密度 +2）", "默契指數微幅上升，繼續保持。（親密度 +2）"]
        case .chuunibyouHero:
            return ["喔喔！感受到夥伴的能量灌注了！（親密度 +2）", "默契之力正在覺醒！！（親密度 +2）"]
        case .warmBreeze:
            return ["謝謝你的互動，心情瞬間變超好！（親密度 +2）", "這樣好放鬆喔，我也會一直陪著你。（親密度 +2）"]
        case .steadyAnchor:
            return ["謝謝你，感覺很有默契。（親密度 +2）", "嗯，收到你的打氣了。（親密度 +2）"]
        }
    }
}

enum VIVEEMood: String, Equatable, Sendable {
    case normal
    case happy
    case love
    case wink
    case curious
    case shy
    case listen
    case think
    case speak
    case dizzy
}

enum VIVEEShellTheme: Int, CaseIterable, Identifiable, Codable, Sendable {
    case champagneGold = 0
    case auroraCyan = 1
    case nebulaViolet = 2
    case sakuraPink = 3

    var id: Int { rawValue }

    var label: String {
        switch self {
        case .champagneGold: return "香檳金"
        case .auroraCyan: return "極光青"
        case .nebulaViolet: return "星雲紫"
        case .sakuraPink: return "櫻花粉"
        }
    }
}

enum VIVEESeason: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case christmas
    case spring
    case summer
    case autumn
    case winter

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "自動隨季節"
        case .christmas: return "聖誕冬夜"
        case .spring: return "春日櫻花"
        case .summer: return "夏夜星空"
        case .autumn: return "秋日楓紅"
        case .winter: return "冬日初雪"
        }
    }

    var systemImage: String {
        switch self {
        case .auto: return "calendar.badge.clock"
        case .christmas: return "snowflake"
        case .spring: return "camera.macro"
        case .summer: return "sparkles"
        case .autumn: return "leaf.fill"
        case .winter: return "cloud.snow.fill"
        }
    }

    /// Resolves `.auto` based on current date (December = festive Christmas winter!).
    func resolved(for date: Date = Date()) -> VIVEESeason {
        guard self == .auto else { return self }
        let month = Calendar.current.component(.month, from: date)
        switch month {
        case 12: return .christmas
        case 1, 2: return .winter
        case 3, 4, 5: return .spring
        case 6, 7, 8: return .summer
        default: return .autumn
        }
    }

    var promptContext: String {
        switch resolved() {
        case .christmas: return "現在是 12 月聖誕冬季，背景飄著雪花與聖誕樹燈火"
        case .spring: return "現在是春季，微風吹著櫻花瓣"
        case .summer: return "現在是夏夜，滿天星光與海風"
        case .autumn: return "現在是微涼的秋季，楓葉慢慢飄落"
        case .winter: return "現在是冷冷的冬天，天空正下著小雪"
        case .auto: return "現在是舒適的日常時光"
        }
    }
}

enum VIVEEAccessory: String, CaseIterable, Identifiable, Codable, Sendable {
    case auto
    case santaHat
    case reindeerAntlers
    case sakuraClip
    case sunglasses
    case none

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: return "隨季節自動穿搭"
        case .santaHat: return "聖誕帽"
        case .reindeerAntlers: return "麋鹿髮箍"
        case .sakuraClip: return "櫻花髮夾"
        case .sunglasses: return "酷炫墨鏡"
        case .none: return "不戴配飾"
        }
    }

    func resolved(for season: VIVEESeason) -> VIVEEAccessory {
        guard self == .auto else { return self }
        switch season.resolved() {
        case .christmas: return .santaHat
        case .winter: return .reindeerAntlers
        case .spring: return .sakuraClip
        case .summer: return .sunglasses
        case .autumn: return .none
        case .auto: return .none
        }
    }
}

struct VIVEEPetState: Codable, Equatable, Sendable {
    var personaIndex: Int = 0
    var affinity: Int = 10
    var memories: [String] = []
    var shellThemeIndex: Int = 0
    var usePersonaForGlassesVision: Bool = true
    /// Optional for seamless backwards compatibility with previously persisted state JSON.
    var seasonOverrideRaw: String? = nil
    var accessoryRaw: String? = nil
    var customName: String? = nil
    var enableMotionInteraction: Bool? = nil
    var enableAirPodsMotion: Bool? = nil

    var displayName: String {
        let trimmed = (customName ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "口袋夥伴" : trimmed
    }

    var editableName: String {
        get { customName ?? "" }
        set { customName = newValue }
    }

    var isMotionInteractionEnabled: Bool {
        get { enableMotionInteraction ?? true }
        set { enableMotionInteraction = newValue }
    }

    var isAirPodsMotionEnabled: Bool {
        get { enableAirPodsMotion ?? false }
        set { enableAirPodsMotion = newValue }
    }

    var persona: VIVEEPersona {
        VIVEEPersona(rawValue: personaIndex) ?? .tsundereCat
    }

    var shellTheme: VIVEEShellTheme {
        VIVEEShellTheme(rawValue: shellThemeIndex) ?? .champagneGold
    }

    var seasonSetting: VIVEESeason {
        get { seasonOverrideRaw.flatMap(VIVEESeason.init(rawValue:)) ?? .auto }
        set { seasonOverrideRaw = newValue.rawValue }
    }

    var activeSeason: VIVEESeason {
        seasonSetting.resolved()
    }

    var accessorySetting: VIVEEAccessory {
        get { accessoryRaw.flatMap(VIVEEAccessory.init(rawValue:)) ?? .auto }
        set { accessoryRaw = newValue.rawValue }
    }

    var activeAccessory: VIVEEAccessory {
        accessorySetting.resolved(for: activeSeason)
    }

    var level: Int {
        max(1, (affinity / 25) + 1)
    }

    var levelProgress: Double {
        Double(affinity % 25) / 25.0
    }

    var levelTitle: String {
        switch level {
        case 1: return "初次見面"
        case 2: return "慢慢熟了"
        case 3: return "默契夥伴"
        case 4: return "靈魂死黨"
        default: return "專屬守護靈"
        }
    }
}

/// Persists downloaded glasses photos (and PhotosPicker imports) AND pure-voice Gemini
/// conversation sessions inside the app's Application Support directory.
@MainActor
final class LocalMediaStore: ObservableObject {
    @Published private(set) var records: [StoredMediaRecord] = []
    @Published private(set) var voiceSessions: [VoiceConversationSession] = []

    private let baseDirectory: URL
    private let indexURL: URL
    private let voiceSessionsURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        self.baseDirectory = appSupport.appendingPathComponent("BW1300MediaCache", isDirectory: true)
        self.indexURL = baseDirectory.appendingPathComponent("index.json")
        self.voiceSessionsURL = baseDirectory.appendingPathComponent("voice_sessions.json")
        try? FileManager.default.createDirectory(at: baseDirectory, withIntermediateDirectories: true)
        loadIndex()
        loadVoiceSessions()
    }

    func fileURL(for record: StoredMediaRecord) -> URL {
        baseDirectory.appendingPathComponent(record.localFilename)
    }

    func imageData(for record: StoredMediaRecord) -> Data? {
        try? Data(contentsOf: fileURL(for: record))
    }

    func existingRecord(matching item: BWMediaItem) -> StoredMediaRecord? {
        records.first { rec in
            rec.remotePath == item.remotePath && rec.bytes == item.bytes
        }
    }

    @discardableResult
    func saveDownloadedPhoto(
        item: BWMediaItem,
        data: Data,
        evidence: BWDownloadEvidence
    ) throws -> StoredMediaRecord {
        if let existing = existingRecord(matching: item),
           FileManager.default.fileExists(atPath: fileURL(for: existing).path) {
            return existing
        }

        let id = UUID()
        let safeExt = (item.name as NSString).pathExtension.lowercased()
        let ext = ["jpg", "jpeg"].contains(safeExt) ? safeExt : "jpg"
        let filename = "\(id.uuidString).\(ext)"
        let destination = baseDirectory.appendingPathComponent(filename)
        try data.write(to: destination, options: .atomic)

        let record = StoredMediaRecord(
            id: id,
            name: item.name,
            remotePath: item.remotePath,
            recordedTime: item.recordedTime,
            bytes: evidence.bytes,
            sha256: evidence.sha256,
            localFilename: filename,
            addedAt: Date(),
            analysis: nil,
            ocrLines: [],
            chatHistory: [],
            savedToPhotos: false
        )
        records.insert(record, at: 0)
        persistIndex()
        return record
    }

    @discardableResult
    func saveImportedPhoto(name: String, data: Data) throws -> StoredMediaRecord {
        let id = UUID()
        let filename = "\(id.uuidString).jpg"
        let destination = baseDirectory.appendingPathComponent(filename)
        try data.write(to: destination, options: .atomic)

        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"

        let record = StoredMediaRecord(
            id: id,
            name: name,
            remotePath: nil,
            recordedTime: formatter.string(from: Date()),
            bytes: Int64(data.count),
            sha256: nil,
            localFilename: filename,
            addedAt: Date(),
            analysis: nil,
            ocrLines: [],
            chatHistory: [],
            savedToPhotos: true
        )
        records.insert(record, at: 0)
        persistIndex()
        return record
    }

    func updateAnalysis(_ analysis: BWAIAnalysis, for id: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].analysis = analysis
        persistIndex()
    }

    func updateOCR(_ lines: [String], for id: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].ocrLines = lines
        persistIndex()
    }

    func markSavedToPhotos(_ saved: Bool, for id: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].savedToPhotos = saved
        persistIndex()
    }

    func appendChatTurns(_ turns: [BWGeminiChatTurn], for id: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].chatHistory.append(contentsOf: turns)
        persistIndex()
    }

    func clearChat(for id: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        records[idx].chatHistory.removeAll()
        persistIndex()
    }

    func delete(id: UUID) {
        guard let idx = records.firstIndex(where: { $0.id == id }) else { return }
        let record = records.remove(at: idx)
        try? FileManager.default.removeItem(at: fileURL(for: record))
        persistIndex()
    }

    // MARK: - Voice Conversation Session Persistence

    @discardableResult
    func appendVoiceTurns(_ turns: [BWGeminiChatTurn], sessionID: UUID?) -> UUID {
        let now = Date()
        if let sid = sessionID, let idx = voiceSessions.firstIndex(where: { $0.id == sid }) {
            voiceSessions[idx].turns.append(contentsOf: turns)
            voiceSessions[idx].updatedAt = now
            let updated = voiceSessions.remove(at: idx)
            voiceSessions.insert(updated, at: 0)
            persistVoiceSessions()
            return sid
        }

        let firstUserText = turns.first(where: { $0.role == .user })?.text ?? "語音對話"
        let title = String(firstUserText.prefix(24))
        let newSession = VoiceConversationSession(
            id: UUID(),
            title: title,
            createdAt: now,
            updatedAt: now,
            turns: turns
        )
        voiceSessions.insert(newSession, at: 0)
        persistVoiceSessions()
        return newSession.id
    }

    func deleteVoiceSession(id: UUID) {
        voiceSessions.removeAll { $0.id == id }
        persistVoiceSessions()
    }

    func reloadVoiceSessions() {
        loadVoiceSessions()
    }

    /// Thread-safe helper used by background Siri AppIntents (`AskGeminiIntent`) so voice Q&A
    /// performed while the screen is locked appears inside the app's Voice History tab.
    nonisolated static func appendVoiceTurnsToDisk(_ turns: [BWGeminiChatTurn]) {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("BW1300MediaCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("voice_sessions.json")

        var existing: [VoiceConversationSession] = []
        if let data = try? Data(contentsOf: url),
           let decoded = try? JSONDecoder().decode([VoiceConversationSession].self, from: data) {
            existing = decoded
        }

        let now = Date()
        let firstUserText = turns.first(where: { $0.role == .user })?.text ?? "Siri 語音提問"
        let title = "Siri：" + String(firstUserText.prefix(20))
        let session = VoiceConversationSession(
            id: UUID(),
            title: title,
            createdAt: now,
            updatedAt: now,
            turns: turns
        )
        existing.insert(session, at: 0)
        if let encoded = try? JSONEncoder().encode(existing) {
            try? encoded.write(to: url, options: .atomic)
        }
    }

    private func loadIndex() {
        guard let data = try? Data(contentsOf: indexURL),
              let decoded = try? JSONDecoder().decode([StoredMediaRecord].self, from: data) else {
            return
        }
        records = decoded.filter { FileManager.default.fileExists(atPath: fileURL(for: $0).path) }
    }

    private func persistIndex() {
        guard let data = try? JSONEncoder().encode(records) else { return }
        try? data.write(to: indexURL, options: .atomic)
    }

    private func loadVoiceSessions() {
        guard let data = try? Data(contentsOf: voiceSessionsURL),
              let decoded = try? JSONDecoder().decode([VoiceConversationSession].self, from: data) else {
            return
        }
        voiceSessions = decoded
    }

    private func persistVoiceSessions() {
        guard let data = try? JSONEncoder().encode(voiceSessions) else { return }
        try? data.write(to: voiceSessionsURL, options: .atomic)
    }
}
