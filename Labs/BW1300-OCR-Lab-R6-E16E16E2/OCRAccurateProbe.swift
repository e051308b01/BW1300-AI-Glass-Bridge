
import Foundation
import Vision
import ImageIO
import Darwin

@main
struct BW1300AccurateOCR {
    static func main() {
        guard CommandLine.arguments.count == 2 else {
            print("OCR_RESULT=HOLD_ARGUMENTS")
            return
        }

        let url = URL(
            fileURLWithPath: CommandLine.arguments[1]
        )

        print("OCR_STAGE=IMAGE_LOADING")
        fflush(stdout)

        guard let source = CGImageSourceCreateWithURL(
            url as CFURL, nil
        ) else {
            print("OCR_RESULT=HOLD_IMAGE_SOURCE")
            return
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1600,
            kCGImageSourceShouldCache: false
        ]

        guard let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0, options as CFDictionary
        ) else {
            print("OCR_RESULT=HOLD_THUMBNAIL")
            return
        }

        print("IMAGE_WIDTH=\(image.width)")
        print("IMAGE_HEIGHT=\(image.height)")
        fflush(stdout)

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.automaticallyDetectsLanguage = false
        request.usesLanguageCorrection = false

        do {
            print("OCR_STAGE=LANGUAGE_CHECK")
            fflush(stdout)

            let supported =
                try request.supportedRecognitionLanguages()

            print("SUPPORTED_LANGUAGES=\(supported)")
            fflush(stdout)

            guard supported.contains("zh-Hant") else {
                print("OCR_RESULT=HOLD_ZH_HANT_UNSUPPORTED")
                return
            }

            var languages = ["zh-Hant"]

            if supported.contains("en-US") {
                languages.append("en-US")
            }

            request.recognitionLanguages = languages

            print("SELECTED_LANGUAGES=\(languages)")
            print("OCR_MODE=ACCURATE")
            print("OCR_STAGE=VISION_START")
            fflush(stdout)

            let start = Date()

            try VNImageRequestHandler(
                cgImage: image,
                options: [:]
            ).perform([request])

            let elapsed = Date().timeIntervalSince(start)
            let results = request.results ?? []

            print("OCR_STAGE=VISION_COMPLETED")
            print(
                "OCR_SECONDS=" +
                String(format: "%.2f", elapsed)
            )
            print("OCR_TEXT_COUNT=\(results.count)")

            for (index, observation) in
                results.prefix(30).enumerated() {

                guard let candidate =
                    observation.topCandidates(1).first
                else { continue }

                let text = candidate.string
                    .replacingOccurrences(
                        of: "\n", with: " "
                    )

                print("OCR_\(index + 1)=\(text)")

                print(
                    "CONFIDENCE_\(index + 1)=" +
                    String(
                        format: "%.3f",
                        candidate.confidence
                    )
                )
            }

            print("OCR_RESULT=PASS_EXECUTED")

        } catch {
            print("OCR_RESULT=HOLD_VISION_ERROR")
            print("OCR_ERROR=\(error)")
        }

        fflush(stdout)
    }
}
