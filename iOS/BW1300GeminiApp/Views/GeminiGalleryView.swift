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

    var body: some View {
        NavigationStack(path: $path) {
            Group {
                if mediaStore.records.isEmpty {
                    ContentUnavailableView {
                        Label("尚無已同步的照片", systemImage: "photo.badge.plus")
                    } description: {
                        Text("你可以從「眼鏡同步」拉取 BW1300 照片，或先從 iPhone 相簿匯入一張照片測試 Gemini。")
                    } actions: {
                        PhotosPicker(selection: $pickerItem, matching: .images) {
                            Label("從相簿匯入測試照片", systemImage: "photo.on.rectangle")
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    List {
                        ForEach(mediaStore.records) { record in
                            NavigationLink(value: record.id) {
                                HStack(spacing: 12) {
                                    thumbnailView(for: record)
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(record.name)
                                            .font(.headline)
                                            .lineLimit(1)
                                        Text(record.recordedTime)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                        if let summary = record.analysis?.observedDescription {
                                            Text(summary)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(2)
                                        } else {
                                            Text("點擊開啟 Gemini 分析與語音問答")
                                                .font(.caption)
                                                .foregroundStyle(.tint)
                                        }
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                            .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                Button(role: .destructive) {
                                    mediaStore.delete(id: record.id)
                                } label: {
                                    Label("刪除本機快取", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Gemini 照片庫")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    PhotosPicker(selection: $pickerItem, matching: .images) {
                        Label("匯入", systemImage: "plus")
                    }
                }
            }
            .navigationDestination(for: UUID.self) { recordID in
                PhotoGeminiChatView(recordID: recordID)
            }
            .onAppear {
                if let id = vm.activeRecordID,
                   mediaStore.records.contains(where: { $0.id == id }),
                   path.last != id {
                    path = [id]
                }
            }
            .onChange(of: vm.activeRecordID) { _, newID in
                guard let id = newID,
                      mediaStore.records.contains(where: { $0.id == id }) else { return }
                if path.last != id {
                    path = [id]
                }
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
    private func thumbnailView(for record: StoredMediaRecord) -> some View {
        if let data = mediaStore.imageData(for: record),
           let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        } else {
            RoundedRectangle(cornerRadius: 10)
                .fill(.quaternary)
                .frame(width: 64, height: 64)
                .overlay {
                    Image(systemName: "photo")
                        .foregroundStyle(.secondary)
                }
        }
    }
}
