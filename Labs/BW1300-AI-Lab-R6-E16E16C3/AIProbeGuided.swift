
import Foundation
import FoundationModels

@Generable
struct BW1300SceneAnalysis {

    @Guide(description: "一句繁體中文場景摘要，只描述照片可觀察的內容")
    var sceneSummary: String

    @Guide(description: "一到六項實際可見的物件、位置與環境特徵，不猜測")
    var observations: [String]

    @Guide(description: "無法確定的細節；沒有時使用空陣列")
    var uncertainties: [String]
}

@main
struct GuidedAIProbe {

    static func main() async {

        guard CommandLine.arguments.count == 2 else {
            print("AI_RESULT=HOLD_ARGUMENTS")
            return
        }

        let url = URL(
            fileURLWithPath: CommandLine.arguments[1]
        )

        if #available(macOS 27.0, *) {

            let model = SystemLanguageModel.default

            print(
                "FM_AVAILABILITY=" +
                String(describing: model.availability)
            )

            guard model.isAvailable else {
                print("AI_RESULT=HOLD_MODEL_NOT_READY")
                return
            }

            do {
                let session = LanguageModelSession()

                let response = try await session.respond(
                    generating: BW1300SceneAnalysis.self
                ) {
                    """
                    觀察這張智慧眼鏡拍攝的照片。

                    請以繁體中文提供：
                    1. 一句場景摘要
                    2. 實際可見的物件與環境
                    3. 無法確定的資訊

                    只根據照片中的視覺證據回答。
                    不要臆測人物身分、品牌或地點。
                    不要猜測看不清楚的文字。
                    不要提供未經證實的功能或意圖。
                    """

                    Attachment(
                        imageURL: url,
                        orientation: nil
                    )
                }

                let value = response.content

                let object: [String: Any] = [
                    "scene_summary": value.sceneSummary,
                    "observations": value.observations,
                    "uncertainties": value.uncertainties
                ]

                let data = try JSONSerialization.data(
                    withJSONObject: object,
                    options: [.prettyPrinted, .sortedKeys]
                )

                guard let text = String(
                    data: data,
                    encoding: .utf8
                ) else {
                    print("AI_RESULT=HOLD_ENCODING")
                    return
                }

                print("AI_JSON_BEGIN")
                print(text)
                print("AI_JSON_END")
                print("AI_RESULT=PASS")

            } catch {
                print("AI_RESULT=HOLD_INFERENCE")
                print("AI_ERROR_TYPE=\(type(of: error))")
                print("AI_ERROR=\(error)")
            }

        } else {
            print("AI_RESULT=HOLD_OS_VERSION")
        }
    }
}
