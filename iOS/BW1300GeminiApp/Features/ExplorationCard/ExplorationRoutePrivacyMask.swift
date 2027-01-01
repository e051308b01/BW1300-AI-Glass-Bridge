import CoreLocation
import SwiftUI

enum ExplorationRoutePrivacy {
    static func sanitizedCoordinates(
        _ coordinates: [CLLocationCoordinate2D],
        trimRatio: Double = 0.15
    ) -> [CLLocationCoordinate2D] {
        guard coordinates.count >= 4 else { return [] }
        let clamped = min(max(trimRatio, 0), 0.35)
        let trimCount = Int(Double(coordinates.count) * clamped)
        let start = min(trimCount, coordinates.count / 2 - 1)
        let end = max(start + 2, coordinates.count - trimCount)
        guard start < end, end <= coordinates.count else { return [] }
        return Array(coordinates[start..<end])
    }

    static func normalizedPath(
        coordinates: [CLLocationCoordinate2D],
        in rect: CGRect,
        padding: CGFloat = 12
    ) -> Path {
        let points = sanitizedCoordinates(coordinates)
        guard points.count >= 2 else { return Path() }

        let lats = points.map(\.latitude)
        let lons = points.map(\.longitude)
        guard let minLat = lats.min(), let maxLat = lats.max(),
              let minLon = lons.min(), let maxLon = lons.max() else { return Path() }

        let latSpan = max(maxLat - minLat, 0.0001)
        let lonSpan = max(maxLon - minLon, 0.0001)
        let drawRect = rect.insetBy(dx: padding, dy: padding)

        var path = Path()
        for (idx, coord) in points.enumerated() {
            let nx = (coord.longitude - minLon) / lonSpan
            let ny = 1.0 - ((coord.latitude - minLat) / latSpan)
            let pt = CGPoint(
                x: drawRect.minX + nx * drawRect.width,
                y: drawRect.minY + ny * drawRect.height
            )
            if idx == 0 {
                path.move(to: pt)
            } else {
                path.addLine(to: pt)
            }
        }
        return path
    }

    @MainActor
    static func renderImage<Content: View>(
        _ content: Content,
        aspect: ExplorationCardAspect,
        scale: CGFloat = 2.0
    ) -> UIImage? {
        let size = aspect.logicalSize
        let framed = ZStack {
            Color(red: 0.08, green: 0.09, blue: 0.11)
            content
        }
        .frame(width: size.width, height: size.height)
        .clipped()

        let renderer = ImageRenderer(content: framed)
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = min(scale, 2.0)
        renderer.isOpaque = true
        return renderer.uiImage
    }
        .frame(width: size.width, height: size.height)
        .clipped()

        let renderer = ImageRenderer(content: framed)
        renderer.proposedSize = ProposedViewSize(width: size.width, height: size.height)
        renderer.scale = scale
        renderer.isOpaque = true

        guard let uiImage = renderer.uiImage else { return nil }
        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        return UIGraphicsImageRenderer(size: size, format: format).image { ctx in
            UIColor(red: 0.08, green: 0.09, blue: 0.11, alpha: 1).setFill()
            ctx.fill(CGRect(origin: .zero, size: size))
            uiImage.draw(in: CGRect(origin: .zero, size: size))
        }
    }
}
