import Foundation
import Observation
import SwiftData
import FirebaseFirestore

/// Keeps everything in sync across the devices of one account via Firestore:
/// `users/{uid}/{accounts|transactions|assets|heldFunds|rules|reminders|bills|snapshots}/{id}` and
/// `users/{uid}/private/{settings|secrets}`. Only the signed-in user can read these (see `firebase/firestore.rules`).
///
/// How it works:
/// - **Upload**: after every local save, each record is fingerprinted (`SyncCodec.hash`); records whose
///   fingerprint differs from the last synced one are written. Records that disappeared locally become
///   tombstones (`deleted: true`) so other devices delete them too.
/// - **Download**: a live listener per collection, limited to documents changed since the last one seen
///   (`updatedAt` cursor), applies remote changes locally. The cloud wins when both sides changed.
/// - Monobank records use ids derived from Monobank's own ids, so two devices importing the same
///   statement don't create duplicates.
@MainActor
@Observable
final class SyncService {
    static let shared = SyncService()

    enum Status: Equatable {
        case off
        case syncing
        case upToDate(Date)
        case failed(String)
    }

    enum Kind: String, CaseIterable {
        // Accounts first: transactions refer to them.
        case accounts, heldFunds, assets, rules, reminders, bills, snapshots, transactions
        case privateDocs = "private"
    }

    private(set) var status: Status = .off
    /// The first download after sign-in has finished.
    private(set) var isReady = false
    /// Bumped when the Monobank token or Claude key arrive from another device, so views re-read the Keychain.
    private(set) var secretsRevision = 0

    /// Signed in, but the first download hasn't finished yet: don't create data that may already be in the cloud.
    var isWaitingForFirstDownload: Bool { uid != nil && !isReady }

    private var uid: String?
    private var context: ModelContext?
    private var listeners: [Kind: ListenerRegistration] = [:]
    private var observers: [NSObjectProtocol] = []
    private var state = SyncState()
    private var waitingForServer: Set<Kind> = []
    private var pushTask: Task<Void, Never>?
    private var pendingKinds: Set<Kind> = []
    /// Transactions whose account hasn't arrived yet.
    private var parked: [String: [String: Any]] = [:]

    private var db: Firestore { Firestore.firestore() }

    // MARK: Lifecycle

    func start(uid: String, context: ModelContext) {
        guard AuthService.isConfigured, self.uid != uid else { return }
        stop()
        self.uid = uid
        self.context = context
        state = SyncState.load(uid: uid)
        status = .syncing
        isReady = false
        waitingForServer = Set(Kind.allCases)
        Kind.allCases.forEach(listen)

        observers.append(NotificationCenter.default.addObserver(forName: ModelContext.didSave, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePush(Kind.allCases.filter { $0 != .privateDocs }) }
        })
        observers.append(NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.schedulePush([.privateDocs]) }
        })
        // Offline: don't hold the app hostage; sync catches up when the connection returns.
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            self?.finishFirstDownload(force: true)
        }
    }

    func stop() {
        listeners.values.forEach { $0.remove() }
        listeners = [:]
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        pushTask?.cancel()
        pushTask = nil
        if let uid { state.save(uid: uid) }
        uid = nil
        context = nil
        isReady = false
        status = .off
        parked = [:]
        pendingKinds = []
    }

    /// Uploads local changes right away (e.g. after the user changes a secret).
    func pushSoon() {
        schedulePush(Kind.allCases)
    }

    private func finishFirstDownload(force: Bool = false) {
        guard uid != nil, !isReady, force || waitingForServer.isEmpty else { return }
        isReady = true
        status = .upToDate(.now)
        pendingKinds.formUnion(Kind.allCases)
        pushNow()
        Task { await AppServices.shared.refreshAll(includeMonobank: true) }
    }

    // MARK: Download

    private func collection(_ kind: Kind, uid: String) -> CollectionReference {
        db.collection("users").document(uid).collection(kind.rawValue)
    }

    private func listen(_ kind: Kind) {
        guard let uid else { return }
        var query: Query = collection(kind, uid: uid)
        if kind != .privateDocs, let cursor = state.cursors[kind.rawValue] {
            // Overlap a little so writes that landed at the same moment aren't missed.
            query = query.whereField("updatedAt", isGreaterThan: Timestamp(date: Date(timeIntervalSince1970: cursor - 120)))
        }
        listeners[kind]?.remove()
        listeners[kind] = query.addSnapshotListener { [weak self] snapshot, error in
            MainActor.assumeIsolated { self?.handle(kind, snapshot: snapshot, error: error) }
        }
    }

    private func handle(_ kind: Kind, snapshot: QuerySnapshot?, error: Error?) {
        guard let uid, let context else { return }
        guard let snapshot else {
            // A failed listener stops for good (e.g. rules not published yet): try again in a bit.
            status = .failed(Self.describe(error))
            listeners[kind]?.remove()
            listeners[kind] = nil
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(30))
                guard let self, self.uid == uid, self.listeners[kind] == nil else { return }
                self.listen(kind)
                self.pendingKinds.formUnion(Kind.allCases)
                self.pushNow()
            }
            return
        }
        let lookup = Lookup(service: self, context: context)
        var newest = state.cursors[kind.rawValue] ?? 0
        var changed = false
        for change in snapshot.documentChanges where change.type != .removed {
            let document = change.document
            guard !document.metadata.hasPendingWrites else { continue }
            let data = document.data()
            if let stamp = data["updatedAt"] as? Timestamp {
                newest = max(newest, stamp.dateValue().timeIntervalSince1970)
            }
            if apply(kind, id: document.documentID, data: data, lookup: lookup) { changed = true }
        }
        if kind == .accounts || kind == .transactions {
            for (id, data) in parked {
                parked[id] = nil
                if apply(.transactions, id: id, data: data, lookup: lookup) { changed = true }
            }
        }
        if changed { try? context.save() }
        if newest > 0, kind != .privateDocs { state.cursors[kind.rawValue] = newest }
        state.save(uid: uid)

        if !snapshot.metadata.isFromCache {
            waitingForServer.remove(kind)
            finishFirstDownload()
        }
        if isReady, case .syncing = status { status = .upToDate(.now) }
    }

    /// Applies one remote document. Returns whether anything changed locally.
    private func apply(_ kind: Kind, id: String, data: [String: Any], lookup: Lookup) -> Bool {
        let key = "\(kind.rawValue)/\(id)"
        if SyncCodec.bool(data["deleted"]) == true {
            state.hashes[key] = nil
            guard let object = lookup.index(kind)[id] else { return false }
            if let reminder = object as? PaymentReminder { NotificationScheduler.cancel(id: reminder.notificationId) }
            lookup.context.delete(object)
            lookup.remove(kind, id: id)
            return true
        }
        var fields = data
        fields["updatedAt"] = nil
        fields["deleted"] = nil
        let hash = SyncCodec.hash(fields)
        guard state.hashes[key] != hash else { return false }
        guard decode(kind, id: id, fields: fields, lookup: lookup) else {
            if kind == .transactions { parked[id] = data }
            return false
        }
        state.hashes[key] = hash
        return true
    }

    // MARK: Upload

    private func schedulePush(_ kinds: [Kind]) {
        guard uid != nil else { return }
        pendingKinds.formUnion(kinds)
        pushTask?.cancel()
        pushTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            self?.pushNow()
        }
    }

    private struct Write {
        var ref: DocumentReference
        var data: [String: Any]
        var key: String
        /// nil for deletions.
        var hash: String?
    }

    private func pushNow() {
        guard let uid, let context, isReady, !pendingKinds.isEmpty else { return }
        let kinds = pendingKinds
        pendingKinds = []

        var writes: [Write] = []
        for kind in Kind.allCases where kinds.contains(kind) {
            let local = encodeAll(kind, context: context)
            for (id, fields) in local {
                let key = "\(kind.rawValue)/\(id)"
                let hash = SyncCodec.hash(fields)
                guard state.hashes[key] != hash else { continue }
                var data = fields
                data["updatedAt"] = FieldValue.serverTimestamp()
                data["deleted"] = false
                writes.append(Write(ref: collection(kind, uid: uid).document(id), data: data, key: key, hash: hash))
            }
            guard kind != .privateDocs else { continue }
            let prefix = kind.rawValue + "/"
            for key in state.hashes.keys where key.hasPrefix(prefix) {
                let id = String(key.dropFirst(prefix.count))
                guard local[id] == nil else { continue }
                writes.append(Write(ref: collection(kind, uid: uid).document(id),
                                    data: ["deleted": true, "updatedAt": FieldValue.serverTimestamp()],
                                    key: key, hash: nil))
            }
        }
        // Newly assigned sync ids.
        if context.hasChanges { try? context.save() }

        guard !writes.isEmpty else {
            if case .failed = status {} else { status = .upToDate(.now) }
            return
        }
        status = .syncing
        for write in writes { state.hashes[write.key] = write.hash }
        state.save(uid: uid)

        for start in stride(from: 0, to: writes.count, by: 400) {
            let chunk = Array(writes[start..<min(start + 400, writes.count)])
            let batch = db.batch()
            for write in chunk { batch.setData(write.data, forDocument: write.ref) }
            batch.commit { [weak self] error in
                MainActor.assumeIsolated {
                    guard let self, self.uid == uid else { return }
                    if let error {
                        // Forget what we assumed was uploaded so the next pass retries it.
                        for write in chunk { self.state.hashes[write.key] = write.hash == nil ? "retry-delete" : nil }
                        self.state.save(uid: uid)
                        self.status = .failed(Self.describe(error))
                    } else if case .failed = self.status {
                        self.status = .upToDate(.now)
                    } else {
                        self.status = .upToDate(.now)
                    }
                }
            }
        }
    }

    // MARK: Ids

    fileprivate func key(_ account: Account) -> String {
        if let external = account.externalId { return SyncCodec.documentId("mono-\(external)") }
        if account.syncId.isEmpty { account.syncId = UUID().uuidString }
        return account.syncId
    }

    fileprivate func key(_ tx: TransactionRecord) -> String {
        if let external = tx.externalId { return SyncCodec.documentId("mono-\(external)") }
        if tx.syncId.isEmpty { tx.syncId = UUID().uuidString }
        return tx.syncId
    }

    fileprivate func key(_ bill: BillSplit) -> String {
        if let remote = bill.remoteId { return SyncCodec.documentId("split-\(remote)") }
        if bill.syncId.isEmpty { bill.syncId = UUID().uuidString }
        return bill.syncId
    }

    fileprivate func key(_ rule: MerchantRule) -> String { SyncCodec.documentId("rule-\(rule.merchantKey)") }

    fileprivate func key(_ snapshot: BalanceSnapshot) -> String {
        let parts = Calendar.current.dateComponents([.year, .month], from: snapshot.month)
        return String(format: "%04d-%02d", parts.year ?? 0, parts.month ?? 0)
    }

    // MARK: Encoding

    private func encodeAll(_ kind: Kind, context: ModelContext) -> [String: [String: Any]] {
        func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? context.fetch(FetchDescriptor<T>())) ?? [] }
        var result: [String: [String: Any]] = [:]
        switch kind {
        case .accounts:
            for a in all(Account.self) { result[key(a)] = encode(a) }
        case .transactions:
            for t in all(TransactionRecord.self) { result[key(t)] = encode(t) }
        case .assets:
            for a in all(Asset.self) { result[a.id.uuidString] = encode(a) }
        case .heldFunds:
            for f in all(HeldFund.self) { result[f.id.uuidString] = encode(f) }
        case .rules:
            for r in all(MerchantRule.self) { result[key(r)] = encode(r) }
        case .reminders:
            for r in all(PaymentReminder.self) { result[SyncCodec.documentId(r.notificationId)] = encode(r) }
        case .bills:
            for b in all(BillSplit.self) { result[key(b)] = encode(b) }
        case .snapshots:
            for s in all(BalanceSnapshot.self) { result[key(s)] = encode(s) }
        case .privateDocs:
            result["settings"] = encodeSettings()
            result["secrets"] = encodeSecrets()
        }
        return result
    }

    private func encode(_ a: Account) -> [String: Any] {
        var f: [String: Any] = [
            "name": a.name, "currencyCode": a.currencyCode, "balance": SyncCodec.money(a.balance),
            "source": a.sourceRaw, "isJar": a.isJar, "role": a.roleRaw, "syncTransactions": a.syncTransactions,
            "isArchived": a.isArchived, "createdAt": SyncCodec.date(a.createdAt),
        ]
        f["externalId"] = a.externalId
        f["monoType"] = a.monoType
        return f
    }

    private func encode(_ t: TransactionRecord) -> [String: Any] {
        var f: [String: Any] = [
            "amount": SyncCodec.money(t.amount), "currencyCode": t.currencyCode, "date": SyncCodec.date(t.date),
            "note": t.note, "category": t.categoryRaw, "flow": t.flowRaw, "flowLocked": t.flowLocked,
            "categoryStatus": t.categoryStatusRaw, "aiAlternatives": t.aiAlternativesRaw,
        ]
        f["mcc"] = t.mcc
        f["externalId"] = t.externalId
        f["counterName"] = t.counterName
        f["aiQuestion"] = t.aiQuestion
        f["heldFundId"] = t.heldFundId?.uuidString
        f["account"] = t.account.map { key($0) }
        return f
    }

    private func encode(_ a: Asset) -> [String: Any] {
        var f: [String: Any] = [
            "name": a.name, "kind": a.kindRaw, "value": SyncCodec.money(a.value), "currencyCode": a.currencyCode,
            "note": a.note, "valueUpdatedAt": SyncCodec.date(a.valueUpdatedAt), "createdAt": SyncCodec.date(a.createdAt),
        ]
        f["purchasePrice"] = a.purchasePrice.map(SyncCodec.money)
        return f
    }

    private func encode(_ fund: HeldFund) -> [String: Any] {
        let entries = fund.entries
            .sorted { (SyncCodec.date($0.date), $0.note) < (SyncCodec.date($1.date), $1.note) }
            .map { entry -> [String: Any] in
                var e: [String: Any] = ["amount": SyncCodec.money(entry.amount), "date": SyncCodec.date(entry.date), "note": entry.note]
                e["transactionExternalId"] = entry.transactionExternalId
                return e
            }
        var f: [String: Any] = [
            "ownerName": fund.ownerName, "recipientKeywords": fund.recipientKeywords, "currencyCode": fund.currencyCode,
            "balance": SyncCodec.money(fund.balance), "createdAt": SyncCodec.date(fund.createdAt), "entries": entries,
        ]
        f["accountExternalId"] = fund.accountExternalId
        return f
    }

    private func encode(_ r: MerchantRule) -> [String: Any] {
        ["merchantKey": r.merchantKey, "category": r.categoryRaw, "createdAt": SyncCodec.date(r.createdAt)]
    }

    private func encode(_ r: PaymentReminder) -> [String: Any] {
        var f: [String: Any] = [
            "title": r.title, "currencyCode": r.currencyCode, "dueDate": SyncCodec.date(r.dueDate),
            "repeat": r.repeatRaw, "isEnabled": r.isEnabled, "notificationId": r.notificationId,
        ]
        f["amount"] = r.amount.map(SyncCodec.money)
        return f
    }

    private func encode(_ b: BillSplit) -> [String: Any] {
        let shares = b.shares
            .sorted { ($0.isMe ? 0 : 1, $0.personName) < ($1.isMe ? 0 : 1, $1.personName) }
            .map { s -> [String: Any] in
                ["personName": s.personName, "amount": SyncCodec.money(s.amount), "isMe": s.isMe, "isSettled": s.isSettled]
            }
        var f: [String: Any] = [
            "title": b.title, "total": SyncCodec.money(b.total), "currencyCode": b.currencyCode,
            "date": SyncCodec.date(b.date), "paidByMe": b.paidByMe, "payerName": b.payerName, "shares": shares,
        ]
        f["remoteId"] = b.remoteId
        f["friendUid"] = b.friendUid
        f["remoteStatus"] = b.remoteStatus
        return f
    }

    private func encode(_ s: BalanceSnapshot) -> [String: Any] {
        [
            "month": SyncCodec.date(s.month), "total": SyncCodec.money(s.total), "assets": SyncCodec.money(s.assets),
            "baseCurrency": s.baseCurrency, "takenAt": SyncCodec.date(s.takenAt),
        ]
    }

    static let syncedStringSettings = [SettingsKey.baseCurrency, SettingsKey.monobankClientName]
    static let syncedIntSettings = [SettingsKey.historyDays]
    static let syncedBoolSettings = [SettingsKey.monthlyReportReminder, SettingsKey.balanceReminder, "heldFund.seeded"]

    private func encodeSettings() -> [String: Any] {
        let defaults = UserDefaults.standard
        var f: [String: Any] = [:]
        for key in Self.syncedStringSettings { if let v = defaults.string(forKey: key) { f[Self.field(key)] = v } }
        for key in Self.syncedIntSettings where defaults.object(forKey: key) != nil { f[Self.field(key)] = defaults.integer(forKey: key) }
        for key in Self.syncedBoolSettings where defaults.object(forKey: key) != nil { f[Self.field(key)] = defaults.bool(forKey: key) }
        return f
    }

    /// Firestore field names can't contain dots.
    private static func field(_ settingsKey: String) -> String { settingsKey.replacingOccurrences(of: ".", with: "_") }

    private func encodeSecrets() -> [String: Any] {
        var f: [String: Any] = [:]
        f["monobankToken"] = KeychainStore.get(.monobankToken)
        f["anthropicKey"] = KeychainStore.get(.anthropicKey)
        return f
    }

    // MARK: Decoding

    private func decode(_ kind: Kind, id: String, fields f: [String: Any], lookup: Lookup) -> Bool {
        let context = lookup.context
        typealias C = SyncCodec
        switch kind {
        case .accounts:
            let a: Account
            if let existing = lookup.index(.accounts)[id] as? Account {
                a = existing
            } else {
                a = Account(name: "", currencyCode: CurrencyCodes.uah, balance: 0)
                context.insert(a)
            }
            a.name = C.string(f["name"]) ?? ""
            a.currencyCode = C.string(f["currencyCode"]) ?? CurrencyCodes.uah
            a.balance = C.money(f["balance"]) ?? 0
            a.sourceRaw = C.string(f["source"]) ?? AccountSource.manual.rawValue
            a.externalId = C.string(f["externalId"])
            a.isJar = C.bool(f["isJar"]) ?? false
            a.monoType = C.string(f["monoType"])
            a.roleRaw = C.string(f["role"]) ?? AccountRole.personal.rawValue
            a.syncTransactions = C.bool(f["syncTransactions"]) ?? false
            a.isArchived = C.bool(f["isArchived"]) ?? false
            a.createdAt = C.date(f["createdAt"]) ?? a.createdAt
            if a.externalId == nil { a.syncId = id }
            lookup.set(.accounts, id: id, a)

        case .transactions:
            var account: Account?
            if let accountKey = C.string(f["account"]) {
                guard let found = lookup.index(.accounts)[accountKey] as? Account else { return false }
                account = found
            }
            let t: TransactionRecord
            if let existing = lookup.index(.transactions)[id] as? TransactionRecord {
                t = existing
            } else {
                t = TransactionRecord(amount: 0, currencyCode: CurrencyCodes.uah, category: .other)
                context.insert(t)
            }
            t.amount = C.money(f["amount"]) ?? 0
            t.currencyCode = C.string(f["currencyCode"]) ?? CurrencyCodes.uah
            t.date = C.date(f["date"]) ?? t.date
            t.note = C.string(f["note"]) ?? ""
            t.categoryRaw = C.string(f["category"]) ?? SpendingCategory.other.rawValue
            t.mcc = C.int(f["mcc"])
            t.externalId = C.string(f["externalId"])
            t.counterName = C.string(f["counterName"])
            t.flowRaw = C.string(f["flow"]) ?? TransactionFlow.regular.rawValue
            t.flowLocked = C.bool(f["flowLocked"]) ?? false
            t.categoryStatusRaw = C.string(f["categoryStatus"]) ?? CategoryStatus.user.rawValue
            t.aiQuestion = C.string(f["aiQuestion"])
            t.aiAlternativesRaw = C.string(f["aiAlternatives"]) ?? ""
            t.heldFundId = C.string(f["heldFundId"]).flatMap(UUID.init(uuidString:))
            t.account = account
            if t.externalId == nil { t.syncId = id }
            lookup.set(.transactions, id: id, t)

        case .assets:
            let a: Asset
            if let existing = lookup.index(.assets)[id] as? Asset {
                a = existing
            } else {
                a = Asset(name: "", kind: .other, value: 0, currencyCode: CurrencyCodes.uah)
                a.id = UUID(uuidString: id) ?? a.id
                context.insert(a)
            }
            a.name = C.string(f["name"]) ?? ""
            a.kindRaw = C.string(f["kind"]) ?? AssetKind.other.rawValue
            a.value = C.money(f["value"]) ?? 0
            a.currencyCode = C.string(f["currencyCode"]) ?? CurrencyCodes.uah
            a.purchasePrice = C.money(f["purchasePrice"])
            a.note = C.string(f["note"]) ?? ""
            a.valueUpdatedAt = C.date(f["valueUpdatedAt"]) ?? a.valueUpdatedAt
            a.createdAt = C.date(f["createdAt"]) ?? a.createdAt
            lookup.set(.assets, id: id, a)

        case .heldFunds:
            let fund: HeldFund
            if let existing = lookup.index(.heldFunds)[id] as? HeldFund {
                fund = existing
            } else {
                fund = HeldFund(ownerName: "", currencyCode: "USD", balance: 0)
                fund.id = UUID(uuidString: id) ?? fund.id
                context.insert(fund)
            }
            fund.ownerName = C.string(f["ownerName"]) ?? ""
            fund.recipientKeywords = C.string(f["recipientKeywords"]) ?? ""
            fund.currencyCode = C.string(f["currencyCode"]) ?? "USD"
            fund.balance = C.money(f["balance"]) ?? 0
            fund.accountExternalId = C.string(f["accountExternalId"])
            fund.createdAt = C.date(f["createdAt"]) ?? fund.createdAt
            for old in fund.entries { context.delete(old) }
            for e in (f["entries"] as? [[String: Any]]) ?? [] {
                let entry = HeldFundEntry(amount: C.money(e["amount"]) ?? 0, date: C.date(e["date"]) ?? .now,
                                          note: C.string(e["note"]) ?? "",
                                          transactionExternalId: C.string(e["transactionExternalId"]))
                entry.fund = fund
                context.insert(entry)
            }
            lookup.set(.heldFunds, id: id, fund)

        case .rules:
            let category = SpendingCategory(rawValue: C.string(f["category"]) ?? "") ?? .other
            let rule: MerchantRule
            if let existing = lookup.index(.rules)[id] as? MerchantRule {
                rule = existing
            } else {
                rule = MerchantRule(merchantKey: C.string(f["merchantKey"]) ?? "", category: category)
                context.insert(rule)
            }
            rule.merchantKey = C.string(f["merchantKey"]) ?? rule.merchantKey
            rule.categoryRaw = category.rawValue
            rule.createdAt = C.date(f["createdAt"]) ?? rule.createdAt
            lookup.set(.rules, id: id, rule)

        case .reminders:
            let r: PaymentReminder
            if let existing = lookup.index(.reminders)[id] as? PaymentReminder {
                r = existing
            } else {
                r = PaymentReminder(title: "", dueDate: .now)
                context.insert(r)
            }
            r.title = C.string(f["title"]) ?? ""
            r.amount = C.money(f["amount"])
            r.currencyCode = C.string(f["currencyCode"]) ?? CurrencyCodes.uah
            r.dueDate = C.date(f["dueDate"]) ?? r.dueDate
            r.repeatRaw = C.string(f["repeat"]) ?? ReminderRepeat.none.rawValue
            r.isEnabled = C.bool(f["isEnabled"]) ?? true
            r.notificationId = C.string(f["notificationId"]) ?? id
            lookup.set(.reminders, id: id, r)
            let info = NotificationScheduler.info(for: r)
            Task { await NotificationScheduler.schedule(info) }

        case .bills:
            let b: BillSplit
            if let existing = lookup.index(.bills)[id] as? BillSplit {
                b = existing
            } else {
                b = BillSplit(title: "", total: 0, currencyCode: CurrencyCodes.uah)
                context.insert(b)
            }
            b.title = C.string(f["title"]) ?? ""
            b.total = C.money(f["total"]) ?? 0
            b.currencyCode = C.string(f["currencyCode"]) ?? CurrencyCodes.uah
            b.date = C.date(f["date"]) ?? b.date
            b.paidByMe = C.bool(f["paidByMe"]) ?? true
            b.payerName = C.string(f["payerName"]) ?? ""
            b.remoteId = C.string(f["remoteId"])
            b.friendUid = C.string(f["friendUid"])
            b.remoteStatus = C.string(f["remoteStatus"])
            if b.remoteId == nil { b.syncId = id }
            for old in b.shares { context.delete(old) }
            for s in (f["shares"] as? [[String: Any]]) ?? [] {
                let share = SplitShare(personName: C.string(s["personName"]) ?? "", amount: C.money(s["amount"]) ?? 0,
                                       isMe: C.bool(s["isMe"]) ?? false, isSettled: C.bool(s["isSettled"]) ?? false)
                share.bill = b
                context.insert(share)
            }
            lookup.set(.bills, id: id, b)

        case .snapshots:
            guard let month = C.date(f["month"]) else { return false }
            let s: BalanceSnapshot
            if let existing = lookup.index(.snapshots)[id] as? BalanceSnapshot {
                s = existing
            } else {
                s = BalanceSnapshot(month: month, total: 0, baseCurrency: CurrencyCodes.uah)
                context.insert(s)
            }
            s.month = month
            s.total = C.money(f["total"]) ?? 0
            s.assets = C.money(f["assets"]) ?? 0
            s.baseCurrency = C.string(f["baseCurrency"]) ?? CurrencyCodes.uah
            s.takenAt = C.date(f["takenAt"]) ?? s.takenAt
            lookup.set(.snapshots, id: id, s)

        case .privateDocs:
            if id == "settings" {
                let defaults = UserDefaults.standard
                for key in Self.syncedStringSettings { if let v = C.string(f[Self.field(key)]) { defaults.set(v, forKey: key) } }
                for key in Self.syncedIntSettings { if let v = C.int(f[Self.field(key)]) { defaults.set(v, forKey: key) } }
                for key in Self.syncedBoolSettings { if let v = C.bool(f[Self.field(key)]) { defaults.set(v, forKey: key) } }
            } else if id == "secrets" {
                let hadToken = KeychainStore.get(.monobankToken) != nil
                if let token = C.string(f["monobankToken"]) { KeychainStore.set(token, for: .monobankToken) } else { KeychainStore.delete(.monobankToken) }
                if let key = C.string(f["anthropicKey"]) { KeychainStore.set(key, for: .anthropicKey) } else { KeychainStore.delete(.anthropicKey) }
                secretsRevision += 1
                if !hadToken, KeychainStore.get(.monobankToken) != nil, isReady {
                    Task { await AppServices.shared.refreshAll(includeMonobank: true) }
                }
            }
        }
        return true
    }

    // MARK: Helpers

    /// Lazily built id → record maps for one batch of remote changes.
    private final class Lookup {
        unowned let service: SyncService
        let context: ModelContext
        private var indexes: [Kind: [String: any PersistentModel]] = [:]

        init(service: SyncService, context: ModelContext) {
            self.service = service
            self.context = context
        }

        @MainActor
        func index(_ kind: Kind) -> [String: any PersistentModel] {
            if let cached = indexes[kind] { return cached }
            func all<T: PersistentModel>(_ type: T.Type) -> [T] { (try? context.fetch(FetchDescriptor<T>())) ?? [] }
            var map: [String: any PersistentModel] = [:]
            switch kind {
            case .accounts: for a in all(Account.self) { map[service.key(a)] = a }
            case .transactions: for t in all(TransactionRecord.self) { map[service.key(t)] = t }
            case .assets: for a in all(Asset.self) { map[a.id.uuidString] = a }
            case .heldFunds: for f in all(HeldFund.self) { map[f.id.uuidString] = f }
            case .rules: for r in all(MerchantRule.self) { map[service.key(r)] = r }
            case .reminders: for r in all(PaymentReminder.self) { map[SyncCodec.documentId(r.notificationId)] = r }
            case .bills: for b in all(BillSplit.self) { map[service.key(b)] = b }
            case .snapshots: for s in all(BalanceSnapshot.self) { map[service.key(s)] = s }
            case .privateDocs: break
            }
            indexes[kind] = map
            return map
        }

        @MainActor
        func set(_ kind: Kind, id: String, _ object: any PersistentModel) {
            _ = index(kind)
            indexes[kind]?[id] = object
        }

        @MainActor
        func remove(_ kind: Kind, id: String) {
            _ = index(kind)
            indexes[kind]?[id] = nil
        }
    }

    private static func describe(_ error: Error?) -> String {
        guard let error else { return "Невідома помилка синхронізації." }
        let nsError = error as NSError
        if nsError.domain == FirestoreErrorDomain, nsError.code == FirestoreErrorCode.Code.permissionDenied.rawValue {
            return "Немає доступу до хмари: опублікуйте оновлені правила Firestore (див. README)."
        }
        return error.localizedDescription
    }
}

/// What was last synced, per account: fingerprints of records and download cursors.
struct SyncState: Codable {
    var hashes: [String: String] = [:]
    var cursors: [String: Double] = [:]

    private static func url(uid: String) -> URL {
        URL.applicationSupportDirectory.appending(path: "sync-\(uid).json")
    }

    static func load(uid: String) -> SyncState {
        guard let data = try? Data(contentsOf: url(uid: uid)),
              let state = try? JSONDecoder().decode(SyncState.self, from: data) else { return SyncState() }
        return state
    }

    func save(uid: String) {
        try? FileManager.default.createDirectory(at: URL.applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.url(uid: uid), options: .atomic)
    }
}
