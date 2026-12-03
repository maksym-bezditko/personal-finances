import SwiftUI

struct CategoryIcon: View {
    let category: SpendingCategory
    var size: CGFloat = 34

    var body: some View {
        Image(systemName: category.symbol)
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(category.color)
            .frame(width: size, height: size)
            .background(category.color.opacity(0.15), in: Circle())
    }
}

struct AmountText: View {
    let amount: Decimal
    let currencyCode: String
    var showSign = true

    var body: some View {
        Text((showSign && amount > 0 ? "+" : "") + amount.money(currencyCode))
            .monospacedDigit()
            .foregroundStyle(amount > 0 && showSign ? Color.green : Color.primary)
    }
}

struct CurrencyPicker: View {
    let title: String
    @Binding var selection: String

    var body: some View {
        Picker(title, selection: $selection) {
            ForEach(CurrencyCodes.common, id: \.self) { Text($0).tag($0) }
            if !CurrencyCodes.common.contains(selection) {
                Text(selection).tag(selection)
            }
        }
    }
}

struct MonobankStatusView: View {
    @Environment(MonobankSyncService.self) private var monobank

    var body: some View {
        switch monobank.state {
        case .idle:
            EmptyView()
        case let .working(message):
            Label { Text(message) } icon: { ProgressView() }
        case let .waiting(seconds, next):
            Label("Monobank дозволяє 1 запит на хвилину: \(next) через \(seconds) с", systemImage: "hourglass")
                .foregroundStyle(.secondary)
        case let .failed(message):
            Label(message, systemImage: "exclamationmark.triangle").foregroundStyle(.red)
        case let .finished(date):
            Label("Синхронізовано \(date.formatted(.relative(presentation: .named)))", systemImage: "checkmark.circle")
                .foregroundStyle(.secondary)
        }
    }
}
