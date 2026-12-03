import Foundation
import Observation
import SwiftData
import FirebaseFirestore

/// Friends, friend requests and splits shared between app users (Firestore).
///
/// Collections:
/// - `users/{uid}`                    public profile: displayName, email, emailLower
/// - `friendRequests/{from_to}`       fromUid, toUid, names, emails, status (pending/accepted/rejected)
/// - `friendships/{uidA_uidB}`        members [a, b], names {uid: name}, since
/// - `sharedSplits/{id}`              members, creator/debtor, title, total, owed, status (pending/accepted/rejected/settled)
@MainActor
@Observable
final class FriendsService {
    struct Friend: Identifiable, Hashable {
        var id: String { uid }
        var uid: String
        var name: String
        var email: String
    }

    struct FriendRequest: Identifiable, Hashable {
        var id: String
        var fromUid: String
        var fromName: String
        var fromEmail: String
        var toUid: String
        var toName: String
        var toEmail: String
        var status: String
        var createdAt: Date
    }

    struct SharedSplit: Identifiable, Hashable {
        var id: String
        var creatorUid: String
        var creatorName: String
        var debtorUid: String
        var debtorName: String
        var title: String
        var total: Decimal
        var owed: Decimal
        var currencyCode: String
        /// Creator's share in percent when split by ratio; nil for a custom amount.
        var creatorPercent: Int?
        var status: String
        var date: Date

        var splitDescription: String {
            if let creatorPercent { return "\(creatorPercent)/\(100 - creatorPercent)" }
            return "власна сума"
        }
    }

    private(set) var friends: [Friend] = []
    private(set) var incomingRequests: [FriendRequest] = []
    private(set) var outgoingRequests: [FriendRequest] = []
    private(set) var splits: [SharedSplit] = []
    private(set) var isActive = false
    var errorMessage: String?

    private var me: AuthService.Profile?
    private var listeners: [ListenerRegistration] = []
    private var modelContext: ModelContext?
    private var seenIncoming: Set<String>?
    private var seenSplits: [String: String]?
    private var seenOutgoingStatus: [String: String]?

    private var db: Firestore { Firestore.firestore() }

    var pendingIncomingSplits: [SharedSplit] {
        guard let me else { return [] }
        return splits.filter { $0.debtorUid == me.uid && $0.status == "pending" }
    }

    var badgeCount: Int { incomingRequests.count + pendingIncomingSplits.count }

    // MARK: - Lifecycle

    func start(profile: AuthService.Profile, context: ModelContext) {
        guard me?.uid != profile.uid else { return }
        stop()
        me = profile
        modelContext = context
        isActive = true
        let uid = profile.uid

        listeners.append(db.collection("friendRequests").whereField("toUid", isEqualTo: uid).addSnapshotListener { [weak self] snap, _ in
            Task { @MainActor in self?.handleIncoming(snap) }
        })
        listeners.append(db.collection("friendRequests").whereField("fromUid", isEqualTo: uid).addSnapshotListener { [weak self] snap, _ in
            Task { @MainActor in self?.handleOutgoing(snap) }
        })
        listeners.append(db.collection("friendships").whereField("members", arrayContains: uid).addSnapshotListener { [weak self] snap, _ in
            Task { @MainActor in self?.handleFriendships(snap) }
        })
        listeners.append(db.collection("sharedSplits").whereField("members", arrayContains: uid).addSnapshotListener { [weak self] snap, _ in
            Task { @MainActor in self?.handleSplits(snap) }
        })
    }

    func stop() {
        listeners.forEach { $0.remove() }
        listeners = []
        me = nil
        friends = []
        incomingRequests = []
        outgoingRequests = []
        splits = []
        seenIncoming = nil
        seenSplits = nil
        seenOutgoingStatus = nil
        isActive = false
    }

    // MARK: - Friend requests

    func sendRequest(toEmail email: String) async {
        guard let me else { return }
        errorMessage = nil
        let normalized = email.trimmingCharacters(in: .whitespaces).lowercased()
        guard normalized != me.email.lowercased() else {
            errorMessage = "Це ваш власний email."
            return
        }
        do {
            let found = try await db.collection("users").whereField("emailLower", isEqualTo: normalized).limit(to: 1).getDocuments()
            guard let doc = found.documents.first else {
                errorMessage = "Користувача з \(email) ще немає в застосунку. Попросіть друга спочатку зареєструватися."
                return
            }
            let toUid = doc.documentID
            if friends.contains(where: { $0.uid == toUid }) {
                errorMessage = "Ви вже друзі."
                return
            }
            if let reverse = incomingRequests.first(where: { $0.fromUid == toUid }) {
                await accept(reverse)
                return
            }
            try await db.collection("friendRequests").document("\(me.uid)_\(toUid)").setData([
                "fromUid": me.uid, "fromName": me.displayName, "fromEmail": me.email,
                "toUid": toUid, "toName": doc.get("displayName") as? String ?? normalized, "toEmail": normalized,
                "status": "pending", "createdAt": FieldValue.serverTimestamp(),
            ])
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func accept(_ request: FriendRequest) async {
        guard let me else { return }
        let pair = [request.fromUid, me.uid].sorted()
        let batch = db.batch()
        batch.updateData(["status": "accepted", "respondedAt": FieldValue.serverTimestamp()],
                         forDocument: db.collection("friendRequests").document(request.id))
        batch.setData([
            "members": pair,
            "names": [request.fromUid: request.fromName, me.uid: me.displayName],
            "emails": [request.fromUid: request.fromEmail, me.uid: me.email],
            "requestId": request.id,
            "since": FieldValue.serverTimestamp(),
        ], forDocument: db.collection("friendships").document(pair.joined(separator: "_")))
        await commit(batch)
    }

    func reject(_ request: FriendRequest) async {
        await run {
            try await self.db.collection("friendRequests").document(request.id)
                .updateData(["status": "rejected", "respondedAt": FieldValue.serverTimestamp()])
        }
    }

    func cancel(_ request: FriendRequest) async {
        await run { try await self.db.collection("friendRequests").document(request.id).delete() }
    }

    func remove(_ friend: Friend) async {
        guard let me else { return }
        let pair = [friend.uid, me.uid].sorted().joined(separator: "_")
        await run { try await self.db.collection("friendships").document(pair).delete() }
    }

    // MARK: - Shared splits

    /// Asks `friend` to pay back `owed`. Returns the Firestore id.
    func sendSplit(to friend: Friend, title: String, total: Decimal, owed: Decimal, currency: String,
                   creatorPercent: Int?, date: Date) async -> String? {
        guard let me else { return nil }
        let ref = db.collection("sharedSplits").document()
        var data: [String: Any] = [
            "members": [me.uid, friend.uid],
            "creatorUid": me.uid, "creatorName": me.displayName,
            "debtorUid": friend.uid, "debtorName": friend.name,
            "title": title, "total": "\(total)", "owed": "\(owed)", "currency": currency,
            "status": "pending", "date": Timestamp(date: date), "createdAt": FieldValue.serverTimestamp(),
        ]
        if let creatorPercent { data["creatorPercent"] = creatorPercent }
        do {
            try await ref.setData(data)
            return ref.documentID
        } catch {
            errorMessage = error.localizedDescription
            return nil
        }
    }

    func respond(to split: SharedSplit, accept: Bool) async {
        await run {
            try await self.db.collection("sharedSplits").document(split.id)
                .updateData(["status": accept ? "accepted" : "rejected", "respondedAt": FieldValue.serverTimestamp()])
        }
    }

    func markSettled(_ split: SharedSplit) async {
        await run {
            try await self.db.collection("sharedSplits").document(split.id)
                .updateData(["status": "settled", "settledAt": FieldValue.serverTimestamp()])
        }
    }

    func markSettled(remoteId: String) async {
        await run {
            try await self.db.collection("sharedSplits").document(remoteId)
                .updateData(["status": "settled", "settledAt": FieldValue.serverTimestamp()])
        }
    }

    // MARK: - Snapshot handling

    private func handleIncoming(_ snapshot: QuerySnapshot?) {
        guard let snapshot else { return }
        let all = snapshot.documents.compactMap(Self.request)
        incomingRequests = all.filter { $0.status == "pending" }.sorted { $0.createdAt > $1.createdAt }
        let ids = Set(incomingRequests.map(\.id))
        if let seen = seenIncoming {
            for request in incomingRequests where !seen.contains(request.id) {
                Task { await NotificationScheduler.postSocial(id: "friend-\(request.id)", title: "Новий запит у друзі",
                                                              body: "\(request.fromName) (\(request.fromEmail)) хоче ділити з вами витрати.") }
            }
        }
        seenIncoming = ids
    }

    private func handleOutgoing(_ snapshot: QuerySnapshot?) {
        guard let snapshot else { return }
        let all = snapshot.documents.compactMap(Self.request)
        outgoingRequests = all.filter { $0.status != "accepted" }.sorted { $0.createdAt > $1.createdAt }
        let statuses = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0.status) })
        if let seen = seenOutgoingStatus {
            for request in all where seen[request.id] == "pending" && request.status != "pending" {
                let accepted = request.status == "accepted"
                Task { await NotificationScheduler.postSocial(
                    id: "friend-reply-\(request.id)",
                    title: accepted ? "Запит у друзі прийнято" : "Запит у друзі відхилено",
                    body: accepted ? "\(request.toName) тепер у ваших друзях." : "\(request.toName) відхиляє ваш запит.") }
            }
        }
        seenOutgoingStatus = statuses
    }

    private func handleFriendships(_ snapshot: QuerySnapshot?) {
        guard let snapshot, let me else { return }
        friends = snapshot.documents.compactMap { doc in
            guard let members = doc.get("members") as? [String], let other = members.first(where: { $0 != me.uid }) else { return nil }
            let names = doc.get("names") as? [String: String] ?? [:]
            let emails = doc.get("emails") as? [String: String] ?? [:]
            return Friend(uid: other, name: names[other] ?? "Друг", email: emails[other] ?? "")
        }
        .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    private func handleSplits(_ snapshot: QuerySnapshot?) {
        guard let snapshot, let me else { return }
        splits = snapshot.documents.compactMap(Self.split).sorted { $0.date > $1.date }
        let statuses = Dictionary(uniqueKeysWithValues: splits.map { ($0.id, $0.status) })

        if let seen = seenSplits {
            for split in splits {
                let previous = seen[split.id]
                if split.debtorUid == me.uid && previous == nil && split.status == "pending" {
                    Task { await NotificationScheduler.postSocial(
                        id: "split-\(split.id)", title: "\(split.creatorName) розділяє з вами витрату",
                        body: "\(split.title): ви винні \(split.owed.money(split.currencyCode)) (\(split.splitDescription)). Прийміть або відхиліть у застосунку.") }
                } else if split.creatorUid == me.uid && previous == "pending" && split.status != "pending" {
                    Task { await NotificationScheduler.postSocial(
                        id: "split-\(split.id)-\(split.status)", title: "Розділення: \(Self.statusWord(split.status))",
                        body: "\(split.debtorName): \(Self.statusWord(split.status)) «\(split.title)» (\(split.owed.money(split.currencyCode))).") }
                }
            }
        }
        seenSplits = statuses
        mirrorToLocalBills()
    }

    /// Keeps local `BillSplit` copies of splits I created in sync with Firestore status.
    private func mirrorToLocalBills() {
        guard let context = modelContext else { return }
        let bills = (try? context.fetch(FetchDescriptor<BillSplit>(predicate: #Predicate { $0.remoteId != nil }))) ?? []
        let byId = Dictionary(uniqueKeysWithValues: splits.map { ($0.id, $0) })
        for bill in bills {
            guard let id = bill.remoteId, let split = byId[id] else { continue }
            if bill.remoteStatus != split.status {
                bill.remoteStatus = split.status
                if split.status == "settled" {
                    bill.shares.forEach { $0.isSettled = true }
                }
            }
        }
        try? context.save()
    }

    // MARK: - Helpers

    private func run(_ work: @escaping () async throws -> Void) async {
        errorMessage = nil
        do { try await work() } catch { errorMessage = error.localizedDescription }
    }

    private func commit(_ batch: WriteBatch) async {
        await run { try await batch.commit() }
    }

    private static func statusWord(_ status: String) -> String {
        switch status {
        case "accepted": "прийнято"
        case "rejected": "відхилено"
        case "settled": "розраховано"
        default: status
        }
    }

    private static func request(_ doc: QueryDocumentSnapshot) -> FriendRequest? {
        let d = doc.data()
        guard let from = d["fromUid"] as? String, let to = d["toUid"] as? String else { return nil }
        return FriendRequest(
            id: doc.documentID, fromUid: from, fromName: d["fromName"] as? String ?? "",
            fromEmail: d["fromEmail"] as? String ?? "", toUid: to, toName: d["toName"] as? String ?? "",
            toEmail: d["toEmail"] as? String ?? "", status: d["status"] as? String ?? "pending",
            createdAt: (d["createdAt"] as? Timestamp)?.dateValue() ?? .now
        )
    }

    private static func split(_ doc: QueryDocumentSnapshot) -> SharedSplit? {
        let d = doc.data()
        guard let creator = d["creatorUid"] as? String, let debtor = d["debtorUid"] as? String else { return nil }
        return SharedSplit(
            id: doc.documentID, creatorUid: creator, creatorName: d["creatorName"] as? String ?? "",
            debtorUid: debtor, debtorName: d["debtorName"] as? String ?? "", title: d["title"] as? String ?? "",
            total: Decimal(string: d["total"] as? String ?? "") ?? 0, owed: Decimal(string: d["owed"] as? String ?? "") ?? 0,
            currencyCode: d["currency"] as? String ?? CurrencyCodes.uah, creatorPercent: d["creatorPercent"] as? Int,
            status: d["status"] as? String ?? "pending", date: (d["date"] as? Timestamp)?.dateValue() ?? .now
        )
    }
}
