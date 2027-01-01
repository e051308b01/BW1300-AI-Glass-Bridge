import SwiftUI

struct ExplorationCardShareSheet: View {
    @State var draft: ExplorationCardDraft
    @State private var aspect: ExplorationCardAspect = .story9x16
    @State private var renderedImage: UIImage?
    let images: [UIImage]

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    Picker("比例", selection: $aspect) {
                        ForEach(ExplorationCardAspect.allCases) { item in
                            Text(item.label).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)

                    ExplorationCardCanvasView(draft: draft, aspect: aspect, images: images)
                        .onTapGesture {
                            guard !draft.photoIdentifiers.isEmpty else { return }
                            draft.activePhotoIndex = (draft.activePhotoIndex + 1) % draft.photoIdentifiers.count
                        }

                    Picker("文字模式", selection: $draft.captionMode) {
                        ForEach(ExplorationCaptionMode.allCases) { mode in
                            Text(mode.label).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)

                    switch draft.captionMode {
                    case .blank:
                        EmptyView()
                    case .custom:
                        TextField("輸入當下短句（隨筆記錄）", text: $draft.customCaption)
                            .textFieldStyle(.roundedBorder)
                    case .preset:
                        Picker("短句風格", selection: $draft.selectedTone) {
                            ForEach(ExplorationPresetTone.allCases) { tone in
                                Text(tone.label).tag(tone)
                            }
                        }
                        .pickerStyle(.segmented)
                    }

                    if let renderedImage {
                        ShareLink(
                            item: Image(uiImage: renderedImage),
                            preview: SharePreview("今日探索小卡", image: Image(uiImage: renderedImage))
                        ) {
                            Label("分享到 IG／系統選單", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                }
                .padding()
            }
            .navigationTitle("今日探索小卡")
            .onAppear(perform: refreshRenderedImage)
            .onChange(of: aspect) { _, _ in refreshRenderedImage() }
            .onChange(of: draft.captionMode) { _, _ in refreshRenderedImage() }
            .onChange(of: draft.customCaption) { _, _ in refreshRenderedImage() }
            .onChange(of: draft.selectedTone) { _, _ in refreshRenderedImage() }
            .onChange(of: draft.activePhotoIndex) { _, _ in refreshRenderedImage() }
        }
    }

    private func refreshRenderedImage() {
        let canvas = ExplorationCardCanvasView(draft: draft, aspect: aspect, images: images)
        renderedImage = ExplorationRoutePrivacy.renderImage(canvas, aspect: aspect)
    }
}
#Preview("今日探索小卡") {
    let sampleImages: [UIImage] = [
        (0.0, 0.0, 0.25),
        (0.18, 0.28, 0.35),
        (0.32, 0.24, 0.20)
    ].compactMap { r, g, b in
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200))
        return renderer.image { ctx in
            UIColor(red: r, green: g, blue: b, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: CGSize(width: 900, height: 1200)))
        }
    }

    let sampleRoute = ExplorationRouteSegment(
        coordinates: [
            .init(latitude: 25.0330, longitude: 121.5654),
            .init(latitude: 25.0342, longitude: 121.5668),
            .init(latitude: 25.0358, longitude: 121.5675),
            .init(latitude: 25.0371, longitude: 121.5690),
            .init(latitude: 25.0385, longitude: 121.5712),
            .init(latitude: 25.0402, longitude: 121.5728),
            .init(latitude: 25.0415, longitude: 121.5740)
        ],
        distanceKm: 4.8,
        trimRatio: 0.15
    )

    let sampleDraft = ExplorationCardDraft(
        dateText: "2026/12/28",
        areaText: "信義 · 展場周邊",
        photoIdentifiers: ["img-1", "img-2", "img-3"],
        activePhotoIndex: 0,
        route: sampleRoute,
        captionMode: .preset,
        customCaption: "午後光線剛好穿過側窗",
        selectedTone: .documentary,
        presetOptions: [
            .poetic: "光影落在牆角時，城市慢了半拍。",
            .documentary: "步行 4.8 km，記錄三組展間動線與光線。",
            .minimalist: "#視界AI #隨行紀實"
        ]
    )

    return ExplorationCardShareSheet(draft: sampleDraft, images: sampleImages)
}
