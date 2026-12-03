import SwiftUI

struct AuthView: View {
    @Environment(AuthService.self) private var auth
    @AppStorage("auth.offline") private var offline = false

    @State private var isSignUp = false
    @State private var name = ""
    @State private var email = ""
    @State private var password = ""

    private var canSubmit: Bool {
        email.contains("@") && password.count >= 6 && (!isSignUp || !name.trimmingCharacters(in: .whitespaces).isEmpty)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    VStack(spacing: 8) {
                        Image(systemName: "hryvniasign.circle.fill")
                            .font(.system(size: 64))
                            .foregroundStyle(Color.accentColor)
                        Text("Фінанси").font(.largeTitle.bold())
                        Text("Відстежуйте витрати, діліть рахунки з друзями й бачте всі свої гроші в одному місці.")
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.top, 32)

                    if !AuthService.isConfigured {
                        Label("Акаунти ще не налаштовані: додайте GoogleService-Info.plist зі свого проєкту Firebase (див. README).",
                              systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .padding()
                            .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
                    }

                    VStack(spacing: 12) {
                        Picker("", selection: $isSignUp) {
                            Text("Вхід").tag(false)
                            Text("Реєстрація").tag(true)
                        }
                        .pickerStyle(.segmented)

                        if isSignUp {
                            TextField("Ваше ім'я", text: $name)
                                .textContentType(.name)
                                .fieldStyle()
                        }
                        TextField("Email", text: $email)
                            .textContentType(.emailAddress)
                            .keyboardType(.emailAddress)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .fieldStyle()
                        SecureField("Пароль (від 6 символів)", text: $password)
                            .textContentType(isSignUp ? .newPassword : .password)
                            .fieldStyle()

                        Button {
                            Task {
                                if isSignUp {
                                    await auth.signUp(name: name, email: email, password: password)
                                } else {
                                    await auth.signIn(email: email, password: password)
                                }
                            }
                        } label: {
                            Group {
                                if auth.isWorking { ProgressView() } else { Text(isSignUp ? "Створити акаунт" : "Увійти") }
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(!canSubmit || auth.isWorking)

                        if !isSignUp {
                            Button("Забули пароль?") { Task { await auth.sendPasswordReset(email: email) } }
                                .font(.footnote)
                                .disabled(!email.contains("@"))
                        }
                    }

                    HStack {
                        Rectangle().frame(height: 1).foregroundStyle(.quaternary)
                        Text("або").foregroundStyle(.secondary)
                        Rectangle().frame(height: 1).foregroundStyle(.quaternary)
                    }

                    Button {
                        Task { await auth.signInWithGoogle() }
                    } label: {
                        Label("Увійти через Google", systemImage: "g.circle.fill")
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 6)
                    }
                    .buttonStyle(.bordered)
                    .disabled(auth.isWorking)

                    if let message = auth.errorMessage {
                        Text(message).font(.footnote).foregroundStyle(.red).multilineTextAlignment(.center)
                    }

                    Button("Продовжити без акаунта") { offline = true }
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                    Text("Без акаунта працює все, крім друзів і спільних витрат.")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                .padding(24)
            }
        }
    }
}

private extension View {
    func fieldStyle() -> some View {
        padding(12).background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
    }
}
