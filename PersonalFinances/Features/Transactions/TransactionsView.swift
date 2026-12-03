import SwiftUI
import SwiftData

struct TransactionsView: View {
    @Environment(\.modelContext) private var context
    @Environment(CategorizationService.self) private var categorizer
    @Query(sort: \TransactionRecord.date, order: .reverse) private var transactions: [TransactionRecord]

    @State private var search = ""
    @State private var category: SpendingCategory?
    @AppStorage("spending.scope") private var scopeRaw = StatsScope.personal.rawValue
    @AppStorage("spending.showExcluded") private var showExcluded = false
    @State private var showingEditor = false
    @State private var showingReview = false
    @State private var splitting: TransactionRecord?
    @State private var recategorizing: TransactionRecord?

    private var scope: StatsScope { StatsScope(rawValue: scopeRaw) ?? .personal }

    private var needsReview: [TransactionRecord] { transactions.filter { $0.categoryStatus == .needsReview } }

    private var filtered: [TransactionRecord] {
        transactions.filter { tx in
            let role = tx.account?.role ?? .personal
            let inScope: Bool = switch scope {
            case .personal: role != .business
            case .business: role == .business
            case .all: true
            }
            return inScope
                && (showExcluded || tx.flow.countsInStats)
                && (category == nil || tx.category == category)
                && (search.isEmpty || tx.note.localizedCaseInsensitiveContains(search)
                    || (tx.counterName ?? "").localizedCaseInsensitiveContains(search)
                    || tx.category.title.localizedCaseInsensitiveContains(search))
        }
    }

    private var days: [(day: Date, items: [TransactionRecord])] {
        Dictionary(grouping: filtered) { Calendar.current.startOfDay(for: $0.date) }
            .map { (day: $0.key, items: $0.value) }
            .sorted { $0.day > $1.day }
    }

    var body: some View {
        NavigationStack {
            List {
                Picker("Огляд", selection: $scopeRaw) {
                    ForEach(StatsScope.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.segmented)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())

                if !needsReview.isEmpty {
                    Section {
                        Button { showingReview = true } label: {
                            Label {
                                VStack(alignment: .leading) {
                                    Text("Потрібна категорія: \(needsReview.count)").foregroundStyle(.primary)
                                    Text("ШІ не був упевнений. Коротка відповідь навчить його.").font(.caption).foregroundStyle(.secondary)
                                }
                            } icon: {
                                Image(systemName: "sparkles").foregroundStyle(.orange)
                            }
                        }
                    }
                }

                if transactions.isEmpty {
                    ContentUnavailableView("Немає транзакцій", systemImage: "tray",
                                           description: Text("Додайте вручну через + або синхронізуйте Monobank на вкладці «Огляд»."))
                }

                ForEach(days, id: \.day) { group in
                    Section {
                        ForEach(group.items) { tx in
                            NavigationLink(value: tx) { TransactionRow(transaction: tx) }
                                .swipeActions(edge: .leading, allowsFullSwipe: true) {
                                    if tx.amount < 0 {
                                        Button("Розділити", systemImage: "person.2") { splitting = tx }.tint(.indigo)
                                    }
                                    Button("Категорія", systemImage: "tag") { recategorizing = tx }.tint(.orange)
                                }
                                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                                    if !tx.isImported {
                                        Button("Видалити", systemImage: "trash", role: .destructive) { delete(tx) }
                                    }
                                    Button(tx.flow.countsInStats ? "Виключити" : "Врахувати",
                                           systemImage: tx.flow.countsInStats ? "eye.slash" : "eye") {
                                        toggleExcluded(tx)
                                    }
                                    .tint(.gray)
                                }
                        }
                    } header: {
                        DayHeader(day: group.day, items: group.items)
                    }
                }
            }
            .searchable(text: $search, prompt: "Пошук")
            .navigationTitle("Витрати")
            .navigationDestination(for: TransactionRecord.self) { TransactionDetailView(transaction: $0) }
            .refreshable { await categorizer.run(context: context) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        Picker("Категорія", selection: $category) {
                            Text("Усі категорії").tag(SpendingCategory?.none)
                            ForEach(SpendingCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag(Optional($0)) }
                        }
                        Toggle("Показувати перекази й чужі гроші", isOn: $showExcluded)
                    } label: {
                        Image(systemName: category == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingEditor = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showingEditor) { TransactionEditorView() }
            .sheet(isPresented: $showingReview) { ReviewCategoriesView() }
            .sheet(item: $splitting) { SplitTransactionView(transaction: $0) }
            .sheet(item: $recategorizing) { CategoryPickerSheet(transaction: $0) }
        }
    }

    private func toggleExcluded(_ tx: TransactionRecord) {
        tx.flow = tx.flow.countsInStats ? .internalTransfer : .regular
        tx.flowLocked = true
    }

    private func delete(_ tx: TransactionRecord) {
        // Manual accounts track their balance from manual transactions.
        if let account = tx.account, account.source == .manual {
            account.balance -= tx.amount
        }
        context.delete(tx)
    }
}

private struct DayHeader: View {
    let day: Date
    let items: [TransactionRecord]

    var body: some View {
        HStack {
            Text(day.formatted(.dateTime.weekday(.wide).day().month()))
            Spacer()
            let spent = items.filter { $0.amount < 0 && $0.flow.countsInStats && $0.currencyCode == CurrencyCodes.uah }
                .reduce(Decimal(0)) { $0 - $1.amount }
            if spent > 0 { Text("−" + spent.money(CurrencyCodes.uah)).monospacedDigit() }
        }
    }
}

struct TransactionRow: View {
    let transaction: TransactionRecord
    var showsAccount = true

    var body: some View {
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                CategoryIcon(category: transaction.category)
                if transaction.categoryStatus == .needsReview {
                    Image(systemName: "questionmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.white, .orange)
                        .offset(x: 4, y: 4)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(transaction.title).lineLimit(1)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            AmountText(amount: transaction.amount, currencyCode: transaction.currencyCode)
                .opacity(transaction.flow.countsInStats ? 1 : 0.45)
        }
    }

    private var subtitle: String {
        var parts = [transaction.flow == .regular ? transaction.category.title : transaction.flow.title]
        if showsAccount, let account = transaction.account { parts.append(account.name) }
        if transaction.categoryStatus == .ai || transaction.categoryStatus == .rule { parts.append("✦") }
        return parts.joined(separator: " · ")
    }
}

/// Full-screen details: category, flow (how it counts in statistics), split.
struct TransactionDetailView: View {
    @Environment(\.modelContext) private var context
    @Environment(CategorizationService.self) private var categorizer
    @Bindable var transaction: TransactionRecord
    @Query(sort: \HeldFund.createdAt) private var funds: [HeldFund]
    @State private var splitting = false

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    AmountText(amount: transaction.amount, currencyCode: transaction.currencyCode)
                        .font(.system(.largeTitle, design: .rounded).bold())
                    Text(transaction.title).font(.headline)
                    if let counter = transaction.counterName, !counter.isEmpty, counter != transaction.note {
                        Text(counter).foregroundStyle(.secondary)
                    }
                    Text(transaction.date.formatted(date: .complete, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                if let account = transaction.account {
                    LabeledContent("Рахунок", value: "\(account.name) (\(account.role.title))")
                }
                if let mcc = transaction.mcc { LabeledContent("MCC", value: String(mcc)) }
            }

            if transaction.categoryStatus == .needsReview, let question = transaction.aiQuestion {
                Section("Питання від ШІ") {
                    Label(question, systemImage: "sparkles")
                    CategoryChoices(transaction: transaction)
                }
            }

            Section {
                Picker("Категорія", selection: Binding(
                    get: { transaction.category },
                    set: { categorizer.resolve(transaction, category: $0, remember: false, context: context) }
                )) {
                    ForEach(SpendingCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                if transaction.isImported && !transaction.note.isEmpty {
                    Button("Завжди «\(transaction.category.title)» для «\(transaction.note)»") {
                        categorizer.resolve(transaction, category: transaction.category, remember: true, context: context)
                    }
                    .font(.footnote)
                }
            } header: {
                Text("Категорія")
            } footer: {
                Text(categoryFooter)
            }

            Section {
                Picker("Як рахувати", selection: Binding(
                    get: { transaction.flow },
                    set: {
                        transaction.flow = $0
                        transaction.flowLocked = true
                    }
                )) {
                    ForEach(TransactionFlow.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                if transaction.flow == .heldFund, !funds.isEmpty {
                    Picker("Чиї гроші", selection: $transaction.heldFundId) {
                        Text("—").tag(UUID?.none)
                        ForEach(funds) { Text($0.ownerName).tag(Optional($0.id)) }
                    }
                }
            } header: {
                Text("Статистика")
            } footer: {
                Text(transaction.flow.countsInStats
                     ? "Враховується в \(transaction.account?.role == .business ? "бізнес" : "особистій") статистиці."
                     : "Не враховується в статистиці. Автоматично визначається для переказів між вашими рахунками, обміну валюти, зарплати з ФОП і чужих грошей; тут можна змінити вручну.")
            }

            if transaction.amount < 0 {
                Section {
                    Button("Розділити з другом", systemImage: "person.2") { splitting = true }
                }
            }
        }
        .navigationTitle("Транзакція")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $splitting) { SplitTransactionView(transaction: transaction) }
    }

    private var categoryFooter: String {
        switch transaction.categoryStatus {
        case .mcc: "Визначено за кодом продавця (MCC); ШІ уточнить."
        case .ai: "Визначено ШІ."
        case .needsReview: "ШІ потрібна ваша допомога."
        case .rule: "За правилом, якого ви навчили раніше."
        case .user: "Встановлено вами."
        }
    }
}

/// Buttons with the AI's suggested categories.
struct CategoryChoices: View {
    @Environment(\.modelContext) private var context
    @Environment(CategorizationService.self) private var categorizer
    let transaction: TransactionRecord
    @State private var remember = true

    private var options: [SpendingCategory] {
        let suggested = transaction.aiAlternatives
        return suggested.isEmpty ? [transaction.category] : suggested
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            FlowLayout(spacing: 8) {
                ForEach(options) { category in
                    Button {
                        choose(category)
                    } label: {
                        Label(category.title, systemImage: category.symbol)
                            .font(.subheadline)
                            .padding(.horizontal, 10)
                            .padding(.vertical, 6)
                            .background(category.color.opacity(0.15), in: Capsule())
                            .foregroundStyle(category.color)
                    }
                    .buttonStyle(.plain)
                }
                Menu {
                    ForEach(SpendingCategory.allCases.filter { !options.contains($0) }) { category in
                        Button(category.title, systemImage: category.symbol) { choose(category) }
                    }
                } label: {
                    Label("Інша категорія…", systemImage: "ellipsis.circle")
                        .font(.subheadline)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(Color.secondary.opacity(0.12), in: Capsule())
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
            }
            Toggle("Запам'ятати для цього продавця", isOn: $remember).font(.footnote)
        }
    }

    private func choose(_ category: SpendingCategory) {
        categorizer.resolve(transaction, category: category, remember: remember, context: context)
    }
}

struct CategoryPickerSheet: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(CategorizationService.self) private var categorizer
    let transaction: TransactionRecord
    @State private var remember = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Toggle("Запам'ятати для «\(transaction.title)»", isOn: $remember)
                }
                ForEach(SpendingCategory.allCases) { category in
                    Button {
                        categorizer.resolve(transaction, category: category, remember: remember, context: context)
                        dismiss()
                    } label: {
                        HStack {
                            CategoryIcon(category: category, size: 28)
                            Text(category.title).foregroundStyle(.primary)
                            Spacer()
                            if category == transaction.category { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            .navigationTitle(transaction.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Скасувати") { dismiss() } }
        }
        .presentationDetents([.medium, .large])
    }
}

/// Queue of transactions the AI wasn't sure about.
struct ReviewCategoriesView: View {
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<TransactionRecord> { $0.categoryStatusRaw == "needsReview" },
           sort: \TransactionRecord.date, order: .reverse)
    private var items: [TransactionRecord]

    var body: some View {
        NavigationStack {
            List {
                if items.isEmpty {
                    ContentUnavailableView("Усе розібрано", systemImage: "checkmark.seal",
                                           description: Text("Кожна транзакція має категорію."))
                }
                ForEach(items) { tx in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(tx.title).font(.headline).lineLimit(1)
                            Spacer()
                            AmountText(amount: tx.amount, currencyCode: tx.currencyCode)
                        }
                        Text("\(tx.date.formatted(date: .abbreviated, time: .shortened)) · \(tx.account?.name ?? "")")
                            .font(.caption).foregroundStyle(.secondary)
                        if let question = tx.aiQuestion {
                            Label(question, systemImage: "sparkles").font(.subheadline)
                        }
                        CategoryChoices(transaction: tx)
                    }
                    .padding(.vertical, 4)
                }
            }
            .navigationTitle("Допоможіть ШІ")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
        }
    }
}

struct TransactionEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: #Predicate<Account> { !$0.isArchived }, sort: \Account.createdAt) private var accounts: [Account]

    @State private var amount: Decimal?
    @State private var isExpense = true
    @State private var category: SpendingCategory = .groceries
    @State private var account: Account?
    @State private var currency = CurrencyCodes.uah
    @State private var date = Date.now
    @State private var note = ""

    var body: some View {
        NavigationStack {
            Form {
                Picker("Тип", selection: $isExpense) {
                    Text("Витрата").tag(true)
                    Text("Дохід").tag(false)
                }
                .pickerStyle(.segmented)

                TextField("Сума", value: $amount, format: .number)
                    .keyboardType(.decimalPad)
                    .font(.title2)

                Picker("Рахунок", selection: $account) {
                    Text("Без рахунку").tag(Account?.none)
                    ForEach(accounts) { Text($0.name).tag(Optional($0)) }
                }
                if account == nil {
                    CurrencyPicker(title: "Валюта", selection: $currency)
                }
                Picker("Категорія", selection: $category) {
                    ForEach(SpendingCategory.allCases) { Label($0.title, systemImage: $0.symbol).tag($0) }
                }
                DatePicker("Дата", selection: $date)
                TextField("Нотатка", text: $note)
            }
            .navigationTitle("Нова транзакція")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: isExpense) { _, expense in
                if !expense { category = .income } else if category == .income { category = .other }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Зберегти", action: save).disabled((amount ?? 0) <= 0)
                }
            }
        }
    }

    private func save() {
        guard let amount, amount > 0 else { return }
        let signed = isExpense ? -amount : amount
        let tx = TransactionRecord(amount: signed, currencyCode: account?.currencyCode ?? currency,
                                   date: date, note: note, category: category, account: account)
        context.insert(tx)
        if let account, account.source == .manual {
            account.balance += signed
        }
        dismiss()
    }
}

/// Simple wrapping layout for chips.
struct FlowLayout: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > width, x > 0 {
                x = 0
                y += rowHeight + spacing
                rowHeight = 0
            }
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
        return CGSize(width: width == .infinity ? x : width, height: y + rowHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x + size.width > bounds.maxX, x > bounds.minX {
                x = bounds.minX
                y += rowHeight + spacing
                rowHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            rowHeight = max(rowHeight, size.height)
        }
    }
}
