// Compiled in an isolated temporary Swift package by r4_1_persistence_qa.py.
// This is NOT an iOS App target source file.
import Foundation
import BW1300SharedCore

private struct TestFailure: Error, CustomStringConvertible {
    let description: String
}
private struct InjectedWriteFailure: Error {}

@main
struct R41PersistenceHarness {
    @MainActor
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("BW1300-R41-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) } // isolated synthetic fixtures only
        var passed = 0
        let jpg = Data([0xff, 0xd8, 0xff, 0xd9])
        let turns = [
            BWGeminiChatTurn(role: .user, text: "fixture question"),
            BWGeminiChatTurn(role: .model, text: "fixture answer")
        ]
        func require(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
            if try !condition() { throw TestFailure(description: message) }
        }
        func expectStorageFailure(_ block: () throws -> Void) throws {
            do {
                try block()
            } catch is MediaPersistenceError {
                return
            }
            throw TestFailure(description: "expected MediaPersistenceError")
        }
        func run(_ name: String, _ block: (URL) throws -> Void) throws {
            let dir = root.appendingPathComponent(name, isDirectory: true)
            try fm.createDirectory(at: dir, withIntermediateDirectories: true)
            try block(dir)
            passed += 1
            print("PASS R41_\(name)")
        }
        func bytes(_ dir: URL, _ name: String) throws -> Data {
            try Data(contentsOf: dir.appendingPathComponent(name))
        }

        try run("photo_roundtrip") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            try require(store.loadError == nil, "fresh store should load")
            let record = try store.saveImportedPhoto(name: "QuickLook_fixture.jpg", data: jpg)
            try require(!record.isSavedToPhotos, "new capture is not already in system Photos")
            try store.updateOCR(["fixture OCR"], for: record.id)
            let analysis = BWAIAnalysis(mediaID: "fixture", engine: "fixture", observedDescription: "observed", recognizedText: [])
            try store.updateAnalysis(analysis, for: record.id)
            try store.appendChatTurns(turns, for: record.id)
            try store.markSavedToPhotos(true, for: record.id)
            let reopened = LocalMediaStore(baseDirectory: dir)
            try require(reopened.records.count == 1, "one durable record")
            try require(reopened.records[0].ocrLines == ["fixture OCR"], "OCR survives restart")
            try require(reopened.records[0].analysis == analysis, "analysis survives restart")
            try require(reopened.records[0].chatHistory == turns, "chat survives restart")
            try require(reopened.records[0].isSavedToPhotos, "Photos marker survives restart")
            try require(try reopened.readImageData(for: record) == jpg, "JPEG survives restart")
        }

        try run("new_photo_index_failure") { dir in
            let original = LocalMediaStore(baseDirectory: dir)
            let record = try original.saveImportedPhoto(name: "original.jpg", data: jpg)
            let previous = try bytes(dir, "index.json")
            let fault = LocalMediaStore(baseDirectory: dir, writeJSON: { _, _ in throw InjectedWriteFailure() })
            try expectStorageFailure { _ = try fault.saveImportedPhoto(name: "new.jpg", data: jpg) }
            try require(fault.records.map(\.id) == [record.id], "failed photo never appears")
            try require(try bytes(dir, "index.json") == previous, "previous index unchanged")
            let images = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".jpg") }
            try require(images == [record.localFilename], "only the new file was rolled back")
        }

        try run("metadata_commit_failure") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            let record = try store.saveImportedPhoto(name: "fixture.jpg", data: jpg)
            let old = try bytes(dir, "index.json")
            let fault = LocalMediaStore(baseDirectory: dir, writeJSON: { _, _ in throw InjectedWriteFailure() })
            try expectStorageFailure { try fault.appendChatTurns(turns, for: record.id) }
            try expectStorageFailure { try fault.markSavedToPhotos(true, for: record.id) }
            try require(fault.records == store.records, "optimistic changes did not leak")
            try require(try bytes(dir, "index.json") == old, "disk unchanged")
        }

        try run("corrupt_index_protection") { dir in
            let corrupt = Data("not JSON: preserve me".utf8)
            try corrupt.write(to: dir.appendingPathComponent("index.json"))
            let store = LocalMediaStore(baseDirectory: dir)
            try require(store.loadError != nil, "corruption surfaced")
            try expectStorageFailure { _ = try store.saveImportedPhoto(name: "blocked.jpg", data: jpg) }
            try require(try bytes(dir, "index.json") == corrupt, "corrupt original preserved")
            let images = try fm.contentsOfDirectory(atPath: dir.path).filter { $0.hasSuffix(".jpg") }
            try require(images.isEmpty, "no photo written before reading old state")
        }

        try run("unexpected_missing_index") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            _ = try store.saveImportedPhoto(name: "protected.jpg", data: jpg)
            try fm.removeItem(at: dir.appendingPathComponent("index.json"))
            try expectStorageFailure { _ = try store.saveImportedPhoto(name: "blocked.jpg", data: jpg) }
            try require(store.records.count == 1, "in-memory snapshot retained")
            try require(!fm.fileExists(atPath: dir.appendingPathComponent("index.json").path), "missing index not recreated from empty")
        }

        try run("download_dedupe_and_restore") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            let item = try BWMediaItem(name: "TEST.JPG", remotePath: "A:/DCIM/100HUNTI/TEST.JPG", bytes: Int64(jpg.count), recordedTime: "")
            let evidence = try BWDownloadValidator.verify(jpg, for: item)
            let first = try store.saveDownloadedPhoto(item: item, data: jpg, evidence: evidence)
            try store.appendChatTurns(turns, for: first.id)
            let second = try store.saveDownloadedPhoto(item: item, data: jpg, evidence: evidence)
            try require(first.id == second.id && store.records.count == 1, "no duplicate download")
            try fm.removeItem(at: dir.appendingPathComponent(first.localFilename))
            try require(store.existingRecord(matching: item) == nil, "missing JPEG indicates redownload needed")
            let restored = try store.saveDownloadedPhoto(item: item, data: jpg, evidence: evidence)
            try require(restored.id == first.id && restored.chatHistory == turns, "restore preserves prior metadata")
            try require(try store.readImageData(for: restored) == jpg, "photo restored")
        }

        try run("delete_index_failure") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            let record = try store.saveImportedPhoto(name: "protected.jpg", data: jpg)
            let old = try bytes(dir, "index.json")
            let fault = LocalMediaStore(baseDirectory: dir, writeJSON: { _, _ in throw InjectedWriteFailure() })
            try expectStorageFailure { try fault.delete(id: record.id) }
            try require(fault.records.count == 1, "index state retained")
            try require(try bytes(dir, record.localFilename) == jpg, "file untouched")
            try require(try bytes(dir, "index.json") == old, "index unchanged")
        }

        try run("delete_success") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            let record = try store.saveImportedPhoto(name: "fixture.jpg", data: jpg)
            try store.delete(id: record.id)
            try require(LocalMediaStore(baseDirectory: dir).records.isEmpty, "deleted index persisted")
            try require(!fm.fileExists(atPath: dir.appendingPathComponent(record.localFilename).path), "deleted only intended file")
        }

        try run("siri_app_interleaving") { dir in
            let app = LocalMediaStore(baseDirectory: dir)
            let sid = try app.appendVoiceTurns(turns, sessionID: nil)
            let staleApp = LocalMediaStore(baseDirectory: dir)
            try LocalMediaStore.appendVoiceTurnsToDisk(turns, baseDirectory: dir)
            _ = try staleApp.appendVoiceTurns(turns, sessionID: sid)
            let reread = LocalMediaStore(baseDirectory: dir)
            try require(reread.voiceSessions.count == 2, "Siri session and App session both retained")
            try require(reread.voiceSessions.first(where: { $0.id == sid })?.turns.count == 4, "App append preserved")
            try require(reread.voiceSessions.contains { $0.kind == .siri }, "Siri append preserved")
        }

        try run("voice_commit_failure") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            let id = try store.appendVoiceTurns(turns, sessionID: nil)
            let old = try bytes(dir, "voice_sessions.json")
            let fault = LocalMediaStore(baseDirectory: dir, writeJSON: { _, _ in throw InjectedWriteFailure() })
            try expectStorageFailure { _ = try fault.appendVoiceTurns(turns, sessionID: id) }
            try expectStorageFailure { try fault.deleteVoiceSession(id: id) }
            try require(fault.voiceSessions == store.voiceSessions, "uncommitted changes not published")
            try require(try bytes(dir, "voice_sessions.json") == old, "prior voice data preserved")
        }

        try run("corrupt_voice_siri") { dir in
            let corrupt = Data("{broken".utf8)
            try corrupt.write(to: dir.appendingPathComponent("voice_sessions.json"))
            let store = LocalMediaStore(baseDirectory: dir)
            try require(store.loadError != nil, "load failure surfaced")
            try expectStorageFailure { _ = try store.appendVoiceTurns(turns, sessionID: nil) }
            try expectStorageFailure { try LocalMediaStore.appendVoiceTurnsToDisk(turns, baseDirectory: dir) }
            try require(try bytes(dir, "voice_sessions.json") == corrupt, "both writers preserve corrupt original")
        }

        try run("lock_contention") { dir in
            let store = LocalMediaStore(baseDirectory: dir)
            let sid = try store.appendVoiceTurns(turns, sessionID: nil)
            let old = try bytes(dir, "voice_sessions.json")
            try MediaPersistenceIO.withLock(at: dir) {
                try expectStorageFailure { _ = try store.appendVoiceTurns(turns, sessionID: sid) }
                try expectStorageFailure { try LocalMediaStore.appendVoiceTurnsToDisk(turns, baseDirectory: dir) }
            }
            try require(try bytes(dir, "voice_sessions.json") == old, "contention did not overwrite data")
            _ = try store.appendVoiceTurns(turns, sessionID: sid)
            try require(store.voiceSessions[0].turns.count == 4, "lock released after contention")
        }

        try run("stale_deleted_voice") { dir in
            let app = LocalMediaStore(baseDirectory: dir)
            let id = try app.appendVoiceTurns(turns, sessionID: nil)
            let staleApp = LocalMediaStore(baseDirectory: dir)
            try app.deleteVoiceSession(id: id)
            try expectStorageFailure { _ = try staleApp.appendVoiceTurns(turns, sessionID: id) }
            try require(LocalMediaStore(baseDirectory: dir).voiceSessions.isEmpty, "deleted session not resurrected")
        }

        try run("load_recovery") { dir in
            let url = dir.appendingPathComponent("voice_sessions.json")
            try Data("bad".utf8).write(to: url)
            let app = LocalMediaStore(baseDirectory: dir)
            try require(app.loadError != nil, "load error visible")
            try JSONEncoder().encode([VoiceConversationSession]()).write(to: url, options: .atomic)
            app.reloadFromDisk()
            try require(app.loadError == nil && app.voiceSessions.isEmpty, "successful reload clears warning")
        }

        try run("directory_unavailable") { dir in
            let file = dir.appendingPathComponent("not-a-directory")
            try jpg.write(to: file)
            let app = LocalMediaStore(baseDirectory: file)
            try require(app.loadError != nil, "directory failure visible")
            try expectStorageFailure { _ = try app.saveImportedPhoto(name: "blocked.jpg", data: jpg) }
            try require(try Data(contentsOf: file) == jpg, "unrelated file not touched")
        }

        print("R41_PERSISTENCE_SWIFT_TESTS=\(passed)/15 PASS")
    }
}
