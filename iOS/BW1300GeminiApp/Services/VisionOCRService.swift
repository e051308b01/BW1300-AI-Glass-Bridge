import Foundation
import Vision
import UIKit

struct OCRLineResult: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let confidence: Float
}

enum VisionOCRError: Error, LocalizedError {
    case invalidImage

    var errorDescription: String? {
        switch self {
        case .invalidImage:
            return "無法載入照片影像進行文字辨識。"
        }
    }
}

/// On-device Apple Vision OCR (`zh-Hant` + `en-US`) for iOS.
enum VisionOCRService {
    static func recognizeText(from imageData: Data) async throws -> [OCRLineResult] {
        guard let uiImage = UIImage(data: imageData),
              let cgImage = uiImage.cgImage else {
            throw VisionOCRError.invalidImage
        }

        return try await Task.detached(priority: .userInitiated) {
            let request = VNRecognizeTextRequest()
            request.recognitionLevel = .accurate
            request.usesLanguageCorrection = true
            request.recognitionLanguages = ["zh-Hant", "en-US"]

            let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
            try handler.perform([request])

            let observations = request.results ?? []
            return observations.prefix(40).compactMap { obs in
                guard let top = obs.topCandidates(1).first else { return nil }
                let cleaned = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !cleaned.isEmpty else { return nil }
                return OCRLineResult(text: cleaned, confidence: top.confidence)
            }
        }.value
    }
}
