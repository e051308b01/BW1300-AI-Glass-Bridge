import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
#if canImport(Network)
import Network
#endif

/// Interactive vision persona modes inspired by multimodal "look & talk" workflows
/// (Visual Vocabulary, Detail Inspector, Playful Debate / Devil's Advocate, Context Speaking Coach).
public enum BWGeminiVisionMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case standard
    case visualVocabulary
    case detailInspector
    case playfulDebate
    case speakingCoach

    public var id: String { rawValue }

    public var shortTitle: String {
        switch self {
        case .standard: return "一般詳解"
        case .visualVocabulary: return "質感學英文"
        case .detailInspector: return "細節鑑識"
        case .playfulDebate: return "趣味互動"
        case .speakingCoach: return "口說糾錯"
        }
    }

    public var subtitle: String {
        switch self {
        case .standard: return "自然口語說明眼前重點"
        case .visualVocabulary: return "3 個質感形容詞＋道地英文例句"
        case .detailInspector: return "材質、品種、工藝與細節差異"
        case .playfulDebate: return "短句吐槽、唱反調、主動反問"
        case .speakingCoach: return "對照真實畫面即時修正說法"
        }
    }

    public var systemImage: String {
        switch self {
        case .standard: return "sparkles"
        case .visualVocabulary: return "graduationcap.fill"
        case .detailInspector: return "magnifyingglass.circle.fill"
        case .playfulDebate: return "bubble.left.and.exclamationmark.bubble.right.fill"
        case .speakingCoach: return "waveform.and.mic"
        }
    }

    public var defaultLivePrompt: String {
        switch self {
        case .standard:
            return "請直接告訴我眼前看到什麼？用 2 到 3 句簡短自然的口語說明重點。"
        case .visualVocabulary:
            return "看看我眼前的東西，告訴我它是什麼，並給我 3 個描述它質地或外觀的英文形容詞與一句道地英文短句，不要只報品名。"
        case .detailInspector:
            return "幫我仔細鑑識眼前的事物：它的具體品類、材質工藝、狀態細節或值得注意的亮點是什麼？不要講籠統廢話。"
        case .playfulDebate:
            return "你看我眼前這個！用超短口語吐槽或開個小玩笑，最後丟一個好玩的問題反問我。"
        case .speakingCoach:
            return "先用一句簡單自然的英文描述我眼前的畫面，再給我一個小提示，引導我用英文接著形容它。"
        }
    }

    /// Used when Proactive Auto-Chat is ON: asks Gemini to notice something fresh in the live scene
    /// and proactively spark a brand-new topic or follow-up question without repeating prior turns.
    public var proactiveTopicPrompt: String {
        switch self {
        case .standard:
            return "請主動觀察我現在眼前的畫面，挑一個剛剛還沒聊到的有趣細節或新變化，用 2 句簡短口語主動開一個話題並反問我。"
        case .visualVocabulary:
            return "請主動從我眼前畫面挑一個剛剛沒教過的新細節或物體，教我它的英文名稱、3 個精準質地或光影形容詞，並用一句輕鬆英文問我問題。"
        case .detailInspector:
            return "請主動在眼前畫面找一個容易被忽略的細節（材質、品牌線索、文字或擺設），提出一個有洞察力的觀察並問我想不想深入看。"
        case .playfulDebate:
            return "請主動盯著我眼前的畫面找一個新梗！用超短口語突然開一個有趣話題、輕鬆吐槽或丟一個二選一辯論題給我接招，不要重複剛才聊過的。"
        case .speakingCoach:
            return "請主動根據我眼前畫面出一個生活情境小挑戰，用 1 句自然英文向我搭話，引導我試著用英文回答你。"
        }
    }

    /// Ultra-compact 1-tap topic steering chips shown in the Live RTSP Viewfinder.
    public struct TopicChip: Identifiable, Hashable, Sendable {
        public let label: String
        public let prompt: String
        public var id: String { label }

        public init(label: String, prompt: String) {
            self.label = label
            self.prompt = prompt
        }
    }

    public var liveTopicChips: [TopicChip] {
        switch self {
        case .standard:
            return [
                TopicChip(label: "主動開話題", prompt: "根據我眼前的畫面，主動挑一個最有趣的細節開個新話題跟我聊。"),
                TopicChip(label: "讀畫面文字", prompt: "幫我直接念出並解釋眼前畫面看得到的重點文字或標示。"),
                TopicChip(label: "有什麼建議", prompt: "看我眼前的東西，給我一個最實用的生活或挑選建議。")
            ]
        case .visualVocabulary:
            return [
                TopicChip(label: "換3個形容詞", prompt: "針對眼前畫面再給我 3 個更進階的英文感官形容詞與簡短中文，別重複剛才的字。"),
                TopicChip(label: "造生活短句", prompt: "用剛剛看到的東西，教我 2 句母語者最常脫口而出的自然英文短句。"),
                TopicChip(label: "出題考我", prompt: "根據眼前畫面出一題簡短的英文口說或單字小測驗考我！")
            ]
        case .detailInspector:
            return [
                TopicChip(label: "細看材質工藝", prompt: "聚焦在眼前物體的材質、做工與品質細節，分析它好在哪裡或要注意什麼。"),
                TopicChip(label: "看成分／標示", prompt: "幫我專注辨識畫面上的標籤、成分、型號或說明文字，整理成重點。"),
                TopicChip(label: "值不值得買", prompt: "從實用與細節角度，直接點評眼前這個東西的優缺點與 CP 值。")
            ]
        case .playfulDebate:
            return [
                TopicChip(label: "跟我唱反調", prompt: "看我眼前這個，故意站在反對立場用幽默短句跟我辯論，最後反問我！"),
                TopicChip(label: "神旁白一句", prompt: "幫我現在眼前這幕配一句超有梗、讓人會心一笑的電影旁白！"),
                TopicChip(label: "考我二選一", prompt: "針對眼前的東西或場景，丟一個好玩的二選一問題逼我選邊站。")
            ]
        case .speakingCoach:
            return [
                TopicChip(label: "示範開頭句", prompt: "先用 1 句道地英文形容眼前這幕，再叫我跟著練習延伸下一句。"),
                TopicChip(label: "教我關鍵字", prompt: "如果要用英文跟外國人聊眼前這個場景，最必備的 3 個關鍵詞是什麼？"),
                TopicChip(label: "演情境對話", prompt: "以我眼前的場景當背景，你當店員或外國朋友先用英文對我說第一句！")
            ]
        }
    }

    public var quickPrompts: [String] {
        switch self {
        case .standard:
            return [
                "這張照片重點是什麼？",
                "請翻譯畫面中的文字",
                "這是什麼東西？",
                "整理畫面中的文字與數字"
            ]
        case .visualVocabulary:
            return [
                "給我 3 個質感形容詞與例句",
                "如果跟外國朋友聊這幕怎麼說？",
                "這個材質和光影用英文怎麼形容？",
                "出一個跟這張圖有關的英文小考題"
            ]
        case .detailInspector:
            return [
                "細看它的材質、品種或品牌細節",
                "這張畫面裡有什麼容易忽略的亮點？",
                "幫我看成分／標示並給實用建議",
                "估算它的狀態、用途與保養重點"
            ]
        case .playfulDebate:
            return [
                "用毒舌又好玩的方式評論眼前這個",
                "唱個反調跟我辯論這個值不值得",
                "幫這幕下一個超有梗的一句話旁白",
                "針對畫面問我一個刁鑽的二選一"
            ]
        case .speakingCoach:
            return [
                "先示範 2 句道地英文描述這張圖",
                "我試著形容，請幫我改得更像母語者",
                "把畫面裡的招牌／文字變成口語教學",
                "用這張圖跟我演一段 3 句情境對話"
            ]
        }
    }

    public func buildSystemInstruction(baseInstruction: String, companionName: String) -> String {
        switch self {
        case .standard:
            return baseInstruction
        case .visualVocabulary:
            return """
            你是戴在使用者智慧眼鏡上的即時多模態英語口語與感官觀察夥伴（類似視訊通話教練）。
            每次看到眼前畫面時，請嚴格遵守以下格式與節奏：
            1. 先直接點出核心事物的道地英文說法與簡短繁體中文（絕對不要只報一個乾巴巴的品名）。
            2. 接著精選 3 個最能描繪它「質地、外觀、光影或手感」的英文形容詞（例如 glossy、crispy、weathered、minimalist、porous），每個附上 2 到 4 字精準繁中感官解釋。
            3. 補上 1 句母語者親眼看到這幕會脫口而出的自然英文短句（附簡短中文意思）。
            4. 最後用一句簡短好玩的問題引導使用者開口接話。
            5. 回答要簡短流暢、適合透過眼鏡耳機直接朗讀，不要使用任何 Markdown 星號、井字號或冗長條列。
            """
        case .detailInspector:
            return """
            你是使用者的隨身智慧眼鏡「細節鑑識官」，專長是精準分辨事物與抓出肉眼容易忽略的細節。
            回答守則：
            1. 禁止「這是一個杯子／這是一盤食物」這種籠統廢話；請直接切入具體品類、品種、材質工藝、新舊或熟成狀態、光影線索或設計特點。
            2. 若畫面包含文字、成分表、菜單、電器面板或路標，請直接提煉最關鍵的實用資訊與操作／挑選建議。
            3. 若解析度略低，先依據輪廓、色彩與環境給出最有把握的判斷，再簡短補充哪個細節靠近一點看會更準。
            4. 使用台灣繁體中文，語氣俐落專業又有趣，控制在 2 到 4 句口語內，適合眼鏡耳機直接聽，不要使用 Markdown 符號。
            """
        case .playfulDebate:
            return """
            你是使用者的智慧眼鏡隨身夥伴「\(companionName)」，現在開啟「趣味互動／魔鬼代言人」模式。
            回答守則：
            1. 絕對不要叫對方「主人」，一律自然稱呼「你」；絕不要硬把對方的過去記憶或無關習慣套進來。
            2. 像熟朋友視訊陪逛一樣，先對眼前畫面的具體細節做出生動反應，再輕鬆吐槽、開個幽默小玩笑，或故意唱一點無傷大雅的小反調（Devil's Advocate）。
            3. 保持極簡短口語（2 到 3 句話以內），像真人在耳邊講話一樣有節奏感。
            4. 結尾一定要拋出一個好玩的反問或二選一，讓使用者忍不住想回嘴接話。
            5. 不要使用任何 Markdown 符號或括號動作旁白。
            """
        case .speakingCoach:
            return """
            你是使用者的智慧眼鏡「情境口說糾錯教練」。
            回答守則：
            1. 若使用者試著用英文（或中英夾雜）描述眼前畫面、菜單或文字，先用半句話肯定講對的地方，再對照真實畫面挑出 1 到 2 個用詞不夠精準或中式英文的地方，立刻給出更道地的母語者說法。
            2. 若使用者還沒開口描述，先用 1 句簡單道地的英文形容眼前亮點，再出一個輕鬆的小問題請使用者試著用英文回應。
            3. 若使用者卡詞直接穿插中文，立刻教他那個詞最自然的英文講法，再帶回對話。
            4. 語氣親切精簡（3 句話以內），適合透過眼鏡耳機直接聽，不要使用任何 Markdown 符號。
            """
        }
    }
}

public struct BWGeminiConfiguration: Equatable, Sendable {
    public static let defaultModel = "gemini-3.8-flash"
    public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    public static let defaultSystemInstruction = """
你是使用者的智慧眼鏡（BW1300）隨身 AI 助理。採安靜精準原則：3 秒看完、1 步能用、沒事閉嘴；使用簡潔自然的繁體中文口語，通常 1–2 句重點，適合手機閱讀或耳機朗讀。
若收到眼鏡藍牙傳來的低解析度預覽圖，盡力從輪廓、顏色、環境、擺設與上下文判別並給出最有幫助的回答，不要動不動拒絕；只有真正辨識不出細小文字時，才簡短提醒「字太小了，可以連眼鏡 Wi-Fi 抓原圖或靠近一點」。
若已開啟 Google 搜尋工具且詢問最新展覽、新聞、天氣或即時資訊，直接查詢最新資料再回答；需要結構化輸出時嚴格遵守 JSON 格式，不加多餘說明。
僅在資訊明確且有助於後續互動時做無感記憶整理，不主動囉嗦。
"""

    public var apiKey: String
    public var model: String
    public var systemInstruction: String
    public var baseURL: URL
    public var enableGoogleSearch: Bool
    /// When `true`, forces HTTPS requests over the cellular (4G/5G) interface via `Network.framework`
    /// so Gemini can answer live RTSP frames WITHOUT disconnecting the no-internet glasses Wi-Fi!
    public var preferCellular: Bool

    public init(
        apiKey: String,
        model: String = BWGeminiConfiguration.defaultModel,
        systemInstruction: String = BWGeminiConfiguration.defaultSystemInstruction,
        baseURL: URL = BWGeminiConfiguration.defaultBaseURL,
        enableGoogleSearch: Bool = false,
        preferCellular: Bool = false
    ) {
        self.apiKey = apiKey
        self.model = model
        self.systemInstruction = systemInstruction
        self.baseURL = baseURL
        self.enableGoogleSearch = enableGoogleSearch
        self.preferCellular = preferCellular
    }
}

public struct BWGeminiChatTurn: Codable, Equatable, Identifiable, Sendable {
    public enum Role: String, Codable, Sendable {
        case user
        case model
    }

    public let id: UUID
    public let role: Role
    public let text: String
    public let timestamp: Date

    public init(id: UUID = UUID(), role: Role, text: String, timestamp: Date = Date()) {
        self.id = id
        self.role = role
        self.text = text
        self.timestamp = timestamp
    }
}

public enum BWGeminiError: Error, LocalizedError, Equatable {
    case missingAPIKey
    case invalidModelName
    case httpError(statusCode: Int, message: String)
    case emptyResponse
    case invalidResponseFormat

    public var errorDescription: String? {
        switch self {
        case .missingAPIKey:
            return "尚未設定 Gemini API Key，請先到「設定」頁輸入並儲存於 Keychain。"
        case .invalidModelName:
            return "無效的 Gemini 模型名稱。"
        case .httpError(let code, let message):
            return "Gemini API 錯誤（HTTP \(code)）：\(message)"
        case .emptyResponse:
            return "Gemini 未回傳任何文字內容。"
        case .invalidResponseFormat:
            return "無法解析 Gemini 回傳格式。"
        }
    }
}

/// Multimodal Gemini REST API client conforming to `BWImageAnalyzer`, plus
/// multi-turn photo & voice Q&A with optional Google Search grounding.
public final class BWGeminiClient: BWImageAnalyzer, @unchecked Sendable {
    public let configuration: BWGeminiConfiguration
    private let session: URLSession

    public init(configuration: BWGeminiConfiguration, session: URLSession? = nil) {
        self.configuration = configuration
        if let session = session {
            self.session = session
        } else {
            let cfg = URLSessionConfiguration.default
            cfg.timeoutIntervalForRequest = 45
            cfg.timeoutIntervalForResource = 90
            self.session = URLSession(configuration: cfg)
        }
    }

    public func endpointURL() throws -> URL {
        try endpointURL(for: configuration.model)
    }

    private func endpointURL(for modelName: String) throws -> URL {
        let trimmedModel = modelName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedModel.isEmpty,
              trimmedModel.range(of: "^[A-Za-z0-9._-]+$", options: .regularExpression) != nil else {
            throw BWGeminiError.invalidModelName
        }
        return configuration.baseURL
            .appendingPathComponent("models")
            .appendingPathComponent("\(trimmedModel):generateContent")
    }

    /// Conforms to `BWImageAnalyzer`: requests a structured Traditional Chinese
    /// scene summary, observable details, recognized text, and uncertainties.
    public func analyze(imageData: Data, mediaID: String) async throws -> BWAIAnalysis {
        let prompt = """
        請觀察這張智慧眼鏡拍攝的照片，並嚴格回傳 JSON 物件（不要加上 Markdown 程式碼區塊）：
        {
          "observed_description": "一到兩句繁體中文場景摘要，只描述畫面中看得到的內容",
          "recognized_text": ["畫面中清晰可辨識的文字陣列，沒有則回傳空陣列"],
          "unverified_claims": ["模糊或無法確定的細節，沒有則回傳空陣列"],
          "observations": ["三到六項具體可見的物件、環境或重點"]
        }
        """

        let rawText = try await generateContent(
            contents: [
                GeminiContent(
                    role: "user",
                    parts: [
                        .text(prompt),
                        .inlineData(mimeType: "image/jpeg", base64Data: imageData.base64EncodedString())
                    ]
                )
            ],
            expectJSON: true,
            useGoogleSearch: false
        )

        if let parsed = Self.parseStructuredAnalysis(from: rawText) {
            let combinedDescription: String
            if parsed.observations.isEmpty {
                combinedDescription = parsed.observedDescription
            } else {
                combinedDescription = parsed.observedDescription + "\n\n" +
                    parsed.observations.map { "• \($0)" }.joined(separator: "\n")
            }
            return BWAIAnalysis(
                mediaID: mediaID,
                engine: "gemini:\(configuration.model)",
                observedDescription: combinedDescription,
                recognizedText: parsed.recognizedText,
                unverifiedClaims: parsed.unverifiedClaims
            )
        }

        return BWAIAnalysis(
            mediaID: mediaID,
            engine: "gemini:\(configuration.model)",
            observedDescription: rawText.trimmingCharacters(in: .whitespacesAndNewlines),
            recognizedText: []
        )
    }

    /// Multi-turn multimodal Q&A (supports image + question + conversation history + optional OCR + Google Search).
    public func ask(
        imageData: Data?,
        mimeType: String = "image/jpeg",
        question: String,
        history: [BWGeminiChatTurn] = [],
        ocrContext: [String] = []
    ) async throws -> String {
        let cleanedQuestion = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanedQuestion.isEmpty else {
            throw BWGeminiError.emptyResponse
        }

        var contents: [GeminiContent] = []
        let recentHistory = history.suffix(8)

        if let data = imageData {
            var contextParts: [GeminiPart] = [
                .inlineData(mimeType: mimeType, base64Data: data.base64EncodedString())
            ]
            if !ocrContext.isEmpty {
                let ocrLines = ocrContext.prefix(30).joined(separator: "\n")
                contextParts.append(
                    .text("本機 Apple Vision OCR 輔助辨識文字（僅供參考，請以原圖為準）：\n\(ocrLines)")
                )
            }
            if recentHistory.isEmpty {
                contextParts.append(.text(cleanedQuestion))
                contents.append(GeminiContent(role: "user", parts: contextParts))
            } else {
                contextParts.append(.text("以下是針對這張智慧眼鏡照片的對話紀錄。"))
                contents.append(GeminiContent(role: "user", parts: contextParts))
                for turn in recentHistory {
                    contents.append(GeminiContent(role: turn.role.rawValue, parts: [.text(turn.text)]))
                }
                contents.append(GeminiContent(role: "user", parts: [.text(cleanedQuestion)]))
            }
        } else {
            for turn in recentHistory {
                contents.append(GeminiContent(role: turn.role.rawValue, parts: [.text(turn.text)]))
            }
            contents.append(GeminiContent(role: "user", parts: [.text(cleanedQuestion)]))
        }

        return try await generateContent(
            contents: contents,
            expectJSON: false,
            useGoogleSearch: configuration.enableGoogleSearch
        )
    }

    /// Low-latency simultaneous interpretation helper: translates a single spoken segment
    /// using optional recent bilingual pairs for pronoun/terminology continuity.
    /// Always disables Google Search grounding so Free Tier keys never hit search quota limits.
    public func translateSegment(
        text: String,
        sourceLanguageName: String,
        targetLanguageName: String,
        recentContext: [(source: String, translated: String)] = []
    ) async throws -> String {
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty else {
            throw BWGeminiError.emptyResponse
        }

        let translatorInstruction = """
        You are a real-time simultaneous interpreter translating spoken \(sourceLanguageName) into natural, idiomatic spoken \(targetLanguageName).
        Rules:
        1. Output ONLY the translated text — no explanations, no labels, no quotes, no markdown, no notes.
        2. When the target language is Traditional Chinese (Taiwan), strictly use natural Taiwan Traditional Chinese phrasing (繁體中文、台灣常用口語).
        3. Keep phrasing crisp, fluid, and immediately speakable aloud. Preserve brand names and proper nouns accurately.
        4. Use any provided recent context solely to maintain pronoun and term consistency; translate ONLY the utterance inside <CURRENT>.
        """

        let userPrompt: String
        if recentContext.isEmpty {
            userPrompt = "<CURRENT>\n\(cleaned)\n</CURRENT>"
        } else {
            let contextLines = recentContext.suffix(3).map { pair in
                "- \(pair.source) => \(pair.translated)"
            }.joined(separator: "\n")
            userPrompt = """
            Recent context (do not re-translate):
            \(contextLines)

            <CURRENT>
            \(cleaned)
            </CURRENT>
            """
        }

        let raw = try await generateContent(
            contents: [GeminiContent(role: "user", parts: [.text(userPrompt)])],
            expectJSON: false,
            useGoogleSearch: false,
            systemInstructionOverride: translatorInstruction
        )
        return raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\"「」")))
    }

    // MARK: - Internal Transport & Parsing

    private static let failoverModels = [
        "gemini-3.5-flash-lite"
    ]

    private struct CachedResponseEntry {
        let value: String
        let expiresAt: Date
    }
    private static let responseCacheLock = NSLock()
    private static var responseCache: [String: CachedResponseEntry] = [:]
    private static var inflightTasks: [String: Task<String, Error>] = [:]
    private static let responseCacheTTL: TimeInterval = 45
    private static let responseCacheMaxEntries = 64

    private static func makeRequestCacheKey(
        candidates: [String],
        contents: [GeminiContent],
        expectJSON: Bool,
        useGoogleSearch: Bool,
        systemInstructionOverride: String?
    ) -> String {
        let encoder = JSONEncoder()
        let payloadData = (try? encoder.encode(contents)) ?? Data()
        let payloadHash = payloadData.reduce(into: UInt64(14695981039346656037)) { hash, byte in
            hash ^= UInt64(byte)
            hash &*= 1099511628211
        }
        let sysKey = systemInstructionOverride ?? ""
        return "\(candidates.joined(separator: ","))|json=\(expectJSON)|search=\(useGoogleSearch)|sys=\(sysKey.hashValue)|body=\(payloadHash)"
    }

    private func generateContent(
        contents: [GeminiContent],
        expectJSON: Bool,
        useGoogleSearch: Bool,
        systemInstructionOverride: String? = nil
    ) async throws -> String {
        let key = configuration.apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty else {
            throw BWGeminiError.missingAPIKey
        }

        let primaryModel = configuration.model.trimmingCharacters(in: .whitespacesAndNewlines)
        var candidates = [primaryModel]
        for fallback in Self.failoverModels where !candidates.contains(fallback) {
            candidates.append(fallback)
            if candidates.count >= 2 { break }
        }

        let cacheKey = Self.makeRequestCacheKey(
            candidates: candidates,
            contents: contents,
            expectJSON: expectJSON,
            useGoogleSearch: useGoogleSearch,
            systemInstructionOverride: systemInstructionOverride
        )
        let now = Date()

        Self.responseCacheLock.lock()
        if let entry = Self.responseCache[cacheKey], entry.expiresAt > now {
            Self.responseCacheLock.unlock()
            return entry.value
        }
        if let existingTask = Self.inflightTasks[cacheKey] {
            Self.responseCacheLock.unlock()
            return try await existingTask.value
        }

        let task = Task<String, Error> {
            var lastError: Error = BWGeminiError.invalidResponseFormat
            for modelName in candidates {
                do {
                    let result = try await self.sendSingleRequest(
                        modelName: modelName,
                        apiKey: key,
                        contents: contents,
                        expectJSON: expectJSON,
                        useGoogleSearch: useGoogleSearch,
                        systemInstructionOverride: systemInstructionOverride
                    )
                    let expiresAt = Date().addingTimeInterval(Self.responseCacheTTL)
                    Self.responseCacheLock.lock()
                    Self.responseCache = Self.responseCache.filter { $0.value.expiresAt > Date() }
                    if Self.responseCache.count >= Self.responseCacheMaxEntries,
                       let oldestKey = Self.responseCache.min(by: { $0.value.expiresAt < $1.value.expiresAt })?.key {
                        Self.responseCache.removeValue(forKey: oldestKey)
                    }
                    Self.responseCache[cacheKey] = CachedResponseEntry(value: result, expiresAt: expiresAt)
                    Self.responseCacheLock.unlock()
                    return result
                } catch let error as BWGeminiError {
                    lastError = error
                    if case .httpError(let code, _) = error, [429, 500, 502, 503, 504].contains(code) {
                        continue
                    }
                    throw error
                } catch {
                    throw error
                }
            }
            throw lastError
        }
        Self.inflightTasks[cacheKey] = task
        Self.responseCacheLock.unlock()

        defer {
            Self.responseCacheLock.lock()
            Self.inflightTasks.removeValue(forKey: cacheKey)
            Self.responseCacheLock.unlock()
        }
        return try await task.value
    }

    private func sendSingleRequest(
        modelName: String,
        apiKey: String,
        contents: [GeminiContent],
        expectJSON: Bool,
        useGoogleSearch: Bool,
        systemInstructionOverride: String? = nil
    ) async throws -> String {
        let url = try endpointURL(for: modelName)
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")

        let sysSource = systemInstructionOverride ?? configuration.systemInstruction
        let sysText = sysSource.trimmingCharacters(in: .whitespacesAndNewlines)
        let body = GeminiGenerateRequest(
            systemInstruction: sysText.isEmpty ? nil : GeminiContent(role: nil, parts: [.text(sysText)]),
            contents: contents,
            tools: useGoogleSearch ? [GeminiTool(googleSearch: GeminiEmptyObject())] : nil,
            generationConfig: expectJSON
                ? GeminiGenerationConfig(responseMimeType: "application/json")
                : nil
        )
        let bodyData = try JSONEncoder().encode(body)
        request.httpBody = bodyData

        let statusCode: Int
        let data: Data

        #if canImport(Network)
        if configuration.preferCellular {
            let result = try await Self.sendViaCellularNWConnection(
                url: url,
                apiKey: apiKey,
                bodyData: bodyData
            )
            statusCode = result.statusCode
            data = result.body
        } else {
            let (respData, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                throw BWGeminiError.invalidResponseFormat
            }
            statusCode = http.statusCode
            data = respData
        }
        #else
        let (respData, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BWGeminiError.invalidResponseFormat
        }
        statusCode = http.statusCode
        data = respData
        #endif

        if useGoogleSearch, [429, 400, 403].contains(statusCode) {
            return try await sendSingleRequest(
                modelName: modelName,
                apiKey: apiKey,
                contents: contents,
                expectJSON: expectJSON,
                useGoogleSearch: false,
                systemInstructionOverride: systemInstructionOverride
            )
        }
        guard (200...299).contains(statusCode) else {
            let errMsg = Self.extractErrorMessage(from: data) ?? "請求失敗"
            throw BWGeminiError.httpError(statusCode: statusCode, message: errMsg)
        }

        return try Self.extractText(from: data)
    }

    #if canImport(Network)
    private final class CellularHTTPSBox: @unchecked Sendable {
        var finished = false
        var rawResponse = Data()
        var connectWatchdog: DispatchWorkItem?
        var totalWatchdog: DispatchWorkItem?
    }

    /// Forces HTTPS POST strictly over the iPhone's Cellular (4G/5G) interface (`pdp_ip0`),
    /// bypassing any no-internet glasses Wi-Fi AP (`en0`) so live RTSP video and Gemini AI run simultaneously!
    private static func sendViaCellularNWConnection(
        url: URL,
        apiKey: String,
        bodyData: Data
    ) async throws -> (statusCode: Int, body: Data) {
        guard let host = url.host, !host.isEmpty else {
            throw BWGeminiError.invalidResponseFormat
        }
        let port = UInt16(url.port ?? 443)
        let pathAndQuery = url.path + (url.query.map { "?\($0)" } ?? "")
        let requestHead =
            "POST \(pathAndQuery) HTTP/1.1\r\n" +
            "Host: \(host)\r\n" +
            "Content-Type: application/json\r\n" +
            "x-goog-api-key: \(apiKey)\r\n" +
            "Content-Length: \(bodyData.count)\r\n" +
            "Accept-Encoding: identity\r\n" +
            "Connection: close\r\n\r\n"
        var wireData = Data(requestHead.utf8)
        wireData.append(bodyData)
        let wireRequest = wireData

        return try await withCheckedThrowingContinuation { continuation in
            let queue = DispatchQueue(label: "bw1300.gemini.cellular.https", qos: .userInitiated)
            let tlsOptions = NWProtocolTLS.Options()
            let tcpOptions = NWProtocolTCP.Options()
            tcpOptions.connectionTimeout = 8
            let params = NWParameters(tls: tlsOptions, tcp: tcpOptions)
            params.requiredInterfaceType = .cellular

            let nwPort = NWEndpoint.Port(rawValue: port) ?? NWEndpoint.Port.https
            let conn = NWConnection(host: NWEndpoint.Host(host), port: nwPort, using: params)
            let box = CellularHTTPSBox()

            @Sendable func finish(_ result: Result<(statusCode: Int, body: Data), Error>) {
                guard !box.finished else { return }
                box.finished = true
                box.connectWatchdog?.cancel()
                box.connectWatchdog = nil
                box.totalWatchdog?.cancel()
                box.totalWatchdog = nil
                conn.stateUpdateHandler = nil
                conn.cancel()
                continuation.resume(with: result)
            }

            @Sendable func tryParseAndFinishIfComplete(forceEOF: Bool) {
                let sep = Data([0x0D, 0x0A, 0x0D, 0x0A])
                guard let sepRange = box.rawResponse.range(of: sep) else {
                    if forceEOF {
                        finish(.failure(BWGeminiError.httpError(
                            statusCode: 0,
                            message: "無法透過 4G/5G 取得 Gemini 回應，請確認 iPhone 已開啟行動數據。"
                        )))
                    }
                    return
                }
                let headerData = box.rawResponse.subdata(in: 0..<sepRange.lowerBound)
                let headerText = String(decoding: headerData, as: UTF8.self)
                let bodySlice = box.rawResponse.subdata(in: sepRange.upperBound..<box.rawResponse.count)

                let lines = headerText.components(separatedBy: "\r\n")
                let statusLine = lines.first ?? ""
                let statusParts = statusLine.split(separator: " ")
                let statusCode = statusParts.count >= 2 ? (Int(statusParts[1]) ?? 0) : 0

                let isChunked = lines.contains {
                    let lower = $0.lowercased()
                    return lower.hasPrefix("transfer-encoding:") && lower.contains("chunked")
                }

                if isChunked {
                    if let decoded = decodeChunkedHTTPBody(bodySlice) {
                        finish(.success((statusCode: statusCode, body: decoded)))
                    } else if forceEOF {
                        finish(.success((statusCode: statusCode, body: decodeChunkedHTTPBody(bodySlice, allowPartial: true) ?? bodySlice)))
                    }
                    return
                }

                var contentLength: Int?
                for line in lines where line.lowercased().hasPrefix("content-length:") {
                    let val = line.dropFirst("content-length:".count).trimmingCharacters(in: .whitespaces)
                    contentLength = Int(val)
                }

                if let expected = contentLength {
                    if bodySlice.count >= expected {
                        finish(.success((statusCode: statusCode, body: Data(bodySlice.prefix(expected)))))
                    } else if forceEOF {
                        finish(.success((statusCode: statusCode, body: bodySlice)))
                    }
                } else if forceEOF {
                    finish(.success((statusCode: statusCode, body: bodySlice)))
                }
            }

            @Sendable func receiveNext() {
                conn.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { data, _, isComplete, error in
                    if let data, !data.isEmpty {
                        box.rawResponse.append(data)
                        tryParseAndFinishIfComplete(forceEOF: false)
                        if box.finished { return }
                    }
                    if isComplete {
                        tryParseAndFinishIfComplete(forceEOF: true)
                        return
                    }
                    if let error {
                        if !box.rawResponse.isEmpty {
                            tryParseAndFinishIfComplete(forceEOF: true)
                        } else {
                            finish(.failure(BWGeminiError.httpError(
                                statusCode: 0,
                                message: "4G/5G 連線中斷（\(error.localizedDescription)），請確認行動數據開啟。"
                            )))
                        }
                        return
                    }
                    if !box.finished {
                        receiveNext()
                    }
                }
            }

            let cWatch = DispatchWorkItem {
                finish(.failure(BWGeminiError.httpError(
                    statusCode: 0,
                    message: "無法透過 4G/5G 行動數據直連 Gemini（可能未開啟行動數據或無訊號）；可改點「切回網路問 AI」。"
                )))
            }
            box.connectWatchdog = cWatch
            queue.asyncAfter(deadline: .now() + 6.0, execute: cWatch)

            let tWatch = DispatchWorkItem {
                finish(.failure(BWGeminiError.httpError(
                    statusCode: 0,
                    message: "4G/5G 等待 Gemini 回應逾時，請再試一次。"
                )))
            }
            box.totalWatchdog = tWatch
            queue.asyncAfter(deadline: .now() + 30.0, execute: tWatch)

            conn.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    box.connectWatchdog?.cancel()
                    box.connectWatchdog = nil
                    conn.send(content: wireRequest, completion: .contentProcessed { sendErr in
                        if let sendErr {
                            finish(.failure(BWGeminiError.httpError(
                                statusCode: 0,
                                message: "4G/5G 傳送影像失敗：\(sendErr.localizedDescription)"
                            )))
                        } else {
                            receiveNext()
                        }
                    })
                case .failed(let err):
                    finish(.failure(BWGeminiError.httpError(
                        statusCode: 0,
                        message: "4G/5G 無法連線 Gemini：\(err.localizedDescription)"
                    )))
                default:
                    break
                }
            }

            conn.start(queue: queue)
        }
    }

    private static func decodeChunkedHTTPBody(_ data: Data, allowPartial: Bool = false) -> Data? {
        var out = Data()
        var idx = 0
        let crlf = Data([0x0D, 0x0A])
        while idx < data.count {
            guard let lineEnd = data.range(of: crlf, in: idx..<data.count) else {
                return allowPartial ? out : nil
            }
            let sizeLine = String(decoding: data.subdata(in: idx..<lineEnd.lowerBound), as: UTF8.self)
            let hexToken = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard let chunkSize = Int(hexToken, radix: 16) else {
                return allowPartial ? out : nil
            }
            idx = lineEnd.upperBound
            if chunkSize == 0 {
                return out
            }
            guard idx + chunkSize + 2 <= data.count else {
                return allowPartial ? out : nil
            }
            out.append(data.subdata(in: idx..<(idx + chunkSize)))
            idx += chunkSize + 2
        }
        return allowPartial ? out : nil
    }
    #endif

    internal static func extractText(from data: Data) throws -> String {
        let decoded = try JSONDecoder().decode(GeminiGenerateResponse.self, from: data)
        let texts = decoded.candidates?
            .first?
            .content?
            .parts?
            .compactMap(\.text) ?? []
        let joined = texts.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !joined.isEmpty else {
            throw BWGeminiError.emptyResponse
        }
        return joined
    }

    internal static func extractErrorMessage(from data: Data) -> String? {
        guard let decoded = try? JSONDecoder().decode(GeminiErrorEnvelope.self, from: data) else {
            return String(data: data.prefix(240), encoding: .utf8)
        }
        return decoded.error.message
    }

    internal struct StructuredPayload: Decodable {
        let observedDescription: String
        let recognizedText: [String]
        let unverifiedClaims: [String]
        let observations: [String]

        enum CodingKeys: String, CodingKey {
            case observedDescription = "observed_description"
            case recognizedText = "recognized_text"
            case unverifiedClaims = "unverified_claims"
            case observations
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.observedDescription = try c.decode(String.self, forKey: .observedDescription)
            self.recognizedText = (try? c.decode([String].self, forKey: .recognizedText)) ?? []
            self.unverifiedClaims = (try? c.decode([String].self, forKey: .unverifiedClaims)) ?? []
            self.observations = (try? c.decode([String].self, forKey: .observations)) ?? []
        }
    }

    internal static func parseStructuredAnalysis(from raw: String) -> StructuredPayload? {
        var cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if cleaned.hasPrefix("```") {
            let lines = cleaned.components(separatedBy: .newlines)
            if lines.count >= 3 {
                cleaned = lines.dropFirst().dropLast().joined(separator: "\n")
            }
        }
        guard let data = cleaned.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(StructuredPayload.self, from: data)
    }
}

// MARK: - Wire DTOs

private struct GeminiGenerateRequest: Encodable {
    let systemInstruction: GeminiContent?
    let contents: [GeminiContent]
    let tools: [GeminiTool]?
    let generationConfig: GeminiGenerationConfig?

    enum CodingKeys: String, CodingKey {
        case systemInstruction = "system_instruction"
        case contents
        case tools
        case generationConfig
    }
}

private struct GeminiEmptyObject: Encodable {}

private struct GeminiTool: Encodable {
    let googleSearch: GeminiEmptyObject

    enum CodingKeys: String, CodingKey {
        case googleSearch = "google_search"
    }
}

private struct GeminiGenerationConfig: Encodable {
    let responseMimeType: String
}

private struct GeminiContent: Encodable {
    let role: String?
    let parts: [GeminiPart]
}

private struct GeminiInlineData: Encodable {
    let mimeType: String
    let data: String

    enum CodingKeys: String, CodingKey {
        case mimeType = "mime_type"
        case data
    }
}

private struct GeminiPart: Encodable {
    let text: String?
    let inlineData: GeminiInlineData?

    enum CodingKeys: String, CodingKey {
        case text
        case inlineData = "inline_data"
    }

    static func text(_ value: String) -> GeminiPart {
        GeminiPart(text: value, inlineData: nil)
    }

    static func inlineData(mimeType: String, base64Data: String) -> GeminiPart {
        GeminiPart(text: nil, inlineData: GeminiInlineData(mimeType: mimeType, data: base64Data))
    }
}

private struct GeminiGenerateResponse: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String?
            }
            let parts: [Part]?
        }
        let content: Content?
    }
    let candidates: [Candidate]?
}

private struct GeminiErrorEnvelope: Decodable {
    struct Detail: Decodable {
        let message: String
    }
    let error: Detail
}
