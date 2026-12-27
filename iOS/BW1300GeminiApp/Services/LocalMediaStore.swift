import Foundation
import Darwin
import Combine
import CoreLocation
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
            return ["哼…點我是還蠻舒服的啦，才沒有很開心喔！", "只准戳這一下喔！好啦再一下下…"]
        case .healingSpirit:
            return ["嘿嘿，心情瞬間充滿電了！", "哇～好溫暖，謝謝你！"]
        case .calmRoaster:
            return ["嗯，這波互動給予好評。", "默契指數微幅上升，繼續保持。"]
        case .chuunibyouHero:
            return ["喔喔！感受到夥伴的能量灌注了！", "默契之力正在覺醒！！"]
        case .warmBreeze:
            return ["謝謝你的互動，心情瞬間變超好！", "這樣好放鬆喔，我也會一直陪著你。"]
        case .steadyAnchor:
            return ["謝謝你，感覺很有默契。", "嗯，收到你的打氣了。"]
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

/// A durable write/read failure is distinct from camera, BLE or Gemini errors.
struct MediaPersistenceError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// All App and Siri writers use the same advisory lock and re-read disk inside
/// the critical section. Non-blocking acquisition avoids stalling the UI if a
/// different process is suspended while holding the lock.
enum MediaPersistenceIO {
    static func defaultDirectory() throws -> URL {
        guard let root = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else {
            throw MediaPersistenceError(message: "無法取得本機資料目錄，未儲存紀錄。")
        }
        return root.appendingPathComponent("BW1300MediaCache", isDirectory: true)
    }

    static func withLock<T>(at directory: URL, _ body: () throws -> T) throws -> T {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        } catch {
            throw MediaPersistenceError(message: "無法建立或存取本機資料目錄（\(error.localizedDescription)）。")
        }
        let lockURL = directory.appendingPathComponent(".persistence.lock")
        let fd = lockURL.path.withCString { path in
            Darwin.open(path, O_CREAT | O_RDWR, mode_t(S_IRUSR | S_IWUSR))
        }
        guard fd >= 0 else {
            throw MediaPersistenceError(message: "無法開啟本機紀錄鎖（錯誤 \(errno)），未變更紀錄。")
        }
        defer { _ = Darwin.close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            throw MediaPersistenceError(message: "本機紀錄目前無法鎖定（可能正由 Siri 或 App 儲存），請稍後重試。")
        }
        defer { _ = flock(fd, LOCK_UN) }
        return try body()
    }

    static func isMissing(_ error: Error) -> Bool {
        let ns = error as NSError
        return ns.domain == NSCocoaErrorDomain &&
            (ns.code == NSFileReadNoSuchFileError || ns.code == NSFileNoSuchFileError)
    }

    /// Only a genuinely absent file is treated as a new store. Decode failure,
    /// locked data protection, permissions, etc. must NEVER become an empty list.
    static func read<T: Decodable>(_ type: T.Type, from url: URL, allowMissing: Bool) throws -> T? {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch {
            if allowMissing && isMissing(error) { return nil }
            throw MediaPersistenceError(message: "無法讀取 \(url.lastPathComponent)，已停止變更以保護既有紀錄（\(error.localizedDescription)）。")
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw MediaPersistenceError(message: "\(url.lastPathComponent) 格式無法讀取，已停止變更；請保留原始檔案。")
        }
    }

    static func atomicWrite(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: .atomic)
    }

    static func write<T: Encodable>(_ value: T, to url: URL,
                                    writer: (Data, URL) throws -> Void = MediaPersistenceIO.atomicWrite) throws {
        do {
            let data = try JSONEncoder().encode(value)
            try writer(data, url)
        } catch {
            throw MediaPersistenceError(message: "無法儲存 \(url.lastPathComponent)，本次變更未提交（\(error.localizedDescription)）。")
        }
    }

    static func writePhoto(_ data: Data, to url: URL) throws {
        do {
            try data.write(to: url, options: .atomic)
        } catch {
            throw MediaPersistenceError(message: "照片寫入失敗，未儲存紀錄（\(error.localizedDescription)）。")
        }
    }

    static func hasFile(at url: URL) throws -> Bool {
        do {
            _ = try FileManager.default.attributesOfItem(atPath: url.path)
            return true
        } catch {
            if isMissing(error) { return false }
            throw MediaPersistenceError(message: "無法確認本機照片狀態（\(error.localizedDescription)）。")
        }
    }

    static func removePhoto(at url: URL) throws {
        do {
            try FileManager.default.removeItem(at: url)
        } catch {
            if isMissing(error) { return }
            throw MediaPersistenceError(message: "照片快取未能刪除（\(error.localizedDescription)）。")
        }
    }
}

/// Persists downloaded/imported photos and voice sessions. In-memory lists
/// reflect committed disk data, not optimistic mutations.
@MainActor
final class LocalMediaStore: ObservableObject {
    @Published private(set) var records: [StoredMediaRecord] = []
    @Published private(set) var voiceSessions: [VoiceConversationSession] = []
    @Published private(set) var loadError: String?

    private let baseDirectory: URL?
    private let writeJSON: (Data, URL) throws -> Void

    // The test directory and writer allow deterministic disk-failure fixtures.
    // Production always uses the default atomic writer.
    init(baseDirectory: URL? = nil,
         writeJSON: @escaping (Data, URL) throws -> Void = MediaPersistenceIO.atomicWrite) {
        self.baseDirectory = baseDirectory ?? (try? MediaPersistenceIO.defaultDirectory())
        self.writeJSON = writeJSON
        reloadFromDisk()
    }

    func reloadFromDisk() {
        var failures: [String] = []
        do {
            let directory = try requireDirectory()
            records = try MediaPersistenceIO.withLock(at: directory) {
                try readIndex(in: directory)
            }
        } catch {
            failures.append(error.localizedDescription)
        }
        do {
            try reloadVoiceSessions()
        } catch {
            failures.append(error.localizedDescription)
        }
        loadError = failures.isEmpty ? nil : failures.joined(separator: "\n")
    }

    private func requireDirectory() throws -> URL {
        guard let baseDirectory else {
            throw MediaPersistenceError(message: "無法取得本機資料目錄，未儲存紀錄。")
        }
        return baseDirectory
    }

    private func indexURL(in directory: URL) -> URL {
        directory.appendingPathComponent("index.json")
    }

    private func readIndex(in directory: URL) throws -> [StoredMediaRecord] {
        try MediaPersistenceIO.read([StoredMediaRecord].self, from: indexURL(in: directory),
                                    allowMissing: records.isEmpty) ?? []
    }

    private func photoURL(for record: StoredMediaRecord, in directory: URL) -> URL {
        directory.appendingPathComponent(record.localFilename)
    }

    // Used by SwiftUI thumbnail rendering, where a missing/unavailable image
    // produces a placeholder rather than mutating state during view rendering.
    func imageData(for record: StoredMediaRecord) -> Data? {
        try? readImageData(for: record)
    }

    func readImageData(for record: StoredMediaRecord) throws -> Data {
        let directory = try requireDirectory()
        do {
            return try Data(contentsOf: photoURL(for: record, in: directory))
        } catch {
            throw MediaPersistenceError(message: "無法讀取本機照片，請確認照片仍存在或稍後重試（\(error.localizedDescription)）。")
        }
    }

    func existingRecord(matching item: BWMediaItem) -> StoredMediaRecord? {
        guard let baseDirectory else { return nil }
        return records.first { rec in
            rec.remotePath == item.remotePath && rec.bytes == item.bytes &&
                FileManager.default.fileExists(atPath: photoURL(for: rec, in: baseDirectory).path)
        }
    }

    @discardableResult
    func saveDownloadedPhoto(item: BWMediaItem, data: Data, evidence: BWDownloadEvidence) throws -> StoredMediaRecord {
        let id = UUID()
        let safeExt = (item.name as NSString).pathExtension.lowercased()
        let ext = ["jpg", "jpeg"].contains(safeExt) ? safeExt : "jpg"
        let record = StoredMediaRecord(
            id: id, name: item.name, remotePath: item.remotePath, recordedTime: item.recordedTime,
            bytes: evidence.bytes, sha256: evidence.sha256, localFilename: "\(id.uuidString).\(ext)",
            addedAt: Date(), analysis: nil, ocrLines: [], chatHistory: [], savedToPhotos: false
        )
        return try savePhoto(record, data: data)
    }

    @discardableResult
    func saveImportedPhoto(name: String, data: Data, alreadyInPhotos: Bool = false) throws -> StoredMediaRecord {
        let id = UUID()
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy/MM/dd HH:mm:ss"
        let record = StoredMediaRecord(
            id: id, name: name, remotePath: nil, recordedTime: formatter.string(from: Date()),
            bytes: Int64(data.count), sha256: nil, localFilename: "\(id.uuidString).jpg",
            addedAt: Date(), analysis: nil, ocrLines: [], chatHistory: [], savedToPhotos: alreadyInPhotos
        )
        return try savePhoto(record, data: data)
    }

    private func savePhoto(_ record: StoredMediaRecord, data: Data) throws -> StoredMediaRecord {
        let directory = try requireDirectory()
        let (committed, saved) = try MediaPersistenceIO.withLock(at: directory) {
            var latest = try readIndex(in: directory)
            if let remotePath = record.remotePath,
               let existing = latest.first(where: { $0.remotePath == remotePath && $0.bytes == record.bytes }) {
                let url = photoURL(for: existing, in: directory)
                if try !MediaPersistenceIO.hasFile(at: url) {
                    // Restore an absent cache without discarding its existing chat/analysis.
                    try MediaPersistenceIO.writePhoto(data, to: url)
                }
                return (latest, existing)
            }

            let destination = photoURL(for: record, in: directory)
            try MediaPersistenceIO.writePhoto(data, to: destination)
            latest.insert(record, at: 0)
            do {
                try MediaPersistenceIO.write(latest, to: indexURL(in: directory), writer: writeJSON)
            } catch {
                let indexError = error
                // Only the new UUID file may be rolled back; prior media is untouched.
                do {
                    try MediaPersistenceIO.removePhoto(at: destination)
                } catch {
                    throw MediaPersistenceError(message: "\(indexError.localizedDescription) 新照片快取清理亦失敗，請保留資料目錄供檢查。")
                }
                throw indexError
            }
            return (latest, record)
        }
        records = committed
        return saved
    }

    private func mutateRecord(_ id: UUID, _ change: (inout StoredMediaRecord) -> Void) throws {
        let directory = try requireDirectory()
        let committed = try MediaPersistenceIO.withLock(at: directory) {
            var latest = try readIndex(in: directory)
            guard let idx = latest.firstIndex(where: { $0.id == id }) else {
                throw MediaPersistenceError(message: "找不到要更新的照片紀錄，未儲存變更。")
            }
            change(&latest[idx])
            try MediaPersistenceIO.write(latest, to: indexURL(in: directory), writer: writeJSON)
            return latest
        }
        records = committed
    }

    func updateAnalysis(_ analysis: BWAIAnalysis, for id: UUID) throws {
        try mutateRecord(id) { $0.analysis = analysis }
    }

    func updateOCR(_ lines: [String], for id: UUID) throws {
        try mutateRecord(id) { $0.ocrLines = lines }
    }

    func markSavedToPhotos(_ saved: Bool, for id: UUID) throws {
        try mutateRecord(id) { $0.savedToPhotos = saved }
    }

    func appendChatTurns(_ turns: [BWGeminiChatTurn], for id: UUID) throws {
        try mutateRecord(id) { $0.chatHistory.append(contentsOf: turns) }
    }

    func clearChat(for id: UUID) throws {
        try mutateRecord(id) { $0.chatHistory.removeAll() }
    }

    func delete(id: UUID) throws {
        let directory = try requireDirectory()
        // Commit the explicit deletion to the index FIRST. If that fails, the
        // original image remains intact. A subsequent cache-cleanup failure is
        // a partial deletion and must be reported, not hidden by a success UI.
        let (committed, cleanupError) = try MediaPersistenceIO.withLock(at: directory) {
            var latest = try readIndex(in: directory)
            guard let idx = latest.firstIndex(where: { $0.id == id }) else {
                return (latest, nil as MediaPersistenceError?)
            }
            let previous = latest
            let record = latest.remove(at: idx)
            try MediaPersistenceIO.write(latest, to: indexURL(in: directory), writer: writeJSON)
            do {
                try MediaPersistenceIO.removePhoto(at: photoURL(for: record, in: directory))
                return (latest, nil)
            } catch {
                let cleanupMessage = error.localizedDescription
                do {
                    try MediaPersistenceIO.write(previous, to: indexURL(in: directory), writer: writeJSON)
                    return (previous, MediaPersistenceError(message: "刪除失敗，已保留原紀錄供重試。\(cleanupMessage)"))
                } catch {
                    return (latest, MediaPersistenceError(message: "紀錄已移除，但\(cleanupMessage) 索引回復亦失敗，請保留資料目錄供檢查。"))
                }
            }
        }
        records = committed
        if let cleanupError { throw cleanupError }
    }

    // MARK: - Voice Conversation Session Persistence

    @discardableResult
    func appendVoiceTurns(_ turns: [BWGeminiChatTurn], sessionID: UUID?) throws -> UUID {
        let directory = try requireDirectory()
        let (committed, session) = try MediaPersistenceIO.withLock(at: directory) {
            let url = directory.appendingPathComponent("voice_sessions.json")
            var latest = try MediaPersistenceIO.read([VoiceConversationSession].self, from: url,
                                                     allowMissing: voiceSessions.isEmpty) ?? []
            let now = Date()
            let updated: VoiceConversationSession
            if let sid = sessionID {
                guard let idx = latest.firstIndex(where: { $0.id == sid }) else {
                    throw MediaPersistenceError(message: "此語音紀錄已不存在，請開啟新對話後重試。")
                }
                var existing = latest.remove(at: idx)
                existing.turns.append(contentsOf: turns)
                existing.updatedAt = now
                updated = existing
            } else {
                let title = String((turns.first(where: { $0.role == .user })?.text ?? "語音對話").prefix(24))
                updated = VoiceConversationSession(id: UUID(), title: title, createdAt: now,
                                                   updatedAt: now, turns: turns)
            }
            latest.insert(updated, at: 0)
            try MediaPersistenceIO.write(latest, to: url, writer: writeJSON)
            return (latest, updated)
        }
        voiceSessions = committed
        return session.id
    }

    func deleteVoiceSession(id: UUID) throws {
        let directory = try requireDirectory()
        let committed = try MediaPersistenceIO.withLock(at: directory) {
            let url = directory.appendingPathComponent("voice_sessions.json")
            var latest = try MediaPersistenceIO.read([VoiceConversationSession].self, from: url,
                                                     allowMissing: voiceSessions.isEmpty) ?? []
            latest.removeAll { $0.id == id }
            try MediaPersistenceIO.write(latest, to: url, writer: writeJSON)
            return latest
        }
        voiceSessions = committed
    }

    func reloadVoiceSessions() throws {
        let directory = try requireDirectory()
        voiceSessions = try MediaPersistenceIO.withLock(at: directory) {
            let url = directory.appendingPathComponent("voice_sessions.json")
            return try MediaPersistenceIO.read([VoiceConversationSession].self, from: url,
                                                allowMissing: voiceSessions.isEmpty) ?? []
        }
    }

    /// Background Siri AppIntents share the App's lock and disk-backed transaction.
    nonisolated static func appendVoiceTurnsToDisk(_ turns: [BWGeminiChatTurn], baseDirectory: URL? = nil) throws {
        let directory = try baseDirectory ?? MediaPersistenceIO.defaultDirectory()
        try MediaPersistenceIO.withLock(at: directory) {
            let url = directory.appendingPathComponent("voice_sessions.json")
            var latest = try MediaPersistenceIO.read([VoiceConversationSession].self, from: url,
                                                     allowMissing: true) ?? []
            let now = Date()
            let title = "Siri：" + String((turns.first(where: { $0.role == .user })?.text ?? "Siri 語音提問").prefix(20))
            latest.insert(VoiceConversationSession(id: UUID(), title: title, createdAt: now,
                                                   updatedAt: now, turns: turns), at: 0)
            try MediaPersistenceIO.write(latest, to: url)
        }
    }
}

// MARK: - R9 MapKit Explorer (Local-First Route, Explored Grid Cells, Memory Pins & GPX Export)

struct ExplorerCoordinate: Codable, Equatable, Sendable {
    let latitude: Double
    let longitude: Double
    let timestamp: Date
    let horizontalAccuracy: Double

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

/// ~100 m geographic cell for fog-clearing / explored-area tracking (local-only, deduplicated).
struct ExplorerCellID: Codable, Hashable, Sendable {
    /// 0.0009 degrees latitude ≈ 100 meters.
    static let cellSizeDegrees: Double = 0.0009

    let latIndex: Int
    let lonIndex: Int

    init(latIndex: Int, lonIndex: Int) {
        self.latIndex = latIndex
        self.lonIndex = lonIndex
    }

    init(coordinate: CLLocationCoordinate2D) {
        self.latIndex = Int(floor(coordinate.latitude / Self.cellSizeDegrees))
        self.lonIndex = Int(floor(coordinate.longitude / Self.cellSizeDegrees))
    }

    var centerCoordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: (Double(latIndex) + 0.5) * Self.cellSizeDegrees,
            longitude: (Double(lonIndex) + 0.5) * Self.cellSizeDegrees
        )
    }
}

struct ExplorerMemoryPin: Codable, Identifiable, Equatable, Sendable {
    let id: UUID
    var title: String
    var note: String
    let latitude: Double
    let longitude: Double
    let createdAt: Date
    var photoRecordID: UUID?
    var symbolName: String

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }
}

struct ExplorerTrackSession: Codable, Identifiable, Equatable {
    let id: UUID
    var title: String
    let startedAt: Date
    let endedAt: Date
    let points: [ExplorerCoordinate]
    let distanceMeters: Double
    let unlockedCellCount: Int

    var coordinates: [CLLocationCoordinate2D] {
        points.map(\.coordinate)
    }
}

struct ExplorerPersistedState: Codable, Equatable {
    var sessions: [ExplorerTrackSession]
    var exploredCells: [ExplorerCellID]
    var pins: [ExplorerMemoryPin]
    var totalDistanceMeters: Double
}

enum ExplorerTrackingState: String, Equatable {
    case idle
    case recording
    case paused
}

@MainActor
final class ExplorerLocationManager: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var authorizationStatus: CLAuthorizationStatus
    @Published private(set) var trackingState: ExplorerTrackingState = .idle
    @Published private(set) var currentLocation: CLLocation?
    @Published var currentPlaceSummary: String?
    @Published private(set) var activePoints: [ExplorerCoordinate] = []
    @Published private(set) var activeDistanceMeters: Double = 0
    @Published private(set) var activeUnlockedCells: Int = 0
    @Published private(set) var exploredCells: [ExplorerCellID] = []
    @Published private(set) var savedSessions: [ExplorerTrackSession] = []
    @Published private(set) var pins: [ExplorerMemoryPin] = []
    @Published private(set) var totalDistanceMeters: Double = 0
    @Published var statusMessage: String?

    /// Fired whenever the user unlocks a brand-new ~100 m geographic cell (passes new total cell count).
    var onNewCellUnlocked: ((Int) -> Void)?

    private let locationManager = CLLocationManager()
    private var exploredCellSet: Set<ExplorerCellID> = []
    private var activeStartDate: Date?
    private var lastAcceptedLocation: CLLocation?
    private let stateFileURL: URL

    override init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = appSupport.appendingPathComponent("BW1300MediaCache", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        self.stateFileURL = dir.appendingPathComponent("explorer_state.json")
        self.authorizationStatus = locationManager.authorizationStatus
        super.init()
        locationManager.delegate = self
        locationManager.desiredAccuracy = kCLLocationAccuracyBest
        locationManager.distanceFilter = 5
        locationManager.activityType = .fitness
        loadState()
    }

    var isAuthorized: Bool {
        authorizationStatus == .authorizedWhenInUse || authorizationStatus == .authorizedAlways
    }

    var activeCoordinates: [CLLocationCoordinate2D] {
        activePoints.map(\.coordinate)
    }

    var totalExploredCells: Int {
        exploredCellSet.count
    }

    /// Each ~100 m × 100 m cell covers ~0.01 km² (1 hectare).
    var exploredAreaKm2: Double {
        Double(exploredCellSet.count) * 0.01
    }

    var combinedDistanceKm: Double {
        (totalDistanceMeters + activeDistanceMeters) / 1000.0
    }

    var explorerRankTitle: String {
        switch exploredCellSet.count {
        case 0..<5: return "啟程旅人"
        case 5..<20: return "街區漫步者"
        case 20..<60: return "城市探險家"
        case 60..<150: return "地圖開拓師"
        default: return "秘境領航員"
        }
    }

    func requestLocationAccess() {
        authorizationStatus = locationManager.authorizationStatus
        if authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
        } else if isAuthorized {
            locationManager.requestLocation()
        } else {
            statusMessage = "尚未開啟定位權限，請至 iOS「設定 → 隱私權 → 定位服務」允許使用 App 期間存取。"
        }
    }

    func refreshOneShotLocation() {
        authorizationStatus = locationManager.authorizationStatus
        if isAuthorized {
            locationManager.requestLocation()
        }
    }

    func startExploring() {
        authorizationStatus = locationManager.authorizationStatus
        if authorizationStatus == .notDetermined {
            locationManager.requestWhenInUseAuthorization()
            statusMessage = "請允許定位權限後再次點按「開始探索」。"
            return
        }
        guard isAuthorized else {
            statusMessage = "請先在 iOS 設定開啟定位權限才能記錄探索路線。"
            return
        }
        activePoints = []
        activeDistanceMeters = 0
        activeUnlockedCells = 0
        activeStartDate = Date()
        lastAcceptedLocation = nil
        trackingState = .recording
        statusMessage = "探索紀錄中（僅儲存在本機）"
        locationManager.startUpdatingLocation()
    }

    func pauseExploring() {
        guard trackingState == .recording else { return }
        trackingState = .paused
        locationManager.stopUpdatingLocation()
        statusMessage = "探索已暫停"
    }

    func resumeExploring() {
        guard trackingState == .paused, isAuthorized else { return }
        trackingState = .recording
        lastAcceptedLocation = nil
        statusMessage = "繼續探索紀錄中"
        locationManager.startUpdatingLocation()
    }

    func stopAndSaveSession() {
        locationManager.stopUpdatingLocation()
        let wasActive = trackingState != .idle
        trackingState = .idle
        guard wasActive else { return }

        if !activePoints.isEmpty {
            let now = Date()
            let started = activeStartDate ?? activePoints.first?.timestamp ?? now
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_Hant_TW")
            formatter.dateFormat = "MM/dd HH:mm"
            let placePrefix = currentPlaceSummary.map { "\($0) · " } ?? ""
            let session = ExplorerTrackSession(
                id: UUID(),
                title: "\(placePrefix)\(formatter.string(from: started)) 探索",
                startedAt: started,
                endedAt: now,
                points: activePoints,
                distanceMeters: activeDistanceMeters,
                unlockedCellCount: activeUnlockedCells
            )
            savedSessions.insert(session, at: 0)
            totalDistanceMeters += activeDistanceMeters
            persistState()
            statusMessage = String(format: "已儲存探索足跡（%.2f km，新解鎖 %d 格）", activeDistanceMeters / 1000.0, activeUnlockedCells)
        } else {
            statusMessage = "本次尚無有效 GPS 移動點，未建立新紀錄。"
        }

        activePoints = []
        activeDistanceMeters = 0
        activeUnlockedCells = 0
        activeStartDate = nil
        lastAcceptedLocation = nil
    }

    @discardableResult
    func dropPin(
        title: String,
        note: String,
        photoRecordID: UUID? = nil,
        symbolName: String = "mappin.circle.fill"
    ) -> ExplorerMemoryPin? {
        guard let loc = currentLocation else {
            statusMessage = "尚未取得目前 GPS 位置，請稍候再打卡。"
            return nil
        }
        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let pin = ExplorerMemoryPin(
            id: UUID(),
            title: cleanTitle.isEmpty ? (currentPlaceSummary ?? "探索足跡") : cleanTitle,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            latitude: loc.coordinate.latitude,
            longitude: loc.coordinate.longitude,
            createdAt: Date(),
            photoRecordID: photoRecordID,
            symbolName: symbolName
        )
        pins.insert(pin, at: 0)
        unlockCellIfNeeded(for: loc.coordinate)
        persistState()
        statusMessage = "已在此處標記「\(pin.title)」"
        return pin
    }

    func deletePin(id: UUID) {
        pins.removeAll { $0.id == id }
        persistState()
    }

    func deleteSession(id: UUID) {
        if let removed = savedSessions.first(where: { $0.id == id }) {
            totalDistanceMeters = max(0, totalDistanceMeters - removed.distanceMeters)
        }
        savedSessions.removeAll { $0.id == id }
        persistState()
    }

    func clearAllData() {
        locationManager.stopUpdatingLocation()
        trackingState = .idle
        activePoints = []
        activeDistanceMeters = 0
        activeUnlockedCells = 0
        activeStartDate = nil
        lastAcceptedLocation = nil
        exploredCellSet.removeAll()
        exploredCells = []
        savedSessions = []
        pins = []
        totalDistanceMeters = 0
        persistState()
        statusMessage = "已清除所有本機探索紀錄與足跡。"
    }

    /// Resolves only a friendly area label (e.g. "台北市信義區") via Apple's CLGeocoder.
    func resolveCurrentPlaceName() async -> String? {
        guard let loc = currentLocation else { return nil }
        do {
            let placemarks = try await CLGeocoder().reverseGeocodeLocation(loc)
            guard let pm = placemarks.first else { return nil }
            let parts = [pm.administrativeArea, pm.locality, pm.subLocality, pm.thoroughfare]
                .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
            var unique: [String] = []
            for p in parts where !unique.contains(p) {
                unique.append(p)
            }
            let summary = unique.prefix(3).joined(separator: " ")
            if !summary.isEmpty {
                currentPlaceSummary = summary
                return summary
            }
        } catch {
            return currentPlaceSummary
        }
        return currentPlaceSummary
    }

    /// Exports either a single session or all saved sessions as standard GPX 1.1 XML.
    func buildGPX(for session: ExplorerTrackSession? = nil) -> String {
        let iso = ISO8601DateFormatter()
        let sessionsToExport = session.map { [$0] } ?? savedSessions
        var lines: [String] = [
            "<?xml version=\"1.0\" encoding=\"UTF-8\"?>",
            "<gpx version=\"1.1\" creator=\"BW1300 Gemini Explorer\" xmlns=\"http://www.topografix.com/GPX/1/1\">"
        ]
        for pin in pins {
            let escapedTitle = pin.title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            let escapedNote = pin.note.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            lines.append("  <wpt lat=\"\(pin.latitude)\" lon=\"\(pin.longitude)\"><name>\(escapedTitle)</name><desc>\(escapedNote)</desc><time>\(iso.string(from: pin.createdAt))</time></wpt>")
        }
        for s in sessionsToExport where !s.points.isEmpty {
            let escapedName = s.title.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
            lines.append("  <trk><name>\(escapedName)</name><trkseg>")
            for pt in s.points {
                lines.append("    <trkpt lat=\"\(pt.latitude)\" lon=\"\(pt.longitude)\"><time>\(iso.string(from: pt.timestamp))</time></trkpt>")
            }
            lines.append("  </trkseg></trk>")
        }
        lines.append("</gpx>")
        return lines.joined(separator: "\n")
    }

    private func unlockCellIfNeeded(for coordinate: CLLocationCoordinate2D) {
        let cell = ExplorerCellID(coordinate: coordinate)
        if exploredCellSet.insert(cell).inserted {
            exploredCells.append(cell)
            if trackingState == .recording {
                activeUnlockedCells += 1
            }
            onNewCellUnlocked?(exploredCellSet.count)
        }
    }

    private func handleIncomingLocations(_ locations: [CLLocation]) {
        for loc in locations {
            // Reject invalid or low-precision indoor drift (>45m) and stale fixes (>15s).
            guard loc.horizontalAccuracy >= 0, loc.horizontalAccuracy <= 45 else { continue }
            guard abs(loc.timestamp.timeIntervalSinceNow) <= 15 else { continue }

            currentLocation = loc

            guard trackingState == .recording else { continue }

            if let prev = lastAcceptedLocation {
                let dist = loc.distance(from: prev)
                let dt = max(0.1, loc.timestamp.timeIntervalSince(prev.timestamp))
                // Deduplicate jitter (<6m) and filter implausible GPS jumps (>45 m/s or >250m in <=2s).
                if dist < 6.0 { continue }
                if (dist / dt) > 45.0 || (dt <= 2.0 && dist > 250.0) { continue }
                activeDistanceMeters += dist
            }

            lastAcceptedLocation = loc
            let entry = ExplorerCoordinate(
                latitude: loc.coordinate.latitude,
                longitude: loc.coordinate.longitude,
                timestamp: loc.timestamp,
                horizontalAccuracy: loc.horizontalAccuracy
            )
            activePoints.append(entry)
            unlockCellIfNeeded(for: loc.coordinate)
        }
        if trackingState == .recording {
            persistState()
        }
    }

    private func loadState() {
        guard let data = try? Data(contentsOf: stateFileURL),
              let decoded = try? JSONDecoder().decode(ExplorerPersistedState.self, from: data) else {
            return
        }
        savedSessions = decoded.sessions
        exploredCells = decoded.exploredCells
        exploredCellSet = Set(decoded.exploredCells)
        pins = decoded.pins
        totalDistanceMeters = decoded.totalDistanceMeters
    }

    private func persistState() {
        let state = ExplorerPersistedState(
            sessions: Array(savedSessions.prefix(100)),
            exploredCells: Array(exploredCells.suffix(3000)),
            pins: Array(pins.prefix(200)),
            totalDistanceMeters: totalDistanceMeters
        )
        if let data = try? JSONEncoder().encode(state) {
            try? data.write(to: stateFileURL, options: .atomic)
        }
    }

    // MARK: - CLLocationManagerDelegate

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let status = manager.authorizationStatus
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.authorizationStatus = status
            if self.isAuthorized {
                self.locationManager.requestLocation()
                if self.statusMessage?.contains("定位權限") == true {
                    self.statusMessage = nil
                }
            }
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        Task { @MainActor [weak self] in
            self?.handleIncomingLocations(locations)
        }
    }

    nonisolated func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        let desc = error.localizedDescription
        Task { @MainActor [weak self] in
            guard let self else { return }
            if (error as? CLError)?.code != .locationUnknown {
                self.statusMessage = "定位暫時無法取得：\(desc)"
            }
        }
    }
}
