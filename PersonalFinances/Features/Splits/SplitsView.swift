import SwiftUI
import SwiftData

struct SplitsView: View {
    @Environment(\.modelContext) private var context
    @Environment(FriendsService.self) private var friends
    @Environment(AuthService.self) private var auth
    @Query(sort: \BillSplit.date, order: .reverse) private var bills: [BillSplit]
    @State private var showingNew = false
    @State private var showingFriends = false

    private var balances: [SplitCalculator.PersonBalance] { SplitCalculator.balances(for: bills) }

    /// Splits other people created where I'm the one paying back.
    private var owedByMe: [FriendsService.SharedSplit] {
        guard let uid = auth.profile?.uid else { return [] }
        return friends.splits.filter { $0.debtorUid == uid && $0.status == "accepted" }
    }

    var body: some View {
        NavigationStack {
            List {
                if !friends.pendingIncomingSplits.isEmpty {
                    Section("Запити на розділення") {
                        ForEach(friends.pendingIncomingSplits) { split in
                            IncomingSplitRow(split: split)
                        }
                    }
                }

                if !owedByMe.isEmpty {
                    Section("Ви винні") {
                        ForEach(owedByMe) { split in
                            HStack {
                                VStack(alignment: .leading) {
                                    Text(split.title)
                                    Text("\(split.creatorName) · \(split.date.formatted(date: .abbreviated, time: .omitted))")
                                        .font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Text(split.owed.money(split.currencyCode)).monospacedDigit().foregroundStyle(.red)
                            }
                            .swipeActions {
                                Button("Повернув", systemImage: "checkmark") { Task { await friends.markSettled(split) } }.tint(.green)
                            }
                        }
                    }
                }

                if !balances.isEmpty {
                    Section("Баланси") {
                        ForEach(balances) { balance in
                            HStack {
                                Text(balance.name)
                                Spacer()
                                VStack(alignment: .trailing) {
                                    Text(abs(balance.amount).money(balance.currencyCode)).monospacedDigit()
                                    Text(balance.amount > 0 ? "винен вам" : "ви винні")
                                        .font(.caption)
                                        .foregroundStyle(balance.amount > 0 ? .green : .red)
                                }
                            }
                        }
                    }
                }

                Section("Рахунки") {
                    if bills.isEmpty {
                        ContentUnavailableView("Немає спільних витрат", systemImage: "person.2",
                                               description: Text("Свайпніть витрату у вкладці «Витрати» вправо, щоб розділити її з другом."))
                    }
                    ForEach(bills) { bill in
                        NavigationLink(value: bill) { BillRow(bill: bill) }
                    }
                    .onDelete { offsets in offsets.map { bills[$0] }.forEach(context.delete) }
                }
            }
            .navigationTitle("Спільні витрати")
            .navigationDestination(for: BillSplit.self) { BillDetailView(bill: $0) }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { showingFriends = true } label: {
                        Image(systemName: friends.incomingRequests.isEmpty ? "person.2" : "person.2.badge.plus.fill")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button { showingNew = true } label: { Image(systemName: "plus") }
                }
            }
            .sheet(isPresented: $showingNew) { NewSplitView() }
            .sheet(isPresented: $showingFriends) { FriendsView() }
        }
    }
}

private struct IncomingSplitRow: View {
    @Environment(FriendsService.self) private var friends
    let split: FriendsService.SharedSplit

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(split.title).font(.headline)
                Spacer()
                Text(split.owed.money(split.currencyCode)).bold().monospacedDigit()
            }
            Text("\(split.creatorName) просить повернути \(split.owed.money(split.currencyCode)) із \(split.total.money(split.currencyCode)) (\(split.splitLabel))")
                .font(.subheadline).foregroundStyle(.secondary)
            HStack {
                Button("Прийняти") { Task { await friends.respond(to: split, accept: true) } }
                    .buttonStyle(.borderedProminent)
                Button("Відхилити", role: .destructive) { Task { await friends.respond(to: split, accept: false) } }
                    .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 4)
    }
}

private struct BillRow: View {
    let bill: BillSplit

    var body: some View {
        HStack {
            VStack(alignment: .leading) {
                HStack(spacing: 4) {
                    Text(bill.title).strikethrough(bill.isRejected)
                    if bill.remoteId != nil { Image(systemName: "icloud").font(.caption2).foregroundStyle(.secondary) }
                }
                Text(subtitle).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            VStack(alignment: .trailing) {
                Text(bill.total.money(bill.currencyCode)).monospacedDigit()
                if bill.isRejected {
                    Text("Відхилено").font(.caption).foregroundStyle(.red)
                } else if bill.isSettled {
                    Text("Розраховано").font(.caption).foregroundStyle(.secondary)
                } else if bill.owedToMe > 0 {
                    Text("+\(bill.owedToMe.money(bill.currencyCode))").font(.caption).foregroundStyle(.green)
                } else {
                    Text("-\(bill.iOwe.money(bill.currencyCode))").font(.caption).foregroundStyle(.red)
                }
            }
        }
    }

    private var subtitle: String {
        var parts = [bill.date.formatted(date: .abbreviated, time: .omitted)]
        if bill.remoteStatus == "pending" { parts.append("очікує підтвердження") }
        if bill.remoteStatus == "accepted" { parts.append("прийнято") }
        return parts.joined(separator: " · ")
    }
}

extension FriendsService.SharedSplit {
    var splitLabel: String {
        if let creatorPercent { return "\(creatorPercent)/\(100 - creatorPercent)" }
        return "власна сума"
    }

    var statusTitle: String {
        switch status {
        case "pending": "очікує"
        case "accepted": "прийнято"
        case "rejected": "відхилено"
        case "settled": "розраховано"
        default: status
        }
    }
}

struct BillDetailView: View {
    @Environment(FriendsService.self) private var friends
    @Bindable var bill: BillSplit

    var body: some View {
        List {
            Section {
                LabeledContent("Сума", value: bill.total.money(bill.currencyCode))
                LabeledContent("Платив", value: bill.paidByMe ? "Я" : bill.payerName)
                LabeledContent("Дата", value: bill.date.formatted(date: .abbreviated, time: .omitted))
                if let status = bill.remoteStatus {
                    LabeledContent("Статус", value: FriendsService.SharedSplit.statusTitle(status))
                }
            }
            Section("Частки") {
                ForEach(bill.sortedShares) { share in
                    ShareRow(share: share, paidByMe: bill.paidByMe)
                }
            }
            if !bill.isSettled && !bill.isRejected {
                Section {
                    Button("Позначити все розрахованим") {
                        bill.shares.forEach { $0.isSettled = true }
                        if let id = bill.remoteId { Task { await friends.markSettled(remoteId: id) } }
                    }
                }
            }
        }
        .navigationTitle(bill.title)
        .toolbar {
            ShareLink(item: summary) { Image(systemName: "square.and.arrow.up") }
        }
    }

    private var summary: String {
        let lines = bill.sortedShares.map { "• \($0.isMe ? "Я" : $0.personName): \($0.amount.money(bill.currencyCode))\($0.isSettled ? " ✓" : "")" }
        return (["\(bill.title) — \(bill.total.money(bill.currencyCode))"] + lines).joined(separator: "\n")
    }
}

extension FriendsService.SharedSplit {
    static func statusTitle(_ status: String) -> String {
        switch status {
        case "pending": "Очікує підтвердження"
        case "accepted": "Прийнято"
        case "rejected": "Відхилено"
        case "settled": "Розраховано"
        default: status
        }
    }
}

private struct ShareRow: View {
    @Environment(FriendsService.self) private var friends
    @Bindable var share: SplitShare
    let paidByMe: Bool

    var body: some View {
        Toggle(isOn: Binding(
            get: { share.isSettled },
            set: { settled in
                share.isSettled = settled
                if settled, let bill = share.bill, bill.isSettled, let id = bill.remoteId {
                    Task { await friends.markSettled(remoteId: id) }
                }
            }
        )) {
            HStack {
                Text(share.isMe ? "Я" : share.personName)
                Spacer()
                Text(share.amount.money(share.bill?.currencyCode ?? CurrencyCodes.uah)).monospacedDigit()
            }
        }
        .disabled(share.isMe && paidByMe)
    }
}

/// A bill split between several people who don't necessarily use the app.
struct NewSplitView: View {
    struct Participant: Identifiable {
        let id = UUID()
        var name: String
        var isMe = false
        var customAmount: Decimal?
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss

    @State private var title = ""
    @State private var total: Decimal?
    @State private var currency = CurrencyCodes.uah
    @State private var date = Date.now
    @State private var paidByMe = true
    @State private var payerName = ""
    @State private var equalSplit = true
    @State private var participants: [Participant] = [Participant(name: "Я", isMe: true), Participant(name: "")]

    private var namedParticipants: [Participant] {
        participants.filter { $0.isMe || !$0.name.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    private var amounts: [Decimal] {
        if equalSplit {
            return SplitCalculator.equalShares(total: total ?? 0, count: namedParticipants.count)
        }
        return namedParticipants.map { $0.customAmount ?? 0 }
    }

    private var customDifference: Decimal { (total ?? 0) - amounts.reduce(0, +) }

    private var canSave: Bool {
        !title.isEmpty && (total ?? 0) > 0 && namedParticipants.count >= 2
            && (equalSplit || customDifference == 0)
            && (paidByMe || !payerName.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Рахунок") {
                    TextField("За що?", text: $title)
                    TextField("Сума", value: $total, format: .number).keyboardType(.decimalPad)
                    CurrencyPicker(title: "Валюта", selection: $currency)
                    DatePicker("Дата", selection: $date, displayedComponents: .date)
                    Toggle("Платив я", isOn: $paidByMe)
                    if !paidByMe {
                        Picker("Хто платив?", selection: $payerName) {
                            Text("Оберіть").tag("")
                            ForEach(namedParticipants.filter { !$0.isMe }) { Text($0.name).tag($0.name) }
                        }
                    }
                }

                Section {
                    Picker("Розподіл", selection: $equalSplit) {
                        Text("Порівну").tag(true)
                        Text("Власні суми").tag(false)
                    }
                    .pickerStyle(.segmented)

                    ForEach($participants) { $person in
                        HStack {
                            if person.isMe {
                                Text("Я")
                            } else {
                                TextField("Ім'я", text: $person.name)
                            }
                            Spacer()
                            if equalSplit {
                                if let index = namedParticipants.firstIndex(where: { $0.id == person.id }), index < amounts.count {
                                    Text(amounts[index].money(currency)).foregroundStyle(.secondary).monospacedDigit()
                                }
                            } else {
                                TextField("0", value: $person.customAmount, format: .number)
                                    .keyboardType(.decimalPad)
                                    .multilineTextAlignment(.trailing)
                                    .frame(maxWidth: 110)
                            }
                        }
                        .deleteDisabled(person.isMe)
                    }
                    .onDelete { participants.remove(atOffsets: $0) }

                    Button("Додати людину", systemImage: "person.badge.plus") {
                        participants.append(Participant(name: ""))
                    }
                } header: {
                    Text("Учасники")
                } footer: {
                    if !equalSplit && customDifference != 0 {
                        Text("Залишилось розподілити: \(customDifference.money(currency))").foregroundStyle(.orange)
                    }
                }
            }
            .navigationTitle("Розділити рахунок")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Зберегти", action: save).disabled(!canSave) }
            }
        }
    }

    private func save() {
        guard let total else { return }
        let bill = BillSplit(title: title, total: total, currencyCode: currency, date: date,
                             paidByMe: paidByMe, payerName: paidByMe ? "" : payerName)
        context.insert(bill)
        for (person, amount) in zip(namedParticipants, amounts) {
            let isPayer = !paidByMe && person.name == payerName
            let share = SplitShare(personName: person.isMe ? "Я" : person.name, amount: amount, isMe: person.isMe,
                                   // The payer's own share and my share of a bill I paid are settled by definition.
                                   isSettled: (person.isMe && paidByMe) || isPayer)
            share.bill = bill
            context.insert(share)
        }
        dismiss()
    }
}

#Preview {
    SplitsView().modelContainer(PreviewData.container)
}
