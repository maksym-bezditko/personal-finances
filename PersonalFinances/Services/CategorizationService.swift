import Foundation
import Observation
import SwiftData

/// Turns MCC-guessed categories into AI categories. When Claude isn't sure, the transaction is flagged
/// for review and a notification explaining the question is posted (they pile up in Notification Center).
@MainActor
@Observable
final class CategorizationService {
    private(set) var isRunning = false
    private(set) var lastError: String?
    private(set) var lastRun: Date?

    /// Only categorize recent history to keep costs predictable.
    static let lookback: TimeInterval = 93 * 86_400

    var hasAPIKey: Bool {
        _ = SyncService.shared.secretsRevision  // re-evaluate when the key arrives from another device
        return !(KeychainStore.get(.anthropicKey) ?? "").isEmpty
    }

    func run(context: ModelContext) async {
        guard !isRunning else { return }
        isRunning = true
        defer { isRunning = false }

        let mcc = CategoryStatus.mcc.rawValue
        let since = Date().addingTimeInterval(-Self.lookback)
        let descriptor = FetchDescriptor<TransactionRecord>(
            predicate: #Predicate { $0.categoryStatusRaw == mcc && $0.externalId != nil && $0.date >= since },
            sortBy: [SortDescriptor(\.date, order: .reverse)]
        )
        guard let pending = try? context.fetch(descriptor), !pending.isEmpty else { return }

        // 1. Rules learned from earlier answers, and flows that aren't spending at all.
        let rules = (try? context.fetch(FetchDescriptor<MerchantRule>())) ?? []
        let ruleMap = Dictionary(rules.map { ($0.merchantKey, $0.category) }, uniquingKeysWith: { a, _ in a })
        var forAI: [TransactionRecord] = []
        for tx in pending {
            if !tx.flow.countsInStats {
                tx.categoryStatus = .rule
            } else if let category = ruleMap[MerchantRule.key(for: tx.note)] {
                tx.category = category
                tx.categoryStatus = .rule
            } else {
                forAI.append(tx)
            }
        }
        try? context.save()

        // 2. Claude for the rest.
        guard let key = KeychainStore.get(.anthropicKey), !key.isEmpty else {
            lastError = ClaudeCategorizer.Failure.missingKey.errorDescription
            return
        }
        let categorizer = ClaudeCategorizer(apiKey: key)
        var start = 0
        while start < forAI.count {
            let batch = Array(forAI[start..<min(start + ClaudeCategorizer.batchSize, forAI.count)])
            start += ClaudeCategorizer.batchSize
            let inputs = batch.map { tx in
                ClaudeCategorizer.Input(
                    id: tx.key, description: tx.note, counterparty: tx.counterName, mcc: tx.mcc,
                    amount: "\(tx.amount)", currency: tx.currencyCode,
                    account: tx.account?.role == .business ? "business" : "personal"
                )
            }
            do {
                let results = try await categorizer.categorize(inputs)
                let byKey = Dictionary(batch.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
                var questions: [NotificationScheduler.CategoryQuestion] = []
                for result in results {
                    guard let tx = byKey[result.id], let category = SpendingCategory(rawValue: result.category) else { continue }
                    tx.category = category
                    if result.confidence == "low" && !result.question.isEmpty {
                        tx.categoryStatus = .needsReview
                        tx.aiQuestion = result.question
                        tx.aiAlternativesRaw = result.alternatives.joined(separator: ",")
                        questions.append(.init(
                            id: tx.key, merchant: tx.title,
                            amount: tx.amount.money(tx.currencyCode), question: result.question
                        ))
                    } else {
                        tx.categoryStatus = .ai
                    }
                }
                try? context.save()
                for question in questions {
                    await NotificationScheduler.postCategoryQuestion(question)
                }
                lastError = nil
            } catch {
                lastError = error.localizedDescription
                break
            }
        }
        lastRun = .now
    }

    /// Applies the user's answer; optionally remembers it for this merchant.
    func resolve(_ tx: TransactionRecord, category: SpendingCategory, remember: Bool, context: ModelContext) {
        tx.category = category
        tx.categoryStatus = .user
        tx.aiQuestion = nil
        if remember {
            let key = MerchantRule.key(for: tx.note)
            if !key.isEmpty {
                let existing = try? context.fetch(FetchDescriptor<MerchantRule>(predicate: #Predicate { $0.merchantKey == key }))
                if let rule = existing?.first {
                    rule.categoryRaw = category.rawValue
                } else {
                    context.insert(MerchantRule(merchantKey: key, category: category))
                }
                // Apply to other pending transactions from the same merchant.
                let review = CategoryStatus.needsReview.rawValue
                let others = (try? context.fetch(FetchDescriptor<TransactionRecord>(predicate: #Predicate { $0.categoryStatusRaw == review }))) ?? []
                for other in others where MerchantRule.key(for: other.note) == key {
                    other.category = category
                    other.categoryStatus = .rule
                    other.aiQuestion = nil
                }
            }
        }
        try? context.save()
    }
}
