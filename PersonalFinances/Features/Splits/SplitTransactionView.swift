import SwiftUI
import SwiftData

/// Split one transaction with one person: by ratio (50/50, 40/60, …) or a custom amount they return.
struct SplitTransactionView: View {
    enum Mode: String, CaseIterable, Identifiable {
        case ratio, custom
        var id: String { rawValue }
        var title: String { self == .ratio ? "У пропорції" : "Своя сума" }
    }

    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Environment(FriendsService.self) private var friendsService
    @Environment(AuthService.self) private var auth

    let transaction: TransactionRecord

    @State private var title = ""
    @State private var selectedFriend: FriendsService.Friend?
    @State private var otherName = ""
    @State private var mode: Mode = .ratio
    @State private var myPercent = 50
    @State private var customAmount: Decimal?
    @State private var isSaving = false

    private static let presets = [50, 40, 60, 30, 70]

    private var total: Decimal { -transaction.amount }
    private var currency: String { transaction.currencyCode }

    private var owed: Decimal {
        switch mode {
        case .ratio: SplitCalculator.otherShare(total: total, myPercent: myPercent)
        case .custom: min(customAmount ?? 0, total)
        }
    }

    private var personName: String {
        selectedFriend?.name ?? otherName.trimmingCharacters(in: .whitespaces)
    }

    private var canSave: Bool { !personName.isEmpty && owed > 0 && !isSaving }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack {
                        CategoryIcon(category: transaction.category)
                        TextField("Назва", text: $title)
                        Spacer()
                        Text(total.money(currency)).monospacedDigit().bold()
                    }
                }

                Section {
                    if friendsService.friends.isEmpty {
                        Text(auth.profile == nil
                             ? "Увійдіть в акаунт, щоб ділити витрати з друзями в застосунку."
                             : "Ще немає друзів. Додайте їх на вкладці «Розділити».")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    ForEach(friendsService.friends) { friend in
                        Button {
                            selectedFriend = friend
                            otherName = ""
                        } label: {
                            HStack {
                                Image(systemName: "person.crop.circle.fill").foregroundStyle(Color.accentColor)
                                VStack(alignment: .leading) {
                                    Text(friend.name).foregroundStyle(.primary)
                                    Text(friend.email).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selectedFriend == friend { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                            }
                        }
                    }
                    TextField("Або людина без застосунку", text: $otherName)
                        .onChange(of: otherName) { _, value in if !value.isEmpty { selectedFriend = nil } }
                } header: {
                    Text("З ким")
                }

                Section {
                    Picker("Спосіб", selection: $mode) {
                        ForEach(Mode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)

                    if mode == .ratio {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack {
                                ForEach(Self.presets, id: \.self) { preset in
                                    Button("\(preset)/\(100 - preset)") { myPercent = preset }
                                        .buttonStyle(.bordered)
                                        .tint(myPercent == preset ? .accentColor : .secondary)
                                }
                            }
                        }
                        VStack(alignment: .leading) {
                            Text("Ви \(myPercent)% · \(personName.isEmpty ? "друг" : personName) \(100 - myPercent)%")
                                .font(.subheadline)
                            Slider(value: Binding(get: { Double(myPercent) }, set: { myPercent = Int($0) }), in: 0...100, step: 5)
                        }
                    } else {
                        HStack {
                            Text("Поверне вам")
                            TextField("0", value: $customAmount, format: .number)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                            Text(currency).foregroundStyle(.secondary)
                        }
                    }
                } header: {
                    Text("Розподіл")
                }

                Section {
                    LabeledContent("\(personName.isEmpty ? "Друг" : personName) винен вам") {
                        Text(owed.money(currency)).bold().monospacedDigit().foregroundStyle(.green)
                    }
                    LabeledContent("Ваша частина", value: (total - owed).money(currency))
                } footer: {
                    if selectedFriend != nil {
                        Text("\(personName) отримає запит і зможе його прийняти або відхилити. Ви отримаєте сповіщення про відповідь.")
                    }
                }

                if let error = friendsService.errorMessage {
                    Text(error).foregroundStyle(.red).font(.footnote)
                }
            }
            .navigationTitle("Розділити")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(selectedFriend == nil ? "Зберегти" : "Надіслати") { Task { await save() } }.disabled(!canSave)
                }
            }
            .onAppear { if title.isEmpty { title = transaction.title } }
        }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        var remoteId: String?
        if let friend = selectedFriend {
            remoteId = await friendsService.sendSplit(
                to: friend, title: title, total: total, owed: owed, currency: currency,
                creatorPercent: mode == .ratio ? myPercent : nil, date: transaction.date)
            guard remoteId != nil else { return }
        }
        let bill = BillSplit(title: title, total: total, currencyCode: currency, date: transaction.date)
        bill.remoteId = remoteId
        bill.friendUid = selectedFriend?.uid
        bill.remoteStatus = remoteId == nil ? nil : "pending"
        context.insert(bill)
        let mine = SplitShare(personName: "Я", amount: total - owed, isMe: true, isSettled: true)
        let theirs = SplitShare(personName: personName, amount: owed)
        for share in [mine, theirs] {
            share.bill = bill
            context.insert(share)
        }
        dismiss()
    }
}
