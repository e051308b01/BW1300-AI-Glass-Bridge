import SwiftUI
import PhotosUI
import UIKit

private enum GeminiLibrarySegment: String, CaseIterable, Identifiable {
    case photos = "照片對話"
    case voiceHistory = "語音與傳譯"
    var id: String { rawValue }
}

struct GeminiGalleryView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        GeminiGalleryContent(vm: vm, mediaStore: vm.mediaStore)
    }
}

private struct GeminiGalleryContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var mediaStore: LocalMediaStore
    @State private var showTopCardSheet = false
    @State private var topCardDraft: ExplorationCardDraft?
    @State private var topCardImages: [UIImage] = []
    @State private var segment: GeminiLibrarySegment = .photos
    @State private var pickerItem: PhotosPickerItem?
    @State private var path: [UUID] = []

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                Picker("檢視模式", selection: $segment) {
                    ForEach(GeminiLibrarySegment.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .background(Color(.systemGroupedBackground))

                if segment == .photos {
                    photosGridBody
                } else {
                    voiceHistoryBody
                }
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("紀錄")
        .sheet(isPresented: $showTopCardSheet) {
            if let draft = topCardDraft {
                ExplorationCardShareSheet(draft: draft, images: topCardImages)
            }
        }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        vm.openVoiceAssistant(startFresh: true)
                    } label: {
                        Image(systemName: "mic.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                Button {
                    let formatter = DateFormatter()
                    formatter.locale = Locale(identifier: "zh_Hant_TW")
                    formatter.dateFormat = "yyyy/MM/dd"
                    let recentRecords = Array(mediaStore.records.prefix(6))
                    let loadedImages: [UIImage] = recentRecords.compactMap { record in
                        guard let data = mediaStore.imageData(for: record) else { return nil }
                        return UIImage(data: data)
                    }
                    let identifiers = recentRecords.map { $0.id.uuidString }
                    topCardImages = loadedImages
                    topCardDraft = ExplorationCardDraft(
                        dateText: formatter.string(from: Date()),
                        areaText: "今日探索",
                        photoIdentifiers: identifiers,
                        activePhotoIndex: 0,
                        route: nil,
                        captionMode: .blank,
                        customCaption: "",
                        selectedTone: .documentary,
                        presetOptions: [:]
                    )
                    showTopCardSheet = true
                } label: {
                    Image(systemName: "sparkles.rectangle.stack")
                }

                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Image(systemName: "plus")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { recordID in
                PhotoGeminiChatView(recordID: recordID)
            }
            .onAppear {
                openActiveRecordIfNeeded()
            }
            .onChange(of: vm.activeRecordID) { _, _ in
                openActiveRecordIfNeeded()
            }
            .onChange(of: pickerItem) { _, newItem in
                guard let newItem = newItem else { return }
                Task {
                    if let data = try? await newItem.loadTransferable(type: Data.self) {
                        let stamp = Int(Date().timeIntervalSince1970)
                        vm.importPhotoData(data, suggestedName: "Import_\(stamp).jpg")
                    }
                    pickerItem = nil
                }
            }
        }
    }

    @ViewBuilder
    private var photosGridBody: some View {
        if mediaStore.records.isEmpty {
            ContentUnavailableView {
                Label("尚無照片", systemImage: "photo.on.rectangle.angled")
            } description: {
                Text("用眼鏡拍下眼前，或點右上角 ＋ 匯入照片即可問 Gemini。")
            } actions: {
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("匯入照片", systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            ScrollView(showsIndicators: false) {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(mediaStore.records) { record in
                        NavigationLink(value: record.id) {
                            photoGridCard(for: record)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button {
                                Task { await vm.saveRecordToPhotosLibrary(record.id) }
                            } label: {
                                Label("存入 iPhone 相簿", systemImage: "square.and.arrow.down")
                            }
                            Button(role: .destructive) {
                                mediaStore.delete(id: record.id)
                            } label: {
                                Label("刪除本機快取", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(16)
                Spacer(minLength: 96)
            }
        }
    }

    @ViewBuilder
    private var voiceHistoryBody: some View {
        if mediaStore.voiceSessions.isEmpty {
            ContentUnavailableView {
                Label("尚無語音與傳譯紀錄", systemImage: "waveform")
            } description: {
                Text("語音問答、Siri 提問與同聲傳譯存檔都會整理在這裡。")
            } actions: {
                Button {
                    vm.openVoiceAssistant(startFresh: true)
                } label: {
                    Label("開始語音對話", systemImage: "mic.fill")
                }
                .buttonStyle(.borderedProminent)
            }
        } else {
            List {
                ForEach(mediaStore.voiceSessions) { session in
                    Button {
                        vm.openVoiceSession(session.id)
                    } label: {
                        HStack(alignment: .top, spacing: 12) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .fill(sessionColor(session.kind).opacity(0.12))
                                    .frame(width: 36, height: 36)
                                Image(systemName: session.kind.systemImage)
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(sessionColor(session.kind))
                            }
                            .padding(.top, 2)

                            VStack(alignment: .leading, spacing: 4) {
                                HStack {
                                    Text(session.title)
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Spacer()
                                    Text(session.updatedAt, style: .relative)
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                if let lastReply = session.turns.last?.text {
                                    Text(lastReply)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                                Text(session.kind.label)
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(sessionColor(session.kind))
                            }
                        }
                        .padding(.vertical, 4)
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            mediaStore.deleteVoiceSession(id: session.id)
                        } label: {
                            Label("刪除", systemImage: "trash")
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
        }
    }

    private func openActiveRecordIfNeeded() {
        guard let id = vm.activeRecordID,
              mediaStore.records.contains(where: { $0.id == id }) else { return }
        segment = .photos
        if path.last != id {
            path = [id]
        }
        vm.activeRecordID = nil
    }

    @ViewBuilder
    private func photoGridCard(for record: StoredMediaRecord) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                if let data = mediaStore.imageData(for: record),
                   let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 144, maxHeight: 144)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color(.tertiarySystemGroupedBackground))
                        .frame(height: 144)
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                }

                if record.analysis != nil || !record.chatHistory.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                        if !record.chatHistory.isEmpty {
                            Text("\(max(1, record.chatHistory.count / 2))")
                        }
                    }
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(.blue.opacity(0.88), in: Capsule())
                    .padding(8)
                }
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(record.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                HStack(spacing: 4) {
                    Text(record.sourceBadge.label)
                        .font(.caption2.weight(.medium))
                        .foregroundStyle(sourceTint(record.sourceBadge))
                    Text("·")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                    Text(record.shortTimeDisplay)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func sourceTint(_ badge: MediaSourceBadge) -> Color {
        switch badge {
        case .glassesBLE: return .blue
        case .glassesHD: return .orange
        case .phoneQuick: return .indigo
        case .imported: return .secondary
        }
    }

    private func sessionColor(_ kind: VoiceSessionKind) -> Color {
        switch kind {
        case .interpreter: return .orange
        case .siri: return .green
        case .voiceChat: return .indigo
        }
    }
}
