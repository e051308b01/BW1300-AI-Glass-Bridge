import SwiftUI

struct ExplorationCardCanvasView: View {
    let draft: ExplorationCardDraft
    let aspect: ExplorationCardAspect
    let images: [UIImage]

    private var resolvedCaption: (badge: String?, text: String?) {
        switch draft.captionMode {
        case .blank:
            return (nil, nil)
        case .custom:
            let trimmed = draft.customCaption.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? (nil, nil) : ("隨筆記錄", trimmed)
        case .preset:
            let text = draft.presetOptions[draft.selectedTone]?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard let text, !text.isEmpty else { return (nil, nil) }
            return (draft.selectedTone.label, text)
        }
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            collageLayer

            LinearGradient(
                colors: [.clear, .black.opacity(0.28), .black.opacity(0.72)],
                startPoint: .top,
                endPoint: .bottom
            )

            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    Text("\(draft.dateText) · \(draft.areaText)")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.white.opacity(0.92))

                    Spacer()

                    if let route = draft.route {
                        HStack(spacing: 6) {
                            ExplorationRoutePrivacy.normalizedPath(
                                coordinates: route.coordinates,
                                in: CGRect(x: 0, y: 0, width: 44, height: 16),
                                padding: 2
                            )
                            .stroke(.white.opacity(0.85), style: StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
                            .frame(width: 44, height: 16)

                            Text(String(format: "%.1f km", route.distanceKm))
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.9))
                        }
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(.black.opacity(0.35), in: Capsule())
                    }
                }

                let caption = resolvedCaption
                if let text = caption.text {
                    VStack(alignment: .leading, spacing: 4) {
                        if let badge = caption.badge {
                            Text(badge)
                                .font(.caption2)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                        Text(text)
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.white)
                            .lineLimit(3)
                    }
                }

                Text("視界 AI · 智慧眼鏡隨行紀錄")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.62))
            }
            .padding(18)
        }
        .frame(width: aspect.logicalSize.width, height: aspect.logicalSize.height)
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }

    @ViewBuilder
    private var collageLayer: some View {
        let size = aspect.logicalSize
        let picked = Array(images.prefix(3))
        let gap: CGFloat = 4
        let leftW = max(0, (size.width - gap) * 0.56)
        let rightW = max(0, size.width - gap - leftW)
        let rightH = max(0, (size.height - gap) / 2)

        func fillCell(_ uiImage: UIImage, width: CGFloat, height: CGFloat) -> some View {
            Color(red: 0.12, green: 0.13, blue: 0.16)
                .frame(width: width, height: height)
                .overlay(
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                )
                .clipped()
        }

        return ZStack {
            Color(red: 0.08, green: 0.09, blue: 0.11)
            if picked.count >= 3 {
                HStack(spacing: gap) {
                    fillCell(picked[0], width: leftW, height: size.height)
                    VStack(spacing: gap) {
                        fillCell(picked[1], width: rightW, height: rightH)
                        fillCell(picked[2], width: rightW, height: rightH)
                    }
                    .frame(width: rightW, height: size.height)
                }
                .frame(width: size.width, height: size.height)
            } else if picked.count == 2 {
                let halfH = max(0, (size.height - gap) / 2)
                VStack(spacing: gap) {
                    fillCell(picked[0], width: size.width, height: halfH)
                    fillCell(picked[1], width: size.width, height: halfH)
                }
                .frame(width: size.width, height: size.height)
            } else if let first = picked.first {
                fillCell(first, width: size.width, height: size.height)
            }
        }
        .frame(width: size.width, height: size.height)
        .clipped()
    }
}
