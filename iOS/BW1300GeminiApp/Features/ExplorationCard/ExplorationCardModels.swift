import CoreLocation
import Foundation

enum ExplorationCardAspect: String, CaseIterable, Identifiable {
    case story9x16
    case post4x5

    var id: String { rawValue }

    var label: String {
        switch self {
        case .story9x16: return "9:16 限動"
        case .post4x5: return "4:5 貼文"
        }
    }

    var logicalSize: CGSize {
        switch self {
        case .story9x16: return CGSize(width: 360, height: 640)
        case .post4x5: return CGSize(width: 360, height: 450)
        }
    }
}

enum ExplorationCaptionMode: String, CaseIterable, Identifiable {
    case blank
    case custom
    case preset

    var id: String { rawValue }

    var label: String {
        switch self {
        case .blank: return "留白"
        case .custom: return "自己輸入"
        case .preset: return "選單帶入"
        }
    }
}

enum ExplorationPresetTone: String, CaseIterable, Identifiable {
    case poetic
    case documentary
    case minimalist

    var id: String { rawValue }

    var label: String {
        switch self {
        case .poetic: return "感性"
        case .documentary: return "紀實"
        case .minimalist: return "極簡標籤"
        }
    }
}

struct ExplorationRouteSegment: Equatable {
    let coordinates: [CLLocationCoordinate2D]
    let distanceKm: Double
    let trimRatio: Double

    static func == (lhs: ExplorationRouteSegment, rhs: ExplorationRouteSegment) -> Bool {
        lhs.distanceKm == rhs.distanceKm
            && lhs.trimRatio == rhs.trimRatio
            && lhs.coordinates.count == rhs.coordinates.count
    }
}

struct ExplorationCardDraft {
    var dateText: String
    var areaText: String
    var photoIdentifiers: [String]
    var activePhotoIndex: Int = 0
    var route: ExplorationRouteSegment?
    var captionMode: ExplorationCaptionMode = .blank
    var customCaption: String = ""
    var selectedTone: ExplorationPresetTone = .documentary
    var presetOptions: [ExplorationPresetTone: String]
}
