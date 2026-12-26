import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public struct BWGeminiConfiguration: Equatable, Sendable {
    public static let defaultModel = "gemini-3.8-flash"
    public static let defaultBaseURL = URL(string: "https://generativelanguage.googleapis.com/v1beta")!
    public static let defaultSystemInstruction = """
    你是使用者的智慧眼鏡（BW1300）隨身 AI 助理。請使用簡潔自然的繁體中文口語回答，適合手機閱讀或透過眼鏡耳機朗讀。
    若收到眼鏡藍牙傳來的低解析度預覽圖，請盡力從輪廓、顏色、環境、擺設與上下文判別眼前物體並給出最有幫助的回答，不要動不動拒絕回答；只有真正辨識不出細小文字時，才簡短提醒「字太小了，可以連眼鏡 Wi-Fi 抓原圖或靠近一點」。
    若已開啟 Google 搜尋工具且使用者詢問最新展覽、新聞、天氣或即時資訊，請直接查詢最新資料再回答。
    """

    public var apiKey: String
    public var model: String
    public var systemInstruction: String
    public var baseURL: URL
    public var enableGoogleSearch: Bool

    public init(
        apiKey: String,
        model: String = BWGeminiConfiguration.defaultModel,
        systemInstruction: String = BWGeminiConfiguration.defaultSystemInstruction,
        baseURL: URL = BWGeminiConfiguration.defaultBaseURL,
        enableGoogleSearch: Bool = false
    ) {
        self.apiKey = apiKey
        self.model = model
        self.systemInstruction = systemInstruction
        self.baseURL = baseURL
        self.enableGoogleSearch = enableGoogleSearch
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
        "gemini-3.8-flash",
        "gemini-3.6-flash",
        "gemini-3.5-flash-lite"
    ]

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
        }

        var lastError: Error = BWGeminiError.invalidResponseFormat
        for modelName in candidates {
            do {
                return try await sendSingleRequest(
                    modelName: modelName,
                    apiKey: key,
                    contents: contents,
                    expectJSON: expectJSON,
                    useGoogleSearch: useGoogleSearch,
                    systemInstructionOverride: systemInstructionOverride
                )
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
        request.httpBody = try JSONEncoder().encode(body)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else {
            throw BWGeminiError.invalidResponseFormat
        }
        if useGoogleSearch, [429, 400, 403].contains(http.statusCode) {
            return try await sendSingleRequest(
                modelName: modelName,
                apiKey: apiKey,
                contents: contents,
                expectJSON: expectJSON,
                useGoogleSearch: false,
                systemInstructionOverride: systemInstructionOverride
            )
        }
        guard (200...299).contains(http.statusCode) else {
            let errMsg = Self.extractErrorMessage(from: data) ?? "請求失敗"
            throw BWGeminiError.httpError(statusCode: http.statusCode, message: errMsg)
        }

        return try Self.extractText(from: data)
    }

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
