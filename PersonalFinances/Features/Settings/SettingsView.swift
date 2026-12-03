import SwiftUI
import SwiftData

struct SettingsView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(RatesStore.self) private var rates
    @Environment(MonobankSyncService.self) private var monobank
    @Environment(CategorizationService.self) private var categorizer
    @Environment(AuthService.self) private var auth

    @AppStorage(SettingsKey.baseCurrency) private var baseCurrency = CurrencyCodes.uah
    @AppStorage(SettingsKey.historyDays) private var historyDays = 31
    @AppStorage(SettingsKey.monobankClientName) private var clientName = ""
    @AppStorage(SettingsKey.monthlyReportReminder) private var monthlyReport = false
    @AppStorage(SettingsKey.balanceReminder) private var balanceReminder = true
    @AppStorage("auth.offline") private var offline = false

    @Query(sort: \HeldFund.createdAt) private var heldFunds: [HeldFund]
    @Query private var rules: [MerchantRule]

    @State private var token = ""
    @State private var hasToken = false
    @State private var anthropicKey = ""
    @State private var hasAnthropicKey = false
    @State private var confirmDisconnect = false
    @State private var showingNewFund = false

    var body: some View {
        NavigationStack {
            Form {
                accountSection
                monobankSection
                aiSection

                Section {
                    ForEach(heldFunds) { fund in
                        NavigationLink {
                            HeldFundDetailView(fund: fund)
                        } label: {
                            LabeledContent(fund.ownerName, value: fund.balance.money(fund.currencyCode))
                        }
                    }
                    Button("Додати", systemImage: "plus") { showingNewFund = true }
                } header: {
                    Text("Чужі гроші на моїх рахунках")
                } footer: {
                    Text("Ці гроші не враховуються у вашому загальному балансі, а їх зняття не потрапляє в особисту статистику.")
                }

                Section("Нагадування") {
                    Toggle("Оновити баланси 10-го числа", isOn: $balanceReminder)
                        .onChange(of: balanceReminder) { _, enabled in
                            Task { await NotificationScheduler.setBalanceUpdateReminder(enabled: enabled) }
                        }
                    Toggle("Звіт за місяць 1-го числа", isOn: $monthlyReport)
                        .onChange(of: monthlyReport) { _, enabled in
                            Task { await NotificationScheduler.setMonthlyReport(enabled: enabled) }
                        }
                }

                Section("Загальні") {
                    CurrencyPicker(title: "Показувати суми в", selection: $baseCurrency)
                }

                Section {
                    ForEach(rates.uahRates.keys.sorted(), id: \.self) { code in
                        LabeledContent(code, value: (rates.uahRates[code] ?? 0).formatted(.number.precision(.fractionLength(2))) + " ₴")
                    }
                    Button {
                        Task { await rates.refresh() }
                    } label: {
                        if rates.isRefreshing { ProgressView() } else { Text("Оновити курси") }
                    }
                } header: {
                    Text("Курси валют (Monobank)")
                } footer: {
                    if let error = rates.lastError {
                        Text(error).foregroundStyle(.red)
                    } else if let updated = rates.updatedAt {
                        Text("Оновлено \(updated.formatted(.relative(presentation: .named)))")
                    }
                }
            }
            .navigationTitle("Налаштування")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
            .onAppear {
                hasToken = monobank.hasToken
                hasAnthropicKey = categorizer.hasAPIKey
            }
            .onChange(of: monobank.state) { hasToken = monobank.hasToken }
            .onChange(of: SyncService.shared.secretsRevision) { hasToken = monobank.hasToken }
            .confirmationDialog("Відключити Monobank?", isPresented: $confirmDisconnect, titleVisibility: .visible) {
                Button("Відключити, залишити імпортовані дані") { disconnect(deleteData: false) }
                Button("Відключити й видалити дані Monobank", role: .destructive) { disconnect(deleteData: true) }
            }
            .sheet(isPresented: $showingNewFund) { NewHeldFundView() }
        }
    }

    @ViewBuilder
    private var accountSection: some View {
        Section {
            if let profile = auth.profile {
                LabeledContent(profile.displayName, value: profile.email)
                SyncStatusRow(status: SyncService.shared.status)
                Button("Вийти", role: .destructive) { auth.signOut() }
            } else {
                Text("Ви користуєтесь застосунком без акаунта.").foregroundStyle(.secondary)
                Button("Увійти або створити акаунт") {
                    offline = false
                    dismiss()
                }
            }
        } header: {
            Text("Акаунт")
        } footer: {
            if auth.profile != nil {
                Text("Усі дані, зокрема токен Monobank і ключ Claude, синхронізуються між вашими пристроями через акаунт. Доступ до них маєте лише ви.")
            }
        }
    }

    @ViewBuilder
    private var monobankSection: some View {
        Section {
            if hasToken {
                LabeledContent("Підключено", value: clientName.isEmpty ? "—" : clientName)
                Stepper("Історія: \(historyDays) днів", value: $historyDays, in: 31...93, step: 31)
                Button("Синхронізувати зараз") {
                    Task { await AppServices.shared.refreshAll(includeMonobank: true) }
                }
                .disabled(monobank.isBusy)
                Button("Відключити", role: .destructive) { confirmDisconnect = true }
            } else {
                SecureField("Персональний токен API", text: $token)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Підключити") {
                    Task {
                        await monobank.connect(token: token, context: context, historyDays: historyDays)
                        token = ""
                        await AppServices.shared.refreshAll(includeMonobank: false)
                    }
                }
                .disabled(token.isEmpty || monobank.isBusy)
            }
            MonobankStatusView().font(.footnote)
        } header: {
            Text("Monobank")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                Text("Отримайте токен лише для читання на api.monobank.ua (відскануйте QR-код у застосунку Monobank). Він зберігається тільки на цьому пристрої, у Keychain.")
                Link("Відкрити api.monobank.ua", destination: URL(string: "https://api.monobank.ua/")!)
            }
        }
    }

    @ViewBuilder
    private var aiSection: some View {
        Section {
            if hasAnthropicKey {
                LabeledContent("Ключ Claude", value: "збережено")
                Button("Категоризувати зараз") { Task { await categorizer.run(context: context) } }
                    .disabled(categorizer.isRunning)
                Button("Видалити ключ", role: .destructive) {
                    KeychainStore.delete(.anthropicKey)
                    hasAnthropicKey = false
                }
            } else {
                SecureField("Ключ Anthropic API (sk-ant-…)", text: $anthropicKey)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Зберегти") {
                    KeychainStore.set(anthropicKey.trimmingCharacters(in: .whitespacesAndNewlines), for: .anthropicKey)
                    anthropicKey = ""
                    hasAnthropicKey = true
                    Task { await categorizer.run(context: context) }
                }
                .disabled(anthropicKey.isEmpty)
            }
            if categorizer.isRunning {
                Label("Категоризую…", systemImage: "sparkles")
            }
            if !rules.isEmpty {
                LabeledContent("Запам'ятовані правила", value: "\(rules.count)")
            }
        } header: {
            Text("ШІ-категорії")
        } footer: {
            VStack(alignment: .leading, spacing: 4) {
                if let error = categorizer.lastError { Text(error).foregroundStyle(.red) }
                Text("Claude Haiku визначає категорії нових транзакцій. Надсилаються лише опис, MCC, сума і тип рахунку (особистий/бізнес). Якщо ШІ не впевнений, ви отримаєте сповіщення з питанням.")
                Link("Отримати ключ на console.anthropic.com", destination: URL(string: "https://console.anthropic.com/settings/keys")!)
            }
        }
    }

    private func disconnect(deleteData: Bool) {
        monobank.disconnect(context: context, deleteData: deleteData)
        hasToken = false
    }
}

private struct SyncStatusRow: View {
    let status: SyncService.Status

    var body: some View {
        switch status {
        case .off:
            Label("Синхронізація вимкнена", systemImage: "icloud.slash").foregroundStyle(.secondary)
        case .syncing:
            HStack {
                Label("Синхронізую…", systemImage: "arrow.triangle.2.circlepath.icloud")
                Spacer()
                ProgressView()
            }
        case .upToDate(let date):
            Label("Синхронізовано о \(date.formatted(date: .omitted, time: .shortened))", systemImage: "checkmark.icloud")
                .foregroundStyle(.green)
        case .failed(let message):
            Label(message, systemImage: "exclamationmark.icloud").foregroundStyle(.red).font(.footnote)
        }
    }
}
