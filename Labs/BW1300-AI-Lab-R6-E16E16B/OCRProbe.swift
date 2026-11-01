
import Foundation
import Vision

@main
struct OCRProbe {
    static func main() {
        let url = URL(
            fileURLWithPath: CommandLine.arguments[1]
        )

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = true
        request.automaticallyDetectsLanguage = true

        do {
            let handler = VNImageRequestHandler(
                url: url,
                options: [:]
            )

            try handler.perform([request])

            let results = request.results ?? []

            print("OCR_EXECUTION=PASS")
            print("OCR_TEXT_COUNT=\(results.count)")

            for (index, observation) in
                results.prefix(20).enumerated() {

                guard let candidate =
                    observation.topCandidates(1).first
                else { continue }

                let value = candidate.string
                    .replacingOccurrences(
                        of: "\n",
                        with: " "
                    )

                print(
                    "OCR_\(index + 1)=\(value)"
                )

                print(
                    "CONFIDENCE_\(index + 1)=" +
                    String(format: "%.3f",
                           candidate.confidence)
                )
            }

            print("OCR_RESULT=PASS_EXECUTED")

        } catch {
            print("OCR_RESULT=HOLD")
            print("OCR_ERROR=\(error)")
        }
    }
}
