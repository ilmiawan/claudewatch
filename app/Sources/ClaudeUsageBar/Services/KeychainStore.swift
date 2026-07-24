import Foundation
import Security

/// Persists the app's own `OAuthToken` in macOS Keychain Services, under the app's OWN
/// service name — deliberately NOT `Claude Code-credentials` (Claude Code's entry), to stay
/// decoupled from Claude Code's undocumented internal storage format. Per Phase 0 decision
/// (`.claude/context/decisions.md`, "Auth approach").
///
/// Uses `SecItemAdd` / `SecItemCopyMatching` / `SecItemUpdate` / `SecItemDelete` directly —
/// no plaintext fallback, no UserDefaults for the token itself (UserDefaults is reserved for
/// non-secret prefs only, see `PreferencesStore`).
final class KeychainStore {
    /// Distinct from Claude Code's "Claude Code-credentials" service name by design.
    static let serviceName = "tech.hyperjump.ClaudeUsageBar.oauth"
    private let account: String

    init(account: String = NSUserName()) {
        self.account = account
    }

    // MARK: - Read

    func readToken() -> OAuthToken? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne

        var result: AnyObject?
        let status = SecItemCopyMatching(query as CFDictionary, &result)

        guard status == errSecSuccess, let data = result as? Data else {
            return nil
        }

        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(OAuthToken.self, from: data)
    }

    // MARK: - Write

    /// Adds or updates the stored token. Uses add-then-update-on-duplicate, the standard
    /// Keychain Services pattern for idempotent writes.
    @discardableResult
    func saveToken(_ token: OAuthToken) -> Bool {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        guard let data = try? encoder.encode(token) else { return false }

        var addQuery = baseQuery()
        addQuery[kSecValueData as String] = data
        addQuery[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock

        let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
        if addStatus == errSecSuccess {
            return true
        }

        if addStatus == errSecDuplicateItem {
            let updateQuery = baseQuery()
            let attributesToUpdate: [String: Any] = [kSecValueData as String: data]
            let updateStatus = SecItemUpdate(updateQuery as CFDictionary, attributesToUpdate as CFDictionary)
            return updateStatus == errSecSuccess
        }

        return false
    }

    // MARK: - Clear (FR-5.3: sign out clears Keychain + cache)

    @discardableResult
    func clearToken() -> Bool {
        let query = baseQuery()
        let status = SecItemDelete(query as CFDictionary)
        return status == errSecSuccess || status == errSecItemNotFound
    }

    // MARK: - Query builder

    private func baseQuery() -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: Self.serviceName,
            kSecAttrAccount as String: account
        ]
    }
}
