
import Foundation
import FoundationModels

@main
struct AIProbe {

    static func main() async {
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

                let response = try await session.respond {
                    """
                    請分析這張智慧眼鏡拍攝的照片。
                    使用繁體中文回答：
                    1. 畫面主要內容
                    2. 可觀察到的物件及環境
                    3. 可能值得注意的細節

                    只能描述圖片中可觀察的資訊。
                    不要臆測人物身分、確切地點或品牌。
                    不確定的內容請明確說明。
                    """

                    Attachment(imageURL: url, orientation: nil)
                }

                print("AI_RESULT=PASS")
                print("AI_DESCRIPTION_BEGIN")
                print(response.content)
                print("AI_DESCRIPTION_END")

            } catch {
                print("AI_RESULT=HOLD_INFERENCE")
                print("AI_ERROR=\(error)")
            }

        } else {
            print("AI_RESULT=HOLD_OS_VERSION")
        }
    }
}
