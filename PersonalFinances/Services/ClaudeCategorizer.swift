import Foundation

/// Categorizes bank transactions with Claude (Messages API over HTTPS — there is no official Swift SDK).
/// Sends only the merchant description, counterparty name, MCC, amount and the account's purpose.
struct ClaudeCategorizer: Sendable {
    static let model = "claude-haiku-5-5"
    static let endpoint = URL(string: "https://api.anthropic.com/v1/messages")!
    static let apiVersion = "2026-10-21"
    static let batchSize = 25

    struct Input: Encodable, Sendable {
        var id: String
        var description: String
        var counterparty: String?
        var mcc: Int?
        var amount: String
        var currency: String
        /// "personal" or "business"
        var account: String
    }

    struct Output: Decodable, Sendable {
        struct Item: Decodable, Sendable {
            var id: String
            var category: String
            /// "high" or "low"
            var confidence: String
            /// Short question to the user when confidence is low; empty otherwise.
            var question: String
            var alternatives: [String]
        }
        var results: [Item]
    }

    enum Failure: LocalizedError {
        case missingKey, invalidKey, rateLimited, overloaded, refused, truncated
        case http(Int, String?)
        case badResponse(String)

        var errorDescription: String? {
            switch self {
            case .missingKey: "Додайте ключ Anthropic API у Налаштуваннях, щоб увімкнути ШІ-категорії."
            case .invalidKey: "Ключ Anthropic API відхилено."
            case .rateLimited: "Досягнуто ліміту запитів до Claude, спробую пізніше."
            case .overloaded: "Claude перевантажений, спробую пізніше."
            case .refused: "Claude відмовився категоризувати ці транзакції."
            case .truncated: "Відповідь Claude обірвалась."
            case let .http(code, message): "Помилка Claude API \(code)\(message.map { ": \($0)" } ?? "")"
            case let .badResponse(details): "Неочікувана відповідь Claude: \(details)"
            }
        }
    }

    var apiKey: String
    var session: URLSession = .shared

    private static let systemPrompt = """
    You categorize bank transactions for a person in Ukraine who uses Monobank. Descriptions are often in \
    Ukrainian or transliterated merchant names (e.g. "Сільпо", "АТБ", "Rozetka", "Glovo", "Bolt", "Нова пошта").

    For each transaction pick exactly one category from the allowed list. Use the MCC as a strong hint but trust \
    a well-known merchant name over a generic MCC. "business" means the expense is for the person's company \
    (software, advertising, accounting, tax payments, coworking) — only likely when account is "business".

    Set confidence to "high" when a reasonable person would agree without more context. Set it to "low" when the \
    category genuinely depends on what was bought or why: transfers to private people, marketplaces and \
    supermarkets that sell many kinds of goods (Rozetka, Epicentr, Amazon, AliExpress), unknown merchants, \
    or cash-like operations. When low, write `question` IN UKRAINIAN: one short, friendly sentence addressed to the \
    user (informal "ти") that explains what you're unsure about (e.g. "Rozetka продає все: це була техніка, товари \
    для дому чи подарунок?"), and list 2-4 likely categories in `alternatives` (first = your best guess). \
    When high, `question` is "" and `alternatives` is [].
    """

    func categorize(_ inputs: [Input]) async throws -> [Output.Item] {
        guard !apiKey.isEmpty else { throw Failure.missingKey }
        let categories = SpendingCategory.allCases.map(\.rawValue)
        let schema: [String: Any] = [
            "type": "object",
            "properties": [
                "results": [
                    "type": "array",
                    "items": [
                        "type": "object",
                        "properties": [
                            "id": ["type": "string"],
                            "category": ["type": "string", "enum": categories],
                            "confidence": ["type": "string", "enum": ["high", "low"]],
                            "question": ["type": "string"],
                            "alternatives": ["type": "array", "items": ["type": "string", "enum": categories]],
                        ],
                        "required": ["id", "category", "confidence", "question", "alternatives"],
                        "additionalProperties": false,
                    ],
                ],
            ],
            "required": ["results"],
            "additionalProperties": false,
        ]

        let payload = String(data: try JSONEncoder().encode(inputs), encoding: .utf8) ?? "[]"
        let body: [String: Any] = [
            "model": Self.model,
            "max_tokens": 8_000,
            "system": Self.systemPrompt,
            "output_config": [
                // Classification: low effort keeps it fast and cheap.
                "effort": "low",
                "format": ["type": "json_schema", "schema": schema],
            ],
            "messages": [
                ["role": "user", "content": "Categorize these transactions. Return one result per id.\n\n\(payload)"],
            ],
        ]

        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "content-type")
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            let message = (try? JSONDecoder().decode(APIErrorBody.self, from: data))?.error.message
            switch status {
            case 401, 403: throw Failure.invalidKey
            case 429: throw Failure.rateLimited
            case 529: throw Failure.overloaded
            default: throw Failure.http(status, message)
            }
        }

        let message = try JSONDecoder().decode(MessageResponse.self, from: data)
        switch message.stop_reason {
        case "refusal": throw Failure.refused
        case "max_tokens": throw Failure.truncated
        default: break
        }
        // With output_config.format the text block holds JSON matching the schema.
        guard let text = message.content.first(where: { $0.type == "text" })?.text,
              let json = text.data(using: .utf8) else {
            throw Failure.badResponse("no text block")
        }
        do {
            return try JSONDecoder().decode(Output.self, from: json).results
        } catch {
            throw Failure.badResponse(String(describing: error))
        }
    }

    private struct MessageResponse: Decodable {
        struct Block: Decodable {
            var type: String
            var text: String?
        }
        var content: [Block]
        var stop_reason: String?
    }

    private struct APIErrorBody: Decodable {
        struct Detail: Decodable { var message: String }
        var error: Detail
    }
}
