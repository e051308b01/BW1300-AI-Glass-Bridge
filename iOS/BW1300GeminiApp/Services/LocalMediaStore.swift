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
