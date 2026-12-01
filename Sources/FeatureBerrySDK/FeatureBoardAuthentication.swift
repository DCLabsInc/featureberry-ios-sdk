#if canImport(SwiftUI) && canImport(UIKit) && canImport(AuthenticationServices) && canImport(ReplayKit)
import AuthenticationServices
import CryptoKit
import Observation
import Security
import SwiftUI

protocol FeatureBoardSessionStoring {
    func read() throws -> FeatureBoardDiscussionSession?
    func write(_ session: FeatureBoardDiscussionSession) throws
    func clear() throws
}

private struct FeatureBoardKeychainSessionStore: FeatureBoardSessionStoring {
    private let account: String

    init(configuration: FeatureBoardConfiguration) {
        let scope = [configuration.baseURL.absoluteString, configuration.appShortName, configuration.apiKey]
            .map { "\($0.utf8.count):\($0)" }.joined()
        account = SHA256.hash(data: Data(scope.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private var query: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "com.featureberry.sdk.discussion",
            kSecAttrAccount as String: account
        ]
    }

    func read() throws -> FeatureBoardDiscussionSession? {
        var attributes = query
        attributes[kSecReturnData as String] = true
        attributes[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(attributes as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw FeatureBoardDiscussionError.keychain(status) }
        guard let data = result as? Data else { throw FeatureBoardDiscussionError.invalidSession }
        return try JSONDecoder().decode(FeatureBoardDiscussionSession.self, from: data)
    }

    func write(_ session: FeatureBoardDiscussionSession) throws {
        let data = try JSONEncoder().encode(session)
        let updates: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, updates as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = query
            attributes[kSecValueData as String] = data
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            let addStatus = SecItemAdd(attributes as CFDictionary, nil)
            guard addStatus == errSecSuccess else { throw FeatureBoardDiscussionError.keychain(addStatus) }
        } else if status != errSecSuccess {
            throw FeatureBoardDiscussionError.keychain(status)
        }
    }

    func clear() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw FeatureBoardDiscussionError.keychain(status)
        }
    }
}

@MainActor
@Observable
final class FeatureBoardAuthentication {
    let configuration: FeatureBoardConfiguration
    private(set) var session: FeatureBoardDiscussionSession?
    private(set) var errorMessage: String?
    private let store: any FeatureBoardSessionStoring

    init(configuration: FeatureBoardConfiguration, store: (any FeatureBoardSessionStoring)? = nil) {
        self.configuration = configuration
        self.store = store ?? FeatureBoardKeychainSessionStore(configuration: configuration)
        do {
            session = try self.store.read()
            if let session, session.expiresAt <= Date() { try clearSession() }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    var validSession: FeatureBoardDiscussionSession? {
        guard let session, session.expiresAt > Date() else { return nil }
        return session
    }

    func authenticate(identityToken: String, nonce: String) async throws {
        let result = try await FeatureBoardDiscussionClient(configuration: configuration)
            .authenticate(identityToken: identityToken, nonce: nonce)
        try storeSession(result)
    }

    func storeSession(_ result: FeatureBoardDiscussionSession) throws {
        try store.write(result)
        session = result
        errorMessage = nil
    }

    func handle(_ error: Error) -> String {
        guard let apiError = error as? FeatureBerryError, apiError.statusCode == 401 else {
            return error.localizedDescription
        }
        do {
            try clearSession()
            return "Your sign-in has expired. Please sign in again."
        } catch {
            return error.localizedDescription
        }
    }

    private func clearSession() throws {
        session = nil
        try store.clear()
    }
}

@MainActor
struct FeatureBoardAuthenticatedSignIn: View {
    let authentication: FeatureBoardAuthentication
    let onSuccess: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var nonce: String?
    @State private var message: String?
    @State private var isSigningIn = false

    var body: some View {
        VStack(spacing: 20) {
            Text("Sign in to 🍓FeatureBerry").font(.title2.bold())
            Text("Sign in to see your bug reports and participate in discussions.")
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
            if let nonce {
                SignInWithAppleButton(.signIn) { request in
                    request.requestedScopes = [.email]
                    request.nonce = SHA256.hash(data: Data(nonce.utf8))
                        .map { String(format: "%02x", $0) }.joined()
                } onCompletion: { result in
                    switch result {
                    case let .success(authorization):
                        guard let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
                              let data = credential.identityToken,
                              let identityToken = String(data: data, encoding: .utf8) else {
                            message = "Apple did not provide an identity token. Try signing in again."
                            makeNonce()
                            return
                        }
                        isSigningIn = true
                        Task {
                            do {
                                try await authentication.authenticate(identityToken: identityToken, nonce: nonce)
                                onSuccess()
                                dismiss()
                            } catch {
                                message = error.localizedDescription
                                makeNonce()
                            }
                            isSigningIn = false
                        }
                    case let .failure(error):
                        message = error.localizedDescription
                        makeNonce()
                    }
                }
                .signInWithAppleButtonStyle(.black)
                .frame(height: 50)
                .disabled(isSigningIn)
            } else {
                Button("Retry") { makeNonce() }
            }
            Button("Cancel") { dismiss() }
            if let message {
                Text(message).font(.footnote).foregroundStyle(.red)
            }
        }
        .padding(24)
        .onAppear { makeNonce() }
    }

    private func makeNonce() {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        guard status == errSecSuccess else {
            nonce = nil
            message = FeatureBoardDiscussionError.keychain(status).localizedDescription
            return
        }
        nonce = Data(bytes).base64EncodedString()
    }
}
#endif
