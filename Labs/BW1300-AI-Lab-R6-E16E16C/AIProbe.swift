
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
                    請觀察這張智慧眼鏡拍攝的照片。

                    僅輸出一個合法 JSON 物件，不要 Markdown、
                    程式碼區塊、前言或其他文字。

                    必須包含以下三個欄位：
                    "scene_summary": 一句繁體中文場景摘要
                    "observations": 1 到 6 筆可見特徵的字串陣列
                    "uncertainties": 無法確認內容的字串陣列

                    observations 僅描述實際可見的物件、
                    位置、顏色、動作與環境。
                    不要臆測人物身分、品牌、地點、功能或意圖。
                    對模糊、無法判斷的細節，放入 uncertainties。
                    不要猜測螢幕或標籤上的文字，
                    OCR 將由另一個專用程序處理。
                    不要提供自行推估的信心分數。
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
