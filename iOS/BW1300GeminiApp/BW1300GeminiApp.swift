import SwiftUI
import AppIntents
import BW1300SharedCore

@main
struct BW1300GeminiApp: App {
    @StateObject private var viewModel = BridgeViewModel()

    init() {
        BW1300ShortcutsProvider.updateAppShortcutParameters()
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
        }
    }
}

// MARK: - Siri & Shortcuts App Intent (Hands-Free Locked-Screen Gemini Q&A)

struct AskGeminiIntent: AppIntent {
    static var title: LocalizedStringResource = "問 Gemini"
    static var description = IntentDescription("鎖螢幕免開 App，直接透過 Siri 與智慧眼鏡問 Gemini，並自動存進語音紀錄。")
    static var openAppWhenRun: Bool = false

    @Parameter(
        title: "問題",
        requestValueDialog: IntentDialog("請問你想問 Gemini 什麼？")
    )
    var question: String

    static var parameterSummary: some ParameterSummary {
        Summary("問 Gemini \(\.$question)")
    }

    func perform() async throws -> some IntentResult & ReturnsValue<String> & ProvidesDialog {
        let trimmed = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            let msg = "沒有聽到問題，請再試一次。"
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }

        guard let apiKey = KeychainStore.read(
            service: KeychainSecretKey.geminiService,
            account: KeychainSecretKey.geminiAccount
        ) else {
            let msg = "尚未在 BW1300 Gemini App 設定 API Key，請先打開設定頁填入。"
            return .result(value: msg, dialog: IntentDialog(stringLiteral: msg))
        }

        let defaults = UserDefaults.standard
        let savedModel = defaults.string(forKey: "bw1300.ios.geminiModel")
        let model: String
        if let savedModel, !["gemini-2.5-flash", "gemini-2.0-flash", "gemini-2.5-pro"].contains(savedModel) {
            model = savedModel
        } else {
            model = BWGeminiConfiguration.defaultModel
        }

        let savedPrompt = defaults.string(forKey: "bw1300.ios.geminiSystemPrompt")
        let systemPrompt: String
        if let savedPrompt,
           !(savedPrompt.hasPrefix("你是使用者的智慧眼鏡（BW1300）隨身 AI 助理。") && !savedPrompt.contains("Google 搜尋")) {
            systemPrompt = savedPrompt
        } else {
            systemPrompt = BWGeminiConfiguration.defaultSystemInstruction
        }
        let enableSearch = defaults.object(forKey: "bw1300.ios.enableGoogleSearch") as? Bool ?? false
        let voiceSystemPrompt = systemPrompt + "\n請用簡潔、自然口語的繁體中文回答，適合直接透過語音念出，不要使用 Markdown 符號或星號。"

        let client = BWGeminiClient(
            configuration: BWGeminiConfiguration(
                apiKey: apiKey,
                model: model,
                systemInstruction: voiceSystemPrompt,
                enableGoogleSearch: enableSearch
            )
        )

        do {
            let reply = try await client.ask(imageData: nil, question: trimmed)
            let cleanedReply = reply
                .replacingOccurrences(of: "**", with: "")
                .replacingOccurrences(of: "##", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)

            LocalMediaStore.appendVoiceTurnsToDisk([
                BWGeminiChatTurn(role: .user, text: trimmed),
                BWGeminiChatTurn(role: .model, text: cleanedReply)
            ])

            return .result(
                value: cleanedReply,
                dialog: IntentDialog(stringLiteral: cleanedReply)
            )
        } catch {
            let errMsg = "呼叫 Gemini 失敗：\(error.localizedDescription)"
            return .result(value: errMsg, dialog: IntentDialog(stringLiteral: errMsg))
        }
    }
}

struct BW1300ShortcutsProvider: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: AskGeminiIntent(),
            phrases: [
                "問 \(.applicationName)",
                "用 \(.applicationName) 問 Gemini",
                "跟 \(.applicationName) 聊天",
                "請 \(.applicationName) 回答"
            ],
            shortTitle: "問 Gemini",
            systemImageName: "sparkles"
        )
    }
}
