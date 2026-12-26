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
                customSegmentBar
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 10)

                if segment == .photos {
                    photosGridBody
                } else {
                    voiceHistoryBody
                }
            }
            .background(BWTheme.bgPrimary.ignoresSafeArea())
            .navigationTitle("紀錄")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        vm.openVoiceAssistant(startFresh: true)
                    } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "mic.fill")
                                .font(.caption.bold())
                            Text("新對話")
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(BWTheme.gold)
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                            .foregroundStyle(BWTheme.gold)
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

    private var customSegmentBar: some View {
        HStack(spacing: 6) {
            ForEach(GeminiLibrarySegment.allCases) { mode in
                let isSelected = segment == mode
                let count = mode == .photos ? mediaStore.records.count : mediaStore.voiceSessions.count
                Button {
                    withAnimation(.easeInOut(duration: 0.18)) {
                        segment = mode
                    }
                } label: {
                    HStack(spacing: 6) {
                        Text(mode.rawValue)
                            .font(.subheadline.weight(.semibold))
                        if count > 0 {
                            Text("\(count)")
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(
                                    isSelected ? Color.black.opacity(0.22) : Color.white.opacity(0.10),
                                    in: Capsule()
                                )
                        }
                    }
                    .foregroundStyle(isSelected ? Color.black : BWTheme.textSecondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 9)
                    .background(
                        isSelected ? BWTheme.gold : Color.clear,
                        in: RoundedRectangle(cornerRadius: 12, style: .continuous)
                    )
                }
                .buttonStyle(.plain)
            }
        }
        .padding(4)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 15, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 15, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var photosGridBody: some View {
        if mediaStore.records.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "eyeglasses")
                    .font(.system(size: 40))
                    .foregroundStyle(BWTheme.gold.opacity(0.7))
                Text("尚無眼鏡照片紀錄")
                    .font(.headline)
                    .foregroundStyle(BWTheme.textPrimary)
                Text("按下眼鏡實體鍵拍眼前，或從相簿匯入照片，即可在這裡與 Gemini 對話。")
                    .font(.caption)
                    .foregroundStyle(BWTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                PhotosPicker(selection: $pickerItem, matching: .images) {
                    Label("從相簿匯入照片", systemImage: "plus")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(BWTheme.gold, in: Capsule())
                }
                .padding(.top, 4)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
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
                .padding(.horizontal, 16)
                .padding(.top, 4)
                Spacer(minLength: 96)
            }
        }
    }

    @ViewBuilder
    private var voiceHistoryBody: some View {
        if mediaStore.voiceSessions.isEmpty {
            VStack(spacing: 14) {
                Spacer()
                Image(systemName: "waveform.and.mic")
                    .font(.system(size: 40))
                    .foregroundStyle(BWTheme.indigo.opacity(0.8))
                Text("尚無語音與傳譯紀錄")
                    .font(.headline)
                    .foregroundStyle(BWTheme.textPrimary)
                Text("語音問答、Siri 提問與同聲傳譯存檔都會整理在這裡，方便隨時回顧或請 Gemini 繼續延伸。")
                    .font(.caption)
                    .foregroundStyle(BWTheme.textSecondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 36)
                Button {
                    vm.openVoiceAssistant(startFresh: true)
                } label: {
                    Label("開始語音對話", systemImage: "mic.fill")
                        .font(.subheadline.weight(.bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 11)
                        .background(BWTheme.gold, in: Capsule())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                Spacer()
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollView(showsIndicators: false) {
                LazyVStack(spacing: 10) {
                    ForEach(mediaStore.voiceSessions) { session in
                        Button {
                            vm.openVoiceSession(session.id)
                        } label: {
                            voiceSessionCard(session)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button(role: .destructive) {
                                mediaStore.deleteVoiceSession(id: session.id)
                            } label: {
                                Label("刪除這筆紀錄", systemImage: "trash")
                            }
                        }
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                Spacer(minLength: 96)
            }
        }
    }

    private func voiceSessionCard(_ session: VoiceConversationSession) -> some View {
        let accent: Color = {
            switch session.kind {
            case .interpreter: return BWTheme.gold
            case .siri: return BWTheme.emerald
            case .voiceChat: return BWTheme.indigo
            }
        }()

        return HStack(alignment: .top, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .fill(accent.opacity(0.18))
                    .frame(width: 42, height: 42)
                Image(systemName: session.kind.systemImage)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(accent)
            }

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    Text(session.kind.label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(accent)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(accent.opacity(0.15), in: Capsule())

                    Spacer()

                    Text(session.updatedAt, style: .relative)
                        .font(.caption2)
                        .foregroundStyle(BWTheme.textMuted)
                }

                Text(session.title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(BWTheme.textPrimary)
                    .lineLimit(1)

                if let lastReply = session.turns.last?.text {
                    Text(lastReply)
                        .font(.caption)
                        .foregroundStyle(BWTheme.textSecondary)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BWTheme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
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
        ZStack(alignment: .bottomLeading) {
            if let data = mediaStore.imageData(for: record),
               let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(minWidth: 0, maxWidth: .infinity, minHeight: 196, maxHeight: 196)
                    .clipped()
            } else {
                Rectangle()
                    .fill(BWTheme.surfaceElevated)
                    .frame(height: 196)
                    .overlay {
                        Image(systemName: "photo")
                            .foregroundStyle(BWTheme.textMuted)
                    }
            }

            LinearGradient(
                colors: [.clear, .black.opacity(0.22), .black.opacity(0.88)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 4) {
                    Text(record.sourceBadge.label)
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(badgeForeground(record.sourceBadge))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(badgeBackground(record.sourceBadge), in: Capsule())

                    Spacer()

                    if record.analysis != nil || !record.chatHistory.isEmpty {
                        HStack(spacing: 3) {
                            Image(systemName: "sparkles")
                            if !record.chatHistory.isEmpty {
                                Text("\(max(1, record.chatHistory.count / 2))")
                            }
                        }
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(.black)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .background(BWTheme.gold, in: Capsule())
                    }
                }

                Spacer()

                Text(record.displayTitle)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(record.shortTimeDisplay)
                    .font(.system(size: 10))
                    .foregroundStyle(.white.opacity(0.68))
            }
            .padding(10)
        }
        .frame(height: 196)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke(BWTheme.stroke, lineWidth: 1)
        )
    }

    private func badgeBackground(_ badge: MediaSourceBadge) -> Color {
        switch badge {
        case .glassesBLE: return BWTheme.emerald.opacity(0.9)
        case .glassesHD: return BWTheme.gold.opacity(0.92)
        case .phoneQuick: return BWTheme.indigo.opacity(0.88)
        case .imported: return Color.black.opacity(0.55)
        }
    }

    private func badgeForeground(_ badge: MediaSourceBadge) -> Color {
        switch badge {
        case .glassesBLE, .glassesHD: return .black
        case .phoneQuick, .imported: return .white
        }
    }
}
