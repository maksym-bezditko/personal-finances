import SwiftUI
import SwiftData

struct AccountDetailView: View {
    @Bindable var account: Account
    @State private var showingEditor = false

    private var sortedTransactions: [TransactionRecord] {
        account.transactions.sorted { $0.date > $1.date }
    }

    var body: some View {
        List {
            Section {
                LabeledContent("Баланс") {
                    Text(account.balance.money(account.currencyCode)).monospacedDigit().bold()
                }
                LabeledContent("Валюта", value: account.currencyCode)
                if account.group != .jars {
                    Picker("Призначення", selection: $account.role) {
                        ForEach(AccountRole.allCases) { Text($0.title).tag($0) }
                    }
                }
                if account.source == .monobank {
                    if !account.isJar {
                        Toggle("Імпортувати транзакції", isOn: $account.syncTransactions)
                    }
                    if let synced = account.lastSyncedAt {
                        LabeledContent("Остання синхронізація", value: synced.formatted(date: .abbreviated, time: .shortened))
                    }
                }
                Toggle("Не враховувати в сумі", isOn: $account.isArchived)
            } footer: {
                Text("Особиста статистика рахує лише особисті рахунки; бізнес-рахунки (біла картка, ФОП) рахуються окремо.")
            }

            Section("Транзакції") {
                if sortedTransactions.isEmpty {
                    Text("Немає транзакцій").foregroundStyle(.secondary)
                }
                ForEach(sortedTransactions) { tx in
                    NavigationLink(value: tx) { TransactionRow(transaction: tx, showsAccount: false) }
                }
            }
        }
        .navigationTitle(account.name)
        .navigationDestination(for: TransactionRecord.self) { TransactionDetailView(transaction: $0) }
        .toolbar {
            if account.source == .manual {
                Button("Змінити") { showingEditor = true }
            }
        }
        .sheet(isPresented: $showingEditor) { AccountEditorView(account: account) }
    }
}

struct AccountEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let account: Account?

    @State private var name = ""
    @State private var currency = CurrencyCodes.uah
    @State private var balance: Decimal = 0
    @State private var role: AccountRole = .personal

    var body: some View {
        NavigationStack {
            Form {
                TextField("Назва (напр. Готівка, ПриватБанк)", text: $name)
                CurrencyPicker(title: "Валюта", selection: $currency)
                TextField("Поточний баланс", value: $balance, format: .number)
                    .keyboardType(.decimalPad)
                Picker("Призначення", selection: $role) {
                    ForEach(AccountRole.allCases) { Text($0.title).tag($0) }
                }
                if let account {
                    Section {
                        Button("Видалити рахунок", role: .destructive) {
                            context.delete(account)
                            dismiss()
                        }
                    }
                }
            }
            .navigationTitle(account == nil ? "Новий рахунок" : "Редагувати рахунок")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Зберегти", action: save).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard let account else { return }
                name = account.name
                currency = account.currencyCode
                balance = account.balance
                role = account.role
            }
        }
    }

    private func save() {
        if let account {
            account.name = name
            account.currencyCode = currency
            account.balance = balance
            account.role = role
        } else {
            context.insert(Account(name: name, currencyCode: currency, balance: balance, role: role))
        }
        dismiss()
    }
}

// MARK: - Held funds

struct HeldFundDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Bindable var fund: HeldFund
    @Query(sort: \Account.createdAt) private var accounts: [Account]

    @State private var adjustment: Decimal?
    @State private var adjustmentIsDeposit = true
    @State private var confirmDelete = false

    private var entries: [HeldFundEntry] { fund.entries.sorted { $0.date > $1.date } }

    var body: some View {
        Form {
            Section {
                LabeledContent("Зараз тримаю") {
                    Text(fund.balance.money(fund.currencyCode)).bold().monospacedDigit()
                }
                TextField("Чиї гроші", text: $fund.ownerName)
                Picker("Де лежать", selection: $fund.accountExternalId) {
                    Text("Не прив'язано").tag(String?.none)
                    ForEach(accounts.filter { $0.externalId != nil }) { Text($0.name).tag($0.externalId) }
                }
                CurrencyPicker(title: "Валюта", selection: $fund.currencyCode)
            }

            Section {
                TextField("напр. Олена, Олена Б.", text: $fund.recipientKeywords)
                    .autocorrectionDisabled()
            } header: {
                Text("Ім'я в банківських переказах")
            } footer: {
                Text("Коли на особисту картку надходять гроші і та сама сума йде людині з цим іменем (можна кілька через кому), це записується як зняття її грошей. Продаж доларів, з якого прийшли гроші, зменшує баланс, і ніщо з цього не потрапляє в особисту статистику.")
            }

            Section("Ручне коригування") {
                Picker("", selection: $adjustmentIsDeposit) {
                    Text("Поповнення").tag(true)
                    Text("Зняття").tag(false)
                }
                .pickerStyle(.segmented)
                HStack {
                    TextField("Сума", value: $adjustment, format: .number).keyboardType(.decimalPad)
                    Button("Застосувати") { applyAdjustment() }.disabled((adjustment ?? 0) <= 0)
                }
            }

            Section("Історія") {
                if entries.isEmpty { Text("Немає записів").foregroundStyle(.secondary) }
                ForEach(entries) { entry in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(entry.note)
                            Text(entry.date.formatted(date: .abbreviated, time: .shortened)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        AmountText(amount: entry.amount, currencyCode: fund.currencyCode)
                    }
                }
            }

            Section {
                Button("Видалити", role: .destructive) { confirmDelete = true }
            }
        }
        .navigationTitle("Гроші: \(fund.ownerName)")
        .confirmationDialog("Перестати відстежувати гроші (\(fund.ownerName))?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Видалити", role: .destructive) {
                context.delete(fund)
                dismiss()
            }
        }
    }

    private func applyAdjustment() {
        guard let amount = adjustment, amount > 0 else { return }
        let signed = adjustmentIsDeposit ? amount : -amount
        let entry = HeldFundEntry(amount: signed, note: adjustmentIsDeposit ? "Поповнення" : "Зняття")
        entry.fund = fund
        context.insert(entry)
        fund.balance += signed
        adjustment = nil
    }
}

struct NewHeldFundView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Account.createdAt) private var accounts: [Account]

    @State private var owner = ""
    @State private var keywords = ""
    @State private var currency = "USD"
    @State private var balance: Decimal?
    @State private var accountId: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Чиї гроші (напр. Олена)", text: $owner)
                    TextField("Ім'я у виписці (напр. Олена Б.)", text: $keywords).autocorrectionDisabled()
                } footer: {
                    Text("Як ця людина підписана у виписці Monobank, коли ви їй переказуєте гроші. Достатньо частини імені; кілька варіантів пишіть через кому. За цим ім'ям застосунок розпізнає, що ви віддали їй її гроші.")
                }
                CurrencyPicker(title: "Валюта", selection: $currency)
                TextField("Скільки тримаю зараз", value: $balance, format: .number).keyboardType(.decimalPad)
                Picker("Де лежать", selection: $accountId) {
                    Text("Не прив'язано").tag(String?.none)
                    ForEach(accounts.filter { $0.externalId != nil }) { Text($0.name).tag($0.externalId) }
                }
            }
            .navigationTitle("Чужі гроші")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Зберегти") {
                        let fund = HeldFund(ownerName: owner, recipientKeywords: keywords, currencyCode: currency,
                                            balance: balance ?? 0, accountExternalId: accountId)
                        context.insert(fund)
                        let entry = HeldFundEntry(amount: balance ?? 0, note: "Початковий баланс")
                        entry.fund = fund
                        context.insert(entry)
                        dismiss()
                    }
                    .disabled(owner.isEmpty)
                }
            }
        }
    }
}
