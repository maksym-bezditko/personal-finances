import SwiftUI
import SwiftData

struct RemindersView: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \PaymentReminder.dueDate) private var reminders: [PaymentReminder]
    @State private var editing: PaymentReminder?
    @State private var showingNew = false

    var body: some View {
        NavigationStack {
            List {
                if reminders.isEmpty {
                    ContentUnavailableView("Немає нагадувань", systemImage: "bell",
                                           description: Text("Отримуйте сповіщення про оренду, підписки, комуналку та інші платежі."))
                }
                ForEach(reminders) { reminder in
                    Button { editing = reminder } label: { ReminderRow(reminder: reminder) }
                        .tint(.primary)
                        .swipeActions(edge: .leading) {
                            Button("Сплачено", systemImage: "checkmark") { markPaid(reminder) }.tint(.green)
                        }
                }
                .onDelete(perform: delete)
            }
            .navigationTitle("Нагадування")
            .toolbar {
                Button { showingNew = true } label: { Image(systemName: "plus") }
            }
            .sheet(isPresented: $showingNew) { ReminderEditorView(reminder: nil) }
            .sheet(item: $editing) { ReminderEditorView(reminder: $0) }
        }
    }

    private func markPaid(_ reminder: PaymentReminder) {
        if let next = reminder.nextDueDate() {
            reminder.dueDate = next
        } else {
            reminder.isEnabled = false
        }
        let info = NotificationScheduler.info(for: reminder)
        Task { await NotificationScheduler.schedule(info) }
    }

    private func delete(_ offsets: IndexSet) {
        for reminder in offsets.map({ reminders[$0] }) {
            NotificationScheduler.cancel(id: reminder.notificationId)
            context.delete(reminder)
        }
    }
}

private struct ReminderRow: View {
    let reminder: PaymentReminder

    private var isOverdue: Bool { reminder.isEnabled && reminder.dueDate < .now }

    var body: some View {
        HStack {
            Image(systemName: reminder.isEnabled ? "bell.fill" : "bell.slash")
                .foregroundStyle(reminder.isEnabled ? Color.accentColor : .secondary)
                .frame(width: 28)
            VStack(alignment: .leading) {
                Text(reminder.title)
                Text("\(reminder.dueDate.formatted(date: .abbreviated, time: .shortened)) · \(reminder.repeats.title)")
                    .font(.caption)
                    .foregroundStyle(isOverdue ? .red : .secondary)
            }
            Spacer()
            if let amount = reminder.amount {
                Text(amount.money(reminder.currencyCode)).monospacedDigit()
            }
        }
    }
}

struct ReminderEditorView: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    let reminder: PaymentReminder?

    @State private var title = ""
    @State private var amount: Decimal?
    @State private var currency = CurrencyCodes.uah
    @State private var dueDate = Calendar.current.date(bySettingHour: 10, minute: 0, second: 0, of: .now.addingTimeInterval(86_400)) ?? .now
    @State private var repeats: ReminderRepeat = .monthly
    @State private var isEnabled = true

    var body: some View {
        NavigationStack {
            Form {
                TextField("Назва (напр. Оренда, Інтернет)", text: $title)
                HStack {
                    TextField("Сума (необов'язково)", value: $amount, format: .number).keyboardType(.decimalPad)
                    Picker("", selection: $currency) {
                        ForEach(CurrencyCodes.common, id: \.self) { Text($0).tag($0) }
                    }
                    .labelsHidden()
                }
                DatePicker("Термін", selection: $dueDate)
                Picker("Повторювати", selection: $repeats) {
                    ForEach(ReminderRepeat.allCases) { Text($0.title).tag($0) }
                }
                Toggle("Сповіщати", isOn: $isEnabled)
            }
            .navigationTitle(reminder == nil ? "Нове нагадування" : "Редагувати нагадування")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Скасувати") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Зберегти", action: save).disabled(title.isEmpty) }
            }
            .onAppear {
                guard let reminder else { return }
                title = reminder.title
                amount = reminder.amount
                currency = reminder.currencyCode
                dueDate = reminder.dueDate
                repeats = reminder.repeats
                isEnabled = reminder.isEnabled
            }
        }
    }

    private func save() {
        let target = reminder ?? {
            let new = PaymentReminder(title: title, dueDate: dueDate)
            context.insert(new)
            return new
        }()
        target.title = title
        target.amount = amount
        target.currencyCode = currency
        target.dueDate = dueDate
        target.repeats = repeats
        target.isEnabled = isEnabled
        let info = NotificationScheduler.info(for: target)
        Task { await NotificationScheduler.schedule(info) }
        dismiss()
    }
}

#Preview {
    RemindersView().modelContainer(PreviewData.container)
}
