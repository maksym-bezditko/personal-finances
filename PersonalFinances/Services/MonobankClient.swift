import Foundation

// MARK: - API models (https://api.monobank.ua/docs/)

struct MonoClientInfo: Decodable {
    let clientId: String
    let name: String
    let accounts: [MonoAccount]
    let jars: [MonoJar]?
}

struct MonoAccount: Decodable {
    let id: String
    /// Minor units. For credit cards this includes the credit limit.
    let balance: Int64
    let creditLimit: Int64
    let type: String
    let currencyCode: Int
    let maskedPan: [String]
    let iban: String?
}

struct MonoJar: Decodable {
    let id: String
    let title: String
    let currencyCode: Int
    let balance: Int64
    let goal: Int64?
}

struct MonoStatementItem: Decodable {
    let id: String
    /// Unix time.
    let time: Int
    let description: String
    let mcc: Int
    /// Minor units, in the account's currency.
    let amount: Int64
    let currencyCode: Int
    let comment: String?
    let hold: Bool?
    let counterName: String?
}

struct MonoCurrencyRate: Decodable {
    let currencyCodeA: Int
    let currencyCodeB: Int
    let date: Int
    let rateBuy: Double?
    let rateSell: Double?
    let rateCross: Double?

    var midRate: Double? {
        if let rateCross, rateCross > 0 { return rateCross }
        switch (rateBuy, rateSell) {
        case let (buy?, sell?): return (buy + sell) / 2
        case let (buy?, nil): return buy
        case let (nil, sell?): return sell
        default: return nil
        }
    }
}

struct MonoErrorBody: Decodable {
    let errorDescription: String?
}

enum MonobankError: LocalizedError, Equatable {
    case invalidToken
    case rateLimited
    case http(status: Int, message: String?)
    case decoding(String)

    var errorDescription: String? {
        switch self {
        case .invalidToken: "Monobank не прийняв токен. Згенеруйте новий на api.monobank.ua."
        case .rateLimited: "Monobank дозволяє один запит на хвилину. Спробуйте трохи пізніше."
        case let .http(status, message): "Помилка Monobank \(status)\(message.map { ": \($0)" } ?? "")"
        case let .decoding(details): "Неочікувана відповідь Monobank: \(details)"
        }
    }
}

// MARK: - Client

protocol MonobankAPI: Sendable {
    func clientInfo(token: String) async throws -> MonoClientInfo
    /// Max range is 31 days + 1 hour; returns at most 500 items (newest first).
    func statement(token: String, accountId: String, from: Date, to: Date) async throws -> [MonoStatementItem]
    func currencyRates() async throws -> [MonoCurrencyRate]
}

struct MonobankClient: MonobankAPI {
    static let maxStatementRange: TimeInterval = 31 * 24 * 3600
    static let statementPageSize = 500
    /// Personal endpoints: 1 request per 60 s per token.
    static let personalRequestInterval: TimeInterval = 61

    var baseURL = URL(string: "https://api.monobank.ua")!
    var session: URLSession = .shared

    func clientInfo(token: String) async throws -> MonoClientInfo {
        try await get("/personal/client-info", token: token)
    }

    func statement(token: String, accountId: String, from: Date, to: Date) async throws -> [MonoStatementItem] {
        let path = "/personal/statement/\(accountId)/\(Int(from.timeIntervalSince1970))/\(Int(to.timeIntervalSince1970))"
        return try await get(path, token: token)
    }

    func currencyRates() async throws -> [MonoCurrencyRate] {
        try await get("/bank/currency", token: nil)
    }

    private func get<T: Decodable>(_ path: String, token: String?) async throws -> T {
        var request = URLRequest(url: baseURL.appending(path: path))
        request.timeoutInterval = 30
        if let token { request.setValue(token, forHTTPHeaderField: "X-Token") }

        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        switch status {
        case 200..<300:
            do {
                return try JSONDecoder().decode(T.self, from: data)
            } catch {
                throw MonobankError.decoding(String(describing: error))
            }
        case 401, 403:
            throw MonobankError.invalidToken
        case 429:
            throw MonobankError.rateLimited
        default:
            let message = try? JSONDecoder().decode(MonoErrorBody.self, from: data).errorDescription
            throw MonobankError.http(status: status, message: message)
        }
    }
}
