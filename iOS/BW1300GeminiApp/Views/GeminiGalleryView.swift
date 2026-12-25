import SwiftUI
import PhotosUI
import UIKit

struct GeminiGalleryView: View {
    @EnvironmentObject private var vm: BridgeViewModel

    var body: some View {
        GeminiGalleryContent(vm: vm, mediaStore: vm.mediaStore)
    }
}

private struct GeminiGalleryContent: View {
    @ObservedObject var vm: BridgeViewModel
    @ObservedObject var mediaStore: LocalMediaStore
    @State private var pickerItem: PhotosPickerItem?
    @State private var path: [UUID] = []

    private let columns = [
        GridItem(.flexible(), spacing: 12),
        GridItem(.flexible(), spacing: 12)
    ]

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if mediaStore.records.isEmpty {
                    ContentUnavailableView {
                        Label("尚無照片", systemImage: "photo.on.rectangle.angled")
                    } description: {
                        Text("從「眼鏡」頁同步 BW1300 照片，或直接從相簿匯入照片與 Gemini 對話。")
                    } actions: {
                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            Label("從相簿匯入照片", systemImage: "plus")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    ScrollView {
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
                    .background(Color(.systemGroupedBackground))
                }
            }
            .navigationTitle("Gemini 照片")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        vm.showVoiceAssistant = true
                    } label: {
                        Label("純語音問", systemImage: "mic.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("匯入", systemImage: "plus.circle.fill")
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

    private func openActiveRecordIfNeeded() {
        guard let id = vm.activeRecordID,
              mediaStore.records.contains(where: { $0.id == id }) else { return }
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
                        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 150, maxHeight: 150)
                        .clipped()
                } else {
                    Rectangle()
                        .fill(Color(.secondarySystemGroupedBackground))
                        .frame(height: 150)
                        .overlay {
                            Image(systemName: "photo")
                                .foregroundStyle(.secondary)
                        }
                }

                if record.analysis != nil || !record.chatHistory.isEmpty {
                    HStack(spacing: 3) {
                        Image(systemName: "sparkles")
                        if !record.chatHistory.isEmpty {
                            Text("\(record.chatHistory.count / 2)")
                        }
                    }
                    .font(.caption2.bold())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.blue.opacity(0.9), in: Capsule())
                    .padding(8)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(record.analysis?.observedDescription ?? record.name)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.primary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Text(shortDate(record.recordedTime))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .background(Color(.systemBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func shortDate(_ raw: String) -> String {
        let parts = raw.split(separator: " ")
        guard parts.count == 2 else { return raw }
        let datePart = parts[0].split(separator: "/")
        let timePart = parts[1].split(separator: ":")
        if datePart.count == 3, timePart.count >= 2 {
            return "\(datePart[1])/\(datePart[2]) \(timePart[0]):\(timePart[1])"
        }
        return raw
    }
}
