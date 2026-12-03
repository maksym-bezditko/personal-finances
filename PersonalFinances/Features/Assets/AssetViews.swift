import SwiftUI
import SwiftData

struct AssetRow: View {
    let asset: Asset

    var body: some View {
        HStack {
            Image(systemName: asset.kind.symbol)
                .foregroundStyle(.orange)
                .frame(width: 28)
            VStack(alignment: .leading) {
                Text(asset.name)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(asset.value.money(asset.currencyCode))
                .monospacedDigit()
        }
    }

    private var subtitle: String {
        let updated = "оцінка \(asset.valueUpdatedAt.formatted(.dateTime.day().month(.abbreviated).year()))"
        guard let price = asset.purchasePrice, price > 0 else { return "\(asset.kind.title) · \(updated)" }
        let change = asset.value - price
        let sign = change >= 0 ? "+" : "−"
        return "\(asset.kind.title) · \(sign)\(abs(change).money(asset.currencyCode)) від ціни покупки"
    }
}

/// Add or edit a valuable thing (car, flat, …) and its estimated value.
struct AssetEditorView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @AppStorage(SettingsKey.baseCurrency) private var baseCurrency = CurrencyCodes.uah

    let asset: Asset?

    @State private var name = ""
    @State private var kind = AssetKind.car
    @State private var value: Decimal?
    @State private var currency = CurrencyCodes.uah
    @State private var purchasePrice: Decimal?
    @State private var note = ""
    @State private var confirmingDelete = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Назва (напр. Toyota RAV4)", text: $name)
                    Picker("Тип", selection: $kind) {
                        ForEach(AssetKind.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                    }
                }

                Section {
                    TextField("Скільки коштує зараз", value: $value, format: .number)
                        .keyboardType(.decimalPad)
                    CurrencyPicker(title: "Валюта", selection: $currency)
                    TextField("Ціна покупки (необов'язково)", value: $purchasePrice, format: .number)
                        .keyboardType(.decimalPad)
                } header: {
                    Text("Вартість")
                } footer: {
                    Text("Вкажіть, за скільки реально продали б цю річ зараз. Вартість входить у «Усього в мене», але не в «Доступно зараз». Оновлюйте її разом із балансами 10-го числа.")
                }

                Section("Нотатка") {
                    TextField("Напр. пробіг, рік, де оцінював", text: $note, axis: .vertical)
                }

                if asset != nil {
                    Section {
                        Button("Видалити", role: .destructive) { confirmingDelete = true }
                    }
                }
            }
            .navigationTitle(asset == nil ? "Нове майно" : "Майно")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Зберегти", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || value == nil)
                }
            }
            .confirmationDialog("Видалити «\(name)»?", isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button("Видалити", role: .destructive) {
                    if let asset { context.delete(asset) }
                    try? context.save()
                    dismiss()
                }
            }
            .onAppear(perform: load)
        }
    }

    private func load() {
        guard let asset else {
            currency = baseCurrency
            return
        }
        name = asset.name
        kind = asset.kind
        value = asset.value
        currency = asset.currencyCode
        purchasePrice = asset.purchasePrice
        note = asset.note
    }

    private func save() {
        guard let value else { return }
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        if let asset {
            if asset.value != value || asset.currencyCode != currency { asset.valueUpdatedAt = .now }
            asset.name = trimmed
            asset.kind = kind
            asset.value = value
            asset.currencyCode = currency
            asset.purchasePrice = purchasePrice
            asset.note = note
        } else {
            context.insert(Asset(name: trimmed, kind: kind, value: value, currencyCode: currency,
                                 purchasePrice: purchasePrice, note: note))
        }
        try? context.save()
        dismiss()
    }
}

/// Inline value field for the monthly "update balances" screen.
struct AssetValueField: View {
    @Bindable var asset: Asset

    var body: some View {
        HStack {
            Label(asset.name, systemImage: asset.kind.symbol)
            Spacer()
            TextField("0", value: Binding(
                get: { asset.value },
                set: { newValue in
                    if newValue != asset.value { asset.valueUpdatedAt = .now }
                    asset.value = newValue
                }
            ), format: .number)
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(maxWidth: 140)
            Text(asset.currencyCode).foregroundStyle(.secondary)
        }
    }
}

#Preview {
    AssetEditorView(asset: nil)
        .modelContainer(PreviewData.container)
}
