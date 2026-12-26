import Foundation
import Vision
import UIKit
import CoreImage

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

/// Enhances low-resolution (320x180) BLE preview JPEGs on-device via CoreImage
/// (2.5x Lanczos upscale + subtle contrast & luminance sharpening) before sending to Gemini.
/// High-resolution Wi-Fi / iPhone photos (> 640px) are returned untouched.
enum BLEImageEnhancer {
    static func enhanceIfLowResolution(_ data: Data) -> Data {
        guard let uiImage = UIImage(data: data),
              let input = CIImage(image: uiImage) else {
            return data
        }
        let maxSide = max(input.extent.width, input.extent.height)
        guard maxSide > 0, maxSide <= 640 else {
            return data
        }

        var current = input

        if let lanczos = CIFilter(name: "CILanczosScaleTransform") {
            lanczos.setValue(current, forKey: kCIInputImageKey)
            lanczos.setValue(2.5, forKey: kCIInputScaleKey)
            lanczos.setValue(1.0, forKey: kCIInputAspectRatioKey)
            if let out = lanczos.outputImage {
                current = out
            }
        }

        if let color = CIFilter(name: "CIColorControls") {
            color.setValue(current, forKey: kCIInputImageKey)
            color.setValue(1.12, forKey: kCIInputContrastKey)
            color.setValue(1.06, forKey: kCIInputSaturationKey)
            if let out = color.outputImage {
                current = out
            }
        }

        if let sharpen = CIFilter(name: "CISharpenLuminance") {
            sharpen.setValue(current, forKey: kCIInputImageKey)
            sharpen.setValue(0.65, forKey: kCIInputSharpnessKey)
            if let out = sharpen.outputImage {
                current = out
            }
        }

        if let unsharp = CIFilter(name: "CIUnsharpMask") {
            unsharp.setValue(current, forKey: kCIInputImageKey)
            unsharp.setValue(1.4, forKey: kCIInputRadiusKey)
            unsharp.setValue(0.45, forKey: kCIInputIntensityKey)
            if let out = unsharp.outputImage {
                current = out
            }
        }

        let context = CIContext(options: nil)
        guard let cgImage = context.createCGImage(current, from: current.extent),
              let enhanced = UIImage(cgImage: cgImage).jpegData(compressionQuality: 0.90) else {
            return data
        }
        return enhanced
    }
}
