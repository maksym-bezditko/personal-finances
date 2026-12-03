import SwiftUI
import SwiftData
import Charts

struct ReportsView: View {
    @Environment(RatesStore.self) private var rates
    @AppStorage(SettingsKey.baseCurrency) private var baseCurrency = CurrencyCodes.uah
    @AppStorage("reports.scope") private var scopeRaw = StatsScope.personal.rawValue

    @Query(sort: \BalanceSnapshot.month) private var snapshots: [BalanceSnapshot]
    @Query(sort: \TransactionRecord.date, order: .reverse) private var transactions: [TransactionRecord]
    @Query(filter: #Predicate<Account> { !$0.isArchived }, sort: \Account.createdAt) private var accounts: [Account]
    @Query private var heldFunds: [HeldFund]
    @Query private var assets: [Asset]

    @State private var month = Calendar.current.startOfMonth(for: .now)

    private var scope: StatsScope { StatsScope(rawValue: scopeRaw) ?? .personal }
    private var calendar: Calendar { .current }
    private var isCurrentMonth: Bool { month == calendar.startOfMonth(for: .now) }

    private var summary: MonthlySummary {
        ReportCalculator.summarize(transactions.map(\.value), month: month, base: baseCurrency,
                                   converter: rates.converter, scope: scope)
    }

    private var previousSummary: MonthlySummary? {
        guard let previous = calendar.date(byAdding: .month, value: -1, to: month) else { return nil }
        return ReportCalculator.summarize(transactions.map(\.value), month: previous, base: baseCurrency,
                                          converter: rates.converter, scope: scope)
    }

    struct HistoryPoint {
        var month: Date
        /// Money available now.
        var available: Decimal
        var assets: Decimal
        var wealth: Decimal { available + assets }
    }

    /// Snapshot totals converted to the current base currency.
    private var history: [HistoryPoint] {
        snapshots.compactMap { s in
            guard let available = rates.converter.convert(s.total, from: s.baseCurrency, to: baseCurrency),
                  let assets = rates.converter.convert(s.assets, from: s.baseCurrency, to: baseCurrency) else { return nil }
            return HistoryPoint(month: s.month, available: available, assets: assets)
        }
    }

    private var hasAssets: Bool { !assets.isEmpty || history.contains { $0.assets != 0 } }

    private var pointForMonth: HistoryPoint? {
        if isCurrentMonth {
            let live = NetWorthService.total(of: accounts, heldFunds: heldFunds, assets: assets,
                                             in: baseCurrency, converter: rates.converter)
            return HistoryPoint(month: month, available: live.amount, assets: live.assets)
        }
        return history.first { $0.month == month }
    }

    private var previousPoint: HistoryPoint? {
        guard let previous = calendar.date(byAdding: .month, value: -1, to: month) else { return nil }
        return history.first { $0.month == previous }
    }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack {
                        Button { shift(-1) } label: { Image(systemName: "chevron.left") }
                        Spacer()
                        Text(month.formatted(.dateTime.month(.wide).year()).capitalized).font(.headline)
                        Spacer()
                        Button { shift(1) } label: { Image(systemName: "chevron.right") }.disabled(isCurrentMonth)
                    }
                    .buttonStyle(.borderless)
                    Picker("Огляд", selection: $scopeRaw) {
                        ForEach(StatsScope.allCases) { Text($0.title).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                }

                Section(hasAssets ? "Усього в мене" : "Мої гроші на всіх рахунках") {
                    if let point = pointForMonth {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(point.wealth.money(baseCurrency))
                                .font(.system(.title, design: .rounded).bold())
                                .monospacedDigit()
                            if let previousPoint {
                                let change = point.wealth - previousPoint.wealth
                                Text("\(change >= 0 ? "▲" : "▼") \(abs(change).money(baseCurrency)) порівняно з минулим місяцем")
                                    .font(.subheadline)
                                    .foregroundStyle(change >= 0 ? .green : .red)
                            }
                            Text(isCurrentMonth ? "Наживо. Без грошей, які ви тримаєте для інших." : "Знімок на кінець місяця.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        if hasAssets {
                            LabeledContent("Доступно зараз") {
                                Text(point.available.money(baseCurrency)).monospacedDigit()
                            }
                            LabeledContent("У майні") {
                                Text(point.assets.money(baseCurrency)).monospacedDigit().foregroundStyle(.orange)
                            }
                        }
                    } else {
                        Text("Немає знімка за цей місяць. Підсумок записується щоразу, коли ви відкриваєте застосунок.")
                            .foregroundStyle(.secondary)
                    }
                }

                if history.count > 1 {
                    Section("Динаміка") {
                        Chart {
                            ForEach(history, id: \.month) { point in
                                if hasAssets {
                                    LineMark(x: .value("Місяць", point.month, unit: .month), y: .value("Сума", point.wealth.doubleValue))
                                        .foregroundStyle(by: .value("Ряд", "Усього"))
                                    PointMark(x: .value("Місяць", point.month, unit: .month), y: .value("Сума", point.wealth.doubleValue))
                                        .foregroundStyle(by: .value("Ряд", "Усього"))
                                        .symbolSize(point.month == month ? 80 : 30)
                                }
                                LineMark(x: .value("Місяць", point.month, unit: .month), y: .value("Сума", point.available.doubleValue))
                                    .foregroundStyle(by: .value("Ряд", "Доступно"))
                                PointMark(x: .value("Місяць", point.month, unit: .month), y: .value("Сума", point.available.doubleValue))
                                    .foregroundStyle(by: .value("Ряд", "Доступно"))
                                    .symbolSize(point.month == month ? 80 : 30)
                            }
                        }
                        .chartForegroundStyleScale(["Доступно": Color.accentColor, "Усього": Color.orange])
                        .chartLegend(hasAssets ? .visible : .hidden)
                        .chartXAxis { AxisMarks(values: .stride(by: .month)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated)) } }
                        .frame(height: 180)
                    }
                }

                Section("Рух коштів · \(scope.title.lowercased())") {
                    LabeledContent("Доходи") { Text(summary.income.money(baseCurrency)).foregroundStyle(.green).monospacedDigit() }
                    LabeledContent("Витрати") { Text(summary.expenses.money(baseCurrency)).foregroundStyle(.red).monospacedDigit() }
                    LabeledContent("Різниця") { Text(summary.net.money(baseCurrency)).bold().monospacedDigit() }
                    if let previous = previousSummary, previous.expenses > 0 {
                        let change = (summary.expenses - previous.expenses) / previous.expenses
                        Text("Витрати \(change >= 0 ? "більші" : "менші") на \(abs(change).doubleValue.formatted(.percent.precision(.fractionLength(0)))) ніж минулого місяця")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if summary.unconvertedCount > 0 {
                        Text("Пропущено транзакцій без курсу валют: \(summary.unconvertedCount).")
                            .font(.caption).foregroundStyle(.orange)
                    }
                }

                if !summary.byCategory.isEmpty {
                    Section("Витрати за категоріями") {
                        Chart(summary.byCategory, id: \.category) { item in
                            SectorMark(angle: .value("Сума", item.amount.doubleValue), innerRadius: .ratio(0.6), angularInset: 1.5)
                                .foregroundStyle(item.category.color)
                                .cornerRadius(3)
                        }
                        .frame(height: 200)
                        .padding(.vertical, 8)

                        ForEach(summary.byCategory, id: \.category) { item in
                            NavigationLink {
                                CategoryTransactionsView(category: item.category, month: month, scope: scope)
                            } label: {
                                HStack {
                                    CategoryIcon(category: item.category, size: 28)
                                    Text(item.category.title)
                                    Spacer()
                                    VStack(alignment: .trailing) {
                                        Text(item.amount.money(baseCurrency)).monospacedDigit()
                                        Text(percent(item.amount)).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Звіт за місяць")
        }
    }

    private func shift(_ months: Int) {
        if let next = calendar.date(byAdding: .month, value: months, to: month) {
            month = calendar.startOfMonth(for: next)
        }
    }

    private func percent(_ amount: Decimal) -> String {
        guard summary.expenses > 0 else { return "" }
        return (amount / summary.expenses).doubleValue.formatted(.percent.precision(.fractionLength(0)))
    }
}

/// All transactions of one category in one month.
struct CategoryTransactionsView: View {
    let category: SpendingCategory
    let month: Date
    let scope: StatsScope

    @Query(sort: \TransactionRecord.date, order: .reverse) private var transactions: [TransactionRecord]

    private var items: [TransactionRecord] {
        let interval = Calendar.current.monthInterval(containing: month)
        return transactions.filter {
            $0.category == category && $0.amount < 0 && $0.date >= interval.start && $0.date < interval.end && scope.includes($0.value)
        }
    }

    var body: some View {
        List(items) { tx in
            NavigationLink { TransactionDetailView(transaction: tx) } label: { TransactionRow(transaction: tx) }
        }
        .overlay {
            if items.isEmpty { ContentUnavailableView("Немає транзакцій", systemImage: "tray") }
        }
        .navigationTitle(category.title)
    }
}

#Preview {
    ReportsView()
        .environment(RatesStore())
        .modelContainer(PreviewData.container)
}
