import Foundation
import AuthenticationServices
import CryptoKit
import Security
import UIKit
import ILTimesheetCore

public struct StoredOAuthTokens: Codable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var expiresAt: Date
    public var email: String?
}

public enum OAuthError: LocalizedError {
    case missingClientID
    case cancelled
    case invalidCallback
    case tokenExchangeFailed(String)
    case notSignedIn

    public var errorDescription: String? {
        switch self {
        case .missingClientID:
            return "Chưa cấu hình Google OAuth Client ID (iOS) trong Cài đặt."
        case .cancelled:
            return "Đã hủy đăng nhập Google."
        case .invalidCallback:
            return "Không nhận được mã xác thực từ Google."
        case .tokenExchangeFailed(let msg):
            return "Không thể đổi mã xác thực Google: \(msg)"
        case .notSignedIn:
            return "Chưa đăng nhập tài khoản Google."
        }
    }
}

/// Native OAuth 2.0 PKCE authentication manager using ASWebAuthenticationSession + iOS Keychain.
/// Zero third-party SDKs, zero embedded client secrets or privileged keys.
@MainActor
final class GoogleOAuthManager: NSObject, ObservableObject, AccessTokenProvider, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var isSignedIn: Bool = false
    @Published private(set) var signedInEmail: String?
    @Published var clientID: String {
        didSet {
            UserDefaults.standard.set(clientID.trimmingCharacters(in: .whitespacesAndNewlines), forKey: Self.clientIDDefaultsKey)
        }
    }

    private static let keychainService = "com.dtadptvl.iltimesheet.googleoauth"
    private static let keychainAccount = "owner_tokens"
    private static let clientIDDefaultsKey = "il_timesheet_google_oauth_client_id"

    private let scopes = [
        "https://www.googleapis.com/auth/spreadsheets",
        "https://www.googleapis.com/auth/drive.file",
        "openid",
        "email"
    ].joined(separator: " ")

    private var activeSession: ASWebAuthenticationSession?

    override init() {
        let savedClientID = UserDefaults.standard.string(forKey: Self.clientIDDefaultsKey)
        let bundleClientID = (Bundle.main.object(forInfoDictionaryKey: "ILGoogleOAuthClientID") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let initial = (savedClientID?.isEmpty == false ? savedClientID : bundleClientID) ?? ""
        self.clientID = initial.hasPrefix("$(") ? "" : initial
        super.init()
        reloadFromKeychain()
    }

    var isConfigured: Bool {
        !clientID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    private func reversedClientScheme(for clientID: String) -> String {
        let trimmed = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: ".").reversed()
        return parts.joined(separator: ".")
    }

    func reloadFromKeychain() {
        if let tokens = loadTokensFromKeychain() {
            isSignedIn = true
            signedInEmail = tokens.email
        } else {
            isSignedIn = false
            signedInEmail = nil
        }
    }

    func signIn() async throws {
        let trimmedClientID = clientID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedClientID.isEmpty else {
            throw OAuthError.missingClientID
        }

        let scheme = reversedClientScheme(for: trimmedClientID)
        let redirectURI = "\(scheme):/oauthredirect"
        let verifier = generateCodeVerifier()
        let challenge = generateCodeChallenge(from: verifier)

        var comps = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        comps.queryItems = [
            URLQueryItem(name: "client_id", value: trimmedClientID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scopes),
            URLQueryItem(name: "code_challenge", value: challenge),
            URLQueryItem(name: "code_challenge_method", value: "S256"),
            URLQueryItem(name: "access_type", value: "offline"),
            URLQueryItem(name: "prompt", value: "consent")
        ]

        guard let authURL = comps.url else {
            throw OAuthError.invalidCallback
        }

        let callbackURL: URL = try await withCheckedThrowingContinuation { continuation in
            let session = ASWebAuthenticationSession(url: authURL, callbackURLScheme: scheme) { url, error in
                if let err = error as? ASWebAuthenticationSessionError, err.code == .canceledLogin {
                    continuation.resume(throwing: OAuthError.cancelled)
                    return
                }
                if let error {
                    continuation.resume(throwing: error)
                    return
                }
                guard let url else {
                    continuation.resume(throwing: OAuthError.invalidCallback)
                    return
                }
                continuation.resume(returning: url)
            }
            session.presentationContextProvider = self
            session.prefersEphemeralWebBrowserSession = false
            self.activeSession = session
            session.start()
        }

        guard let queryItems = URLComponents(url: callbackURL, resolvingAgainstBaseURL: false)?.queryItems,
              let code = queryItems.first(where: { $0.name == "code" })?.value else {
            throw OAuthError.invalidCallback
        }

        var tokens = try await exchangeCodeForTokens(
            code: code,
            verifier: verifier,
            clientID: trimmedClientID,
            redirectURI: redirectURI
        )
        tokens.email = await fetchUserEmail(accessToken: tokens.accessToken)
        saveTokensToKeychain(tokens)
        isSignedIn = true
        signedInEmail = tokens.email
    }

    func signOut() {
        deleteTokensFromKeychain()
        isSignedIn = false
        signedInEmail = nil
    }

    nonisolated func validAccessToken() async throws -> String {
        let (tokens, currentClientID) = await MainActor.run {
            (self.loadTokensFromKeychain(), self.clientID.trimmingCharacters(in: .whitespacesAndNewlines))
        }
        guard var current = tokens else {
            throw OAuthError.notSignedIn
        }
        // Return cached token if still valid for > 60 seconds
        if current.expiresAt.timeIntervalSinceNow > 60 {
            return current.accessToken
        }
        guard let refreshToken = current.refreshToken, !refreshToken.isEmpty, !currentClientID.isEmpty else {
            throw OAuthError.notSignedIn
        }

        let refreshed = try await refreshAccessToken(refreshToken: refreshToken, clientID: currentClientID)
        current.accessToken = refreshed.accessToken
        current.expiresAt = refreshed.expiresAt
        if let newRefresh = refreshed.refreshToken, !newRefresh.isEmpty {
            current.refreshToken = newRefresh
        }
        await MainActor.run {
            self.saveTokensToKeychain(current)
            self.isSignedIn = true
        }
        return current.accessToken
    }

    // MARK: - Presentation Context

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        if let keyWindow = scenes.flatMap(\.windows).first(where: \.isKeyWindow) {
            return keyWindow
        }
        return scenes.first?.windows.first ?? ASPresentationAnchor()
    }

    // MARK: - Token Requests

    private func exchangeCodeForTokens(
        code: String,
        verifier: String,
        clientID: String,
        redirectURI: String
    ) async throws -> StoredOAuthTokens {
        let params = [
            "client_id": clientID,
            "code": code,
            "code_verifier": verifier,
            "grant_type": "authorization_code",
            "redirect_uri": redirectURI
        ]
        return try await performTokenEndpoint(params: params)
    }

    private nonisolated func refreshAccessToken(refreshToken: String, clientID: String) async throws -> StoredOAuthTokens {
        let params = [
            "client_id": clientID,
            "refresh_token": refreshToken,
            "grant_type": "refresh_token"
        ]
        return try await performTokenEndpoint(params: params)
    }

    private nonisolated func performTokenEndpoint(params: [String: String]) async throws -> StoredOAuthTokens {
        var request = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let encoded = params.map { key, value in
            let k = key.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? key
            let v = value.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? value
            return "\(k)=\(v)"
        }.joined(separator: "&")
        request.httpBody = Data(encoded.utf8)

        let (data, response) = try await URLSession.shared.data(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else {
            let msg = String(data: data, encoding: .utf8) ?? "HTTP error"
            throw OAuthError.tokenExchangeFailed(msg)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let accessToken = json["access_token"] as? String else {
            throw OAuthError.tokenExchangeFailed("Thiếu access_token.")
        }
        let expiresIn = (json["expires_in"] as? Double) ?? 3500
        let refreshToken = json["refresh_token"] as? String
        return StoredOAuthTokens(
            accessToken: accessToken,
            refreshToken: refreshToken,
            expiresAt: Date().addingTimeInterval(expiresIn),
            email: nil
        )
    }

    private func fetchUserEmail(accessToken: String) async -> String? {
        var req = URLRequest(url: URL(string: "https://www.googleapis.com/oauth2/v3/userinfo")!)
        req.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await URLSession.shared.data(for: req),
              let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return json["email"] as? String
    }

    // MARK: - PKCE Helpers

    private func generateCodeVerifier() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return base64URL(Data(bytes))
    }

    private func generateCodeChallenge(from verifier: String) -> String {
        let digest = SHA256.hash(data: Data(verifier.utf8))
        return base64URL(Data(digest))
    }

    private func base64URL(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    // MARK: - Keychain Storage

    private func saveTokensToKeychain(_ tokens: StoredOAuthTokens) {
        guard let data = try? JSONEncoder().encode(tokens) else { return }
        deleteTokensFromKeychain()
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
            kSecValueData as String: data
        ]
        SecItemAdd(query as CFDictionary, nil)
    }

    private func loadTokensFromKeychain() -> StoredOAuthTokens? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return try? JSONDecoder().decode(StoredOAuthTokens.self, from: data)
    }

    private func deleteTokensFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.keychainService,
            kSecAttrAccount as String: Self.keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
