import Foundation
import Observation
import UIKit
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore
import GoogleSignIn

/// Email/password and Google sign-in through Firebase Auth.
/// Firebase is only configured when `GoogleService-Info.plist` is in the app bundle; otherwise the app runs offline.
@MainActor
@Observable
final class AuthService {
    struct Profile: Equatable {
        var uid: String
        var email: String
        var displayName: String
    }

    static let isConfigured: Bool = Bundle.main.path(forResource: "GoogleService-Info", ofType: "plist") != nil

    private(set) var profile: Profile?
    private(set) var isWorking = false
    var errorMessage: String?

    private var listener: AuthStateDidChangeListenerHandle?

    static func configureFirebase() {
        guard isConfigured, FirebaseApp.app() == nil else { return }
        FirebaseApp.configure()
        if let clientID = FirebaseApp.app()?.options.clientID {
            GIDSignIn.sharedInstance.configuration = GIDConfiguration(clientID: clientID)
        }
    }

    func start() {
        guard Self.isConfigured, listener == nil else { return }
        listener = Auth.auth().addStateDidChangeListener { [weak self] _, user in
            Task { @MainActor in
                guard let self else { return }
                if let user {
                    let profile = Profile(uid: user.uid, email: user.email ?? "",
                                          displayName: user.displayName ?? user.email?.components(separatedBy: "@").first ?? "Я")
                    self.profile = profile
                    await self.upsertUserDocument(profile)
                } else {
                    self.profile = nil
                }
            }
        }
    }

    func signUp(name: String, email: String, password: String) async {
        await perform {
            let result = try await Auth.auth().createUser(withEmail: email, password: password)
            let change = result.user.createProfileChangeRequest()
            change.displayName = name
            try await change.commitChanges()
            try await result.user.reload()
            self.profile = Profile(uid: result.user.uid, email: email, displayName: name)
            await self.upsertUserDocument(self.profile!)
        }
    }

    func signIn(email: String, password: String) async {
        await perform { _ = try await Auth.auth().signIn(withEmail: email, password: password) }
    }

    func signInWithGoogle() async {
        await perform {
            guard let root = UIApplication.shared.connectedScenes
                .compactMap({ ($0 as? UIWindowScene)?.keyWindow?.rootViewController }).first else { return }
            let result = try await GIDSignIn.sharedInstance.signIn(withPresenting: root)
            guard let idToken = result.user.idToken?.tokenString else {
                throw NSError(domain: "Auth", code: 1, userInfo: [NSLocalizedDescriptionKey: "Google не повернув ID-токен."])
            }
            let credential = GoogleAuthProvider.credential(withIDToken: idToken, accessToken: result.user.accessToken.tokenString)
            _ = try await Auth.auth().signIn(with: credential)
        }
    }

    func sendPasswordReset(email: String) async {
        await perform { try await Auth.auth().sendPasswordReset(withEmail: email) }
        if errorMessage == nil { errorMessage = "Лист для скидання пароля надіслано на \(email)." }
    }

    func signOut() {
        guard Self.isConfigured else { return }
        try? Auth.auth().signOut()
        GIDSignIn.sharedInstance.signOut()
        profile = nil
    }

    private func perform(_ work: @escaping () async throws -> Void) async {
        guard Self.isConfigured else {
            errorMessage = "Firebase ще не налаштовано. Додайте GoogleService-Info.plist у застосунок (див. README)."
            return
        }
        isWorking = true
        errorMessage = nil
        defer { isWorking = false }
        do {
            try await work()
        } catch {
            if (error as NSError).code == GIDSignInError.canceled.rawValue, (error as NSError).domain == kGIDSignInErrorDomain { return }
            errorMessage = error.localizedDescription
        }
    }

    /// Public profile used for finding friends by email.
    private func upsertUserDocument(_ profile: Profile) async {
        try? await Firestore.firestore().collection("users").document(profile.uid).setData([
            "displayName": profile.displayName,
            "email": profile.email,
            "emailLower": profile.email.lowercased(),
            "updatedAt": FieldValue.serverTimestamp(),
        ], merge: true)
    }
}
