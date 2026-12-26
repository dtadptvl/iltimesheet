import Foundation
import Security
import UIKit
import ILTimesheetCore

/// Manages revocable device bearer-token authentication against the owner's self-hosted MiniPC backend.
/// - Bearer tokens are stored strictly in the iOS Keychain (`AfterFirstUnlockThisDeviceOnly`).
/// - Zero credentials are embedded in the IPA or committed to Git.
@MainActor
final class SelfHostedAuthManager: ObservableObject, BearerTokenProvider {
    @Published private(set) var isPaired: Bool = false
    @Published private(set) var deviceId: String?
    @Published private(set) var deviceName: String?
    @Published var serverBaseURLString: String {
        didSet {
            let trimmed = serverBaseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed != serverBaseURLString {
                serverBaseURLString = trimmed
                return
            }
            UserDefaults.standard.set(trimmed, forKey: Self.serverURLKey)
        }
    }

    private nonisolated static let keychainService = "com.dtadptvl.iltimesheet.selfhosted"
    private nonisolated static let keychainAccount = "device_bearer_token"
    private static let serverURLKey = "il_timesheet_server_base_url"
    private static let deviceIdKey = "il_timesheet_device_id"
    private static let deviceNameKey = "il_timesheet_device_name"
    private static let defaultProductionURL = "https://il.esma.eu.org"

    init() {
        let savedURL = UserDefaults.standard.string(forKey: Self.serverURLKey)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let bundleURL = (Bundle.main.object(forInfoDictionaryKey: "ILServerBaseURL") as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedBundleURL = (bundleURL?.isEmpty == false && bundleURL?.hasPrefix("$(") == false) ? bundleURL : nil
        self.serverBaseURLString = (savedURL?.isEmpty == false ? savedURL : nil) ?? resolvedBundleURL ?? Self.defaultProductionURL

        self.deviceId = UserDefaults.standard.string(forKey: Self.deviceIdKey)
        self.deviceName = UserDefaults.standard.string(forKey: Self.deviceNameKey)
        self.isPaired = (Self.readTokenFromKeychain() != nil) && (self.deviceId != nil)
    }

    var serverBaseURL: URL? {
        guard !serverBaseURLString.isEmpty else { return nil }
        let normalized = serverBaseURLString.hasPrefix("http://") || serverBaseURLString.hasPrefix("https://")
            ? serverBaseURLString
            : "https://\(serverBaseURLString)"
        return URL(string: normalized)
    }

    func makeAPIClient() throws -> SelfHostedAPIClient {
        guard let url = serverBaseURL else {
            throw SyncError.invalidServerURL(serverBaseURLString)
        }
        return SelfHostedAPIClient(baseURL: url, tokenProvider: self)
    }

    nonisolated func currentBearerToken() async throws -> String {
        guard let token = Self.readTokenFromKeychain(), !token.isEmpty else {
            throw SyncError.notAuthenticated
        }
        return token
    }

    func pair(pairingCode: String, customDeviceName: String? = nil) async throws -> PairDeviceResponse {
        let client = try makeAPIClient()
        let resolvedName = (customDeviceName?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false)
            ? customDeviceName!.trimmingCharacters(in: .whitespacesAndNewlines)
            : UIDevice.current.name
        let response = try await client.pairDevice(pairingCode: pairingCode, deviceName: resolvedName)
        try Self.saveTokenToKeychain(response.token)
        UserDefaults.standard.set(response.deviceId, forKey: Self.deviceIdKey)
        UserDefaults.standard.set(response.deviceName, forKey: Self.deviceNameKey)
        self.deviceId = response.deviceId
        self.deviceName = response.deviceName
        self.isPaired = true
        return response
    }

    func verifyConnection() async throws -> DeviceIdentityResponse {
        let client = try makeAPIClient()
        return try await client.fetchMe()
    }

    /// Strictly read-only end-to-end verification of HTTPS reachability, backend/database readiness (`/health/ready`),
    /// and device authentication (`/api/v1/auth/me`). Never mutates data or clears credentials/pending edits.
    func verifyConnectionReadiness() async -> ConnectionCheckReport {
        do {
            let client = try makeAPIClient()
            return await client.verifyConnectionAndReadiness(requireAuth: isPaired)
        } catch {
            return ConnectionCheckReport(
                isSuccess: false,
                title: "Địa chỉ máy chủ không hợp lệ",
                message: error.localizedDescription,
                failureKind: .networkUnavailable
            )
        }
    }

    func revokeAndDisconnect() async {
        if isPaired, let client = try? makeAPIClient() {
            try? await client.revokeCurrentDevice(deviceId: deviceId)
        }
        clearLocalCredentials()
    }

    func clearLocalCredentials() {
        Self.deleteTokenFromKeychain()
        UserDefaults.standard.removeObject(forKey: Self.deviceIdKey)
        UserDefaults.standard.removeObject(forKey: Self.deviceNameKey)
        self.deviceId = nil
        self.deviceName = nil
        self.isPaired = false
    }

    // MARK: - Keychain Helpers (nonisolated & thread-safe)

    private nonisolated static func saveTokenToKeychain(_ token: String) throws {
        deleteTokenFromKeychain()
        let data = Data(token.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        ]
        let status = SecItemAdd(query as CFDictionary, nil)
        guard status == errSecSuccess else {
            throw SyncError.networkFailure("Không thể lưu khóa xác thực vào Keychain (\(status)).")
        }
    }

    private nonisolated static func readTokenFromKeychain() -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status == errSecSuccess, let data = result as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    private nonisolated static func deleteTokenFromKeychain() {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: keychainService,
            kSecAttrAccount as String: keychainAccount
        ]
        SecItemDelete(query as CFDictionary)
    }
}
