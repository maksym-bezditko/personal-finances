import SwiftUI

/// Friends: add by email, accept/decline incoming requests, cancel outgoing ones.
struct FriendsView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(FriendsService.self) private var friends
    @Environment(AuthService.self) private var auth

    @State private var email = ""
    @State private var isSending = false
    @State private var sentTo: String?
    @State private var removing: FriendsService.Friend?

    var body: some View {
        NavigationStack {
            List {
                if auth.profile == nil {
                    Section {
                        Label("Увійдіть в акаунт (Налаштування → Акаунт), щоб додавати друзів і ділити витрати з ними.",
                              systemImage: "person.crop.circle.badge.exclamationmark")
                    }
                } else {
                    Section {
                        HStack {
                            TextField("Email друга", text: $email)
                                .keyboardType(.emailAddress)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Button {
                                Task {
                                    isSending = true
                                    await friends.sendRequest(toEmail: email)
                                    if friends.errorMessage == nil {
                                        sentTo = email
                                        email = ""
                                    }
                                    isSending = false
                                }
                            } label: {
                                if isSending { ProgressView() } else { Text("Надіслати") }
                            }
                            .disabled(!email.contains("@") || isSending)
                        }
                    } header: {
                        Text("Додати друга")
                    } footer: {
                        if let error = friends.errorMessage {
                            Text(error).foregroundStyle(.red)
                        } else if let sentTo {
                            Text("Запит надіслано на \(sentTo).")
                        } else {
                            Text("Друг має бути зареєстрований у застосунку з цим email.")
                        }
                    }

                    if !friends.incomingRequests.isEmpty {
                        Section("Вхідні запити") {
                            ForEach(friends.incomingRequests) { request in
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(request.fromName).font(.headline)
                                    Text(request.fromEmail).font(.caption).foregroundStyle(.secondary)
                                    HStack {
                                        Button("Прийняти") { Task { await friends.accept(request) } }
                                            .buttonStyle(.borderedProminent)
                                        Button("Відхилити", role: .destructive) { Task { await friends.reject(request) } }
                                            .buttonStyle(.bordered)
                                    }
                                }
                                .padding(.vertical, 4)
                            }
                        }
                    }

                    if !friends.outgoingRequests.isEmpty {
                        Section("Надіслані запити") {
                            ForEach(friends.outgoingRequests) { request in
                                HStack {
                                    VStack(alignment: .leading) {
                                        Text(request.toName)
                                        Text(request.toEmail).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer()
                                    Text(request.status == "rejected" ? "Відхилено" : "Очікує")
                                        .font(.caption)
                                        .foregroundStyle(request.status == "rejected" ? .red : .secondary)
                                }
                                .swipeActions {
                                    Button(request.status == "rejected" ? "Прибрати" : "Скасувати", role: .destructive) {
                                        Task { await friends.cancel(request) }
                                    }
                                }
                            }
                        }
                    }

                    Section("Друзі") {
                        if friends.friends.isEmpty {
                            Text("Поки немає друзів").foregroundStyle(.secondary)
                        }
                        ForEach(friends.friends) { friend in
                            HStack {
                                Image(systemName: "person.crop.circle.fill").foregroundStyle(Color.accentColor).font(.title2)
                                VStack(alignment: .leading) {
                                    Text(friend.name)
                                    Text(friend.email).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                            .swipeActions {
                                Button("Видалити", role: .destructive) { removing = friend }
                            }
                        }
                    }
                }
            }
            .navigationTitle("Друзі")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Готово") { dismiss() } }
            .confirmationDialog("Видалити \(removing?.name ?? "") з друзів?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), titleVisibility: .visible) {
                Button("Видалити", role: .destructive) {
                    if let friend = removing { Task { await friends.remove(friend) } }
                }
            }
        }
    }
}
