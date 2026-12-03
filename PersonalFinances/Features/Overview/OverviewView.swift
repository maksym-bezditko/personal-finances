import SwiftUI
import SwiftData

struct OverviewView: View {
    @Environment(\.modelContext) private var context
    @Environment(RatesStore.self) private var rates
    @Environment(MonobankSyncService.self) private var monobank
    @AppStorage(SettingsKey.baseCurrency) private var baseCurrency = CurrencyCodes.uah

    @Query(filter: #Predicate<Account> { !$0.isArchived }, sort: \Account.createdAt)
    private var accounts: [Account]
    @Query(sort: \TransactionRecord.date, order: .reverse)
    private var transactions: [TransactionRecord]
    @Query(sort: \HeldFund.createdAt) private var heldFunds: [HeldFund]
    @Query(sort: \Asset.createdAt) private var assets: [Asset]

    @State private var showingSettings = false
    @State private var showingNewAccount = false
    @State private var showingNewAsset = false
    @State private var editingAsset: Asset?
    @State private var showingUpdateBalances = false
    @AppStorage("overview.showEmptyJars") private var showEmptyJars = false

    private var total: NetWorthService.Total {
        NetWorthService.total(of: accounts, heldFunds: heldFunds, assets: assets, in: baseCurrency, converter: rates.converter)
    }

    private var thisMonth: MonthlySummary {
        ReportCalculator.summarize(transactions.map(\.value), month: .now, base: baseCurrency,
                                   converter: rates.converter, scope: .personal)
    }

    /// Accounts with money on them; empty ones are tucked away in `emptySection`.
    private func accounts(in group: AccountGroup) -> [Account] {
        accounts.filter { $0.group == group && $0.balance != 0 }
    }

    private var emptyAccounts: [Account] { accounts.filter { $0.balance == 0 } }

    var body: some View {
        NavigationStack {
            List {
                totalSection

                if monobank.state != .idle {
                    Section { MonobankStatusView().font(.footnote) }
                }

                if accounts.isEmpty {
                    Section {
                        ContentUnavailableView {
                            Label("Ще немає рахунків", systemImage: "wallet.pass")
                        } description: {
                            Text("Підключіть Monobank у Налаштуваннях або додайте рахунок вручну (готівка, інші банки).")
                        }
                    }
                }

                cardsSection
                fopSection
                jarsSection
                otherSection
                assetsSection
                emptySection

                if !transactions.isEmpty {
                    Section("Останні") {
                        ForEach(transactions.prefix(5)) { tx in
                            NavigationLink(value: tx) { TransactionRow(transaction: tx) }
                        }
                    }
                }
            }
            .navigationTitle("Фінанси")
            .navigationDestination(for: Account.self) { AccountDetailView(account: $0) }
            .navigationDestination(for: TransactionRecord.self) { TransactionDetailView(transaction: $0) }
            .navigationDestination(for: HeldFund.self) { HeldFundDetailView(fund: $0) }
            .refreshable {
                await rates.refresh()
                await AppServices.shared.refreshAll(includeMonobank: true)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingSettings = true } label: { Image(systemName: "gearshape") }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    Button { showingUpdateBalances = true } label: { Image(systemName: "arrow.triangle.2.circlepath") }
                    Menu {
                        Button("Рахунок або готівка", systemImage: "wallet.pass") { showingNewAccount = true }
                        Button("Майно (авто, квартира…)", systemImage: "car.fill") { showingNewAsset = true }
                    } label: {
                        Image(systemName: "plus")
                    }
                }
            }
            .sheet(isPresented: $showingSettings) { SettingsView() }
            .sheet(isPresented: $showingNewAccount) { AccountEditorView(account: nil) }
            .sheet(isPresented: $showingNewAsset) { AssetEditorView(asset: nil) }
            .sheet(item: $editingAsset) { AssetEditorView(asset: $0) }
            .sheet(isPresented: $showingUpdateBalances) { UpdateBalancesView() }
        }
    }

    // MARK: Sections

    private var totalSection: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(assets.isEmpty ? "Мої гроші на всіх рахунках" : "Усього в мене")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                Text(total.wealth.money(baseCurrency))
                    .font(.system(size: 34, weight: .bold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                if !assets.isEmpty {
                    WealthBar(available: total.amount, assets: total.assets)
                        .padding(.vertical, 2)
                    HStack {
                        stat("Доступно зараз", total.amount, color: .accentColor)
                        Spacer()
                        stat("У майні", total.assets, color: .orange)
                    }
                }
                if total.held > 0 {
                    Text("Без \(total.held.money(baseCurrency)), які ви тримаєте для інших")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !total.missingCurrencies.isEmpty {
                    Text("Ще немає курсу для \(total.missingCurrencies.sorted().joined(separator: ", "))")
                        .font(.caption)
                        .foregroundStyle(.orange)
                }
                HStack {
                    stat("Особисті витрати", thisMonth.expenses, color: .red)
                    Spacer()
                    stat("Особисті доходи", thisMonth.income, color: .green)
                }
                .padding(.top, 8)
            }
            .padding(.vertical, 6)
        }
    }

    @ViewBuilder
    private var cardsSection: some View {
        let cards = accounts(in: .cards)
        if !cards.isEmpty {
            Section {
                subsection("Особисті витрати", cards.filter { $0.role == .personal })
                subsection("Бізнес", cards.filter { $0.role == .business })
                subsection("Заощадження", cards.filter { $0.role == .savings })
            } header: {
                SectionHeader(title: "Картки", total: sum(cards))
            }
        }
    }

    @ViewBuilder
    private var fopSection: some View {
        let fop = accounts(in: .fop)
        if !fop.isEmpty {
            Section {
                ForEach(fop) { account in
                    NavigationLink(value: account) { AccountRow(account: account) }
                    ForEach(heldFunds.filter { $0.accountExternalId == account.externalId && account.externalId != nil }) { fund in
                        NavigationLink(value: fund) { HeldFundRow(fund: fund, account: account) }
                    }
                }
            } header: {
                SectionHeader(title: "Рахунки ФОП", total: sum(fop))
            }
        }
    }

    @ViewBuilder
    private var jarsSection: some View {
        let jars = accounts(in: .jars)
        if !jars.isEmpty {
            Section {
                ForEach(jars) { account in
                    NavigationLink(value: account) { AccountRow(account: account) }
                }
            } header: {
                SectionHeader(title: "Банки", total: sum(jars))
            }
        }
    }

    @ViewBuilder
    private var emptySection: some View {
        let empty = emptyAccounts
        if !empty.isEmpty {
            Section {
                DisclosureGroup(isExpanded: $showEmptyJars) {
                    ForEach(empty) { account in
                        NavigationLink(value: account) { AccountRow(account: account) }
                    }
                } label: {
                    Text("Рахунки з нульовим балансом (\(empty.count))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }

    @ViewBuilder
    private var otherSection: some View {
        let other = accounts(in: .other)
        let orphanFunds = heldFunds.filter { fund in !accounts.contains { $0.externalId != nil && $0.externalId == fund.accountExternalId } }
        if !other.isEmpty || !orphanFunds.isEmpty {
            Section {
                ForEach(other) { account in
                    NavigationLink(value: account) { AccountRow(account: account) }
                }
                ForEach(orphanFunds) { fund in
                    NavigationLink(value: fund) { HeldFundRow(fund: fund, account: nil) }
                }
            } header: {
                SectionHeader(title: "Інші банки й готівка", total: sum(other))
            }
        }
    }

    @ViewBuilder
    private var assetsSection: some View {
        Section {
            ForEach(assets) { asset in
                Button { editingAsset = asset } label: { AssetRow(asset: asset) }
                    .tint(.primary)
                    .swipeActions {
                        Button("Видалити", systemImage: "trash", role: .destructive) {
                            context.delete(asset)
                            try? context.save()
                        }
                    }
            }
            Button("Додати майно", systemImage: "plus") { showingNewAsset = true }
        } header: {
            SectionHeader(title: "Майно", total: assets.isEmpty ? nil : total.assets.money(baseCurrency))
        } footer: {
            if assets.isEmpty {
                Text("Авто, квартира, техніка: їхня вартість додається до «Усього в мене», але не до доступних грошей.")
            }
        }
    }

    @ViewBuilder
    private func subsection(_ title: String, _ items: [Account]) -> some View {
        if !items.isEmpty {
            Text(title.uppercased())
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden, edges: .bottom)
                .padding(.top, 4)
            ForEach(items) { account in
                NavigationLink(value: account) { AccountRow(account: account) }
            }
        }
    }

    private func sum(_ items: [Account]) -> String? {
        let total = NetWorthService.total(of: items, in: baseCurrency, converter: rates.converter)
        return total.missingCurrencies.isEmpty ? total.amount.money(baseCurrency) : nil
    }

    private func stat(_ title: String, _ value: Decimal, color: Color) -> some View {
        VStack(alignment: .leading) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(value.money(baseCurrency)).font(.headline).monospacedDigit().foregroundStyle(color)
        }
    }
}

/// Proportion of money available now vs. tied up in property.
private struct WealthBar: View {
    let available: Decimal
    let assets: Decimal

    var body: some View {
        let a = max(available.doubleValue, 0)
        let b = max(assets.doubleValue, 0)
        let share = a + b > 0 ? a / (a + b) : 1
        GeometryReader { proxy in
            HStack(spacing: 2) {
                Capsule().fill(Color.accentColor).frame(width: max(proxy.size.width * share - 1, 0))
                Capsule().fill(Color.orange)
            }
        }
        .frame(height: 8)
        .accessibilityElement()
        .accessibilityLabel("Доступно \(Int((share * 100).rounded())) відсотків")
    }
}

private struct SectionHeader: View {
    let title: String
    let total: String?

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            if let total { Text(total).monospacedDigit() }
        }
    }
}

struct AccountRow: View {
    let account: Account

    var body: some View {
        HStack {
            Image(systemName: account.symbol)
                .foregroundStyle(account.role == .business ? Color.blue : Color.accentColor)
                .frame(width: 28)
            VStack(alignment: .leading) {
                Text(account.name)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text(account.balance.money(account.currencyCode))
                .monospacedDigit()
                .foregroundStyle(account.balance < 0 ? .red : (account.balance == 0 ? .secondary : .primary))
        }
    }

    private var subtitle: String {
        let source = account.source == .monobank ? "Monobank" : "Вручну"
        return account.group == .jars ? source : "\(source) · \(account.role.title)"
    }
}

struct HeldFundRow: View {
    let fund: HeldFund
    let account: Account?

    var body: some View {
        HStack {
            Image(systemName: "person.crop.circle.badge.clock")
                .foregroundStyle(.pink)
                .frame(width: 28)
            VStack(alignment: .leading) {
                Text("Гроші: \(fund.ownerName)")
                if let account, account.currencyCode == fund.currencyCode {
                    Text("Ваші на цьому рахунку: \((account.balance - fund.balance).money(account.currencyCode))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else {
                    Text("Ви тримаєте для: \(fund.ownerName)").font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Text("−" + fund.balance.money(fund.currencyCode))
                .monospacedDigit()
                .foregroundStyle(.pink)
        }
    }
}

/// Monthly (10th) check-in: sync Monobank and type in balances of manual accounts.
struct UpdateBalancesView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(MonobankSyncService.self) private var monobank
    @Query(filter: #Predicate<Account> { !$0.isArchived }, sort: \Account.createdAt) private var accounts: [Account]
    @Query(sort: \Asset.createdAt) private var assets: [Asset]

    @State private var showingNewAccount = false
    @State private var showingNewAsset = false

    private var manual: [Account] { accounts.filter { $0.source == .manual } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Button {
                        Task { await AppServices.shared.refreshAll(includeMonobank: true) }
                    } label: {
                        Label("Синхронізувати Monobank", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(!monobank.hasToken || monobank.isBusy)
                    MonobankStatusView().font(.footnote)
                } header: {
                    Text("Monobank")
                } footer: {
                    Text(monobank.hasToken ? "Баланси й транзакції імпортуються автоматично." : "Підключіть Monobank у Налаштуваннях.")
                }

                Section {
                    if manual.isEmpty {
                        Text("Немає рахунків, доданих вручну. Додайте інші банки чи готівку, щоб вони враховувались у загальній сумі.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(manual) { account in
                        BalanceField(account: account)
                    }
                    Button("Додати рахунок", systemImage: "plus") { showingNewAccount = true }
                } header: {
                    Text("Інші банки й готівка")
                }

                Section {
                    ForEach(assets) { asset in
                        AssetValueField(asset: asset)
                    }
                    Button("Додати майно", systemImage: "plus") { showingNewAsset = true }
                } header: {
                    Text("Майно: скільки коштує зараз")
                } footer: {
                    Text("Нагадування приходить 10-го числа щомісяця.")
                }
            }
            .navigationTitle("Оновити баланси")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
            .sheet(isPresented: $showingNewAccount) { AccountEditorView(account: nil) }
            .sheet(isPresented: $showingNewAsset) { AssetEditorView(asset: nil) }
        }
    }
}

private struct BalanceField: View {
    @Bindable var account: Account

    var body: some View {
        HStack {
            Text(account.name)
            Spacer()
            TextField("0", value: $account.balance, format: .number)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .frame(maxWidth: 140)
            Text(account.currencyCode).foregroundStyle(.secondary)
        }
    }
}

#Preview {
    OverviewView()
        .environment(RatesStore())
        .environment(MonobankSyncService())
        .modelContainer(PreviewData.container)
}
