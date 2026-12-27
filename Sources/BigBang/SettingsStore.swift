import AppKit
import BigBangCore
import Security

enum Keychain {
    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: "app.mayfiles.BigBang.openai", kSecAttrAccount as String: "api-key"]
    }
    /// Check only metadata. A locked or unavailable keychain cannot establish
    /// that a profile without preferences is safe to start from defaults.
    static func mayHaveCredential() -> Bool {
        var q = query
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        q[kSecReturnAttributes as String] = true
        var attributes: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &attributes) != errSecItemNotFound
    }
    static func read() throws -> String {
        var q = query
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(q as CFDictionary, &result)
        if status == errSecItemNotFound { return "" }
        guard status == errSecSuccess, let data = result as? Data,
              let key = String(data: data, encoding: .utf8) else { throw failure(status) }
        return key
    }
    static func save(_ key: String) throws {
        let data = Data(key.utf8)
        let update = SecItemUpdate(query as CFDictionary, [kSecValueData as String: data] as CFDictionary)
        if update == errSecSuccess { return }
        guard update == errSecItemNotFound else { throw failure(update) }
        var q = query
        q[kSecValueData as String] = data
        q[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        let status = SecItemAdd(q as CFDictionary, nil)
        guard status == errSecSuccess else { throw failure(status) }
    }
    static func delete() throws {
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw failure(status) }
    }
    private static func failure(_ status: OSStatus) -> AppError {
        AppError(.errorKeychain, String(status))
    }
}

@MainActor final class SettingsStore {
    // A fresh profile can use the default service. An existing profile may
    // have a Keychain credential that belongs to an entirely different host.
    private struct SavedConfiguration: Decodable {
        private enum CodingKeys: CodingKey { case apiBaseURL }
        let value: Configuration

        init(from decoder: Decoder) throws {
            _ = try decoder.container(keyedBy: CodingKeys.self).decode(String.self, forKey: .apiBaseURL)
            value = try Configuration(from: decoder)
        }
    }

    private enum Recovery {
        case missingProfile
        case unreadable(NSObject)
    }

    var configuration: Configuration
    private var recovery: Recovery?
    var needsRecovery: Bool { recovery != nil }
    var needsBackup: Bool {
        if case .unreadable = recovery { return true }
        return false
    }
    private let defaults: UserDefaults?

    // A nil store keeps fixtures in memory and never consults user preferences.
    init(defaults: UserDefaults?, credentialMayExist: () -> Bool = { false }) {
        self.defaults = defaults
        configuration = Configuration()
        if let raw = defaults?.object(forKey: "configuration") as? NSObject {
            do {
                guard let data = raw as? Data else { throw AppError(.errorSettings) }
                let saved = try JSONDecoder().decode(SavedConfiguration.self, from: data).value
                try saved.validate()
                configuration = saved
            } catch { recovery = .unreadable(raw) }
        } else if defaults != nil, credentialMayExist() {
            recovery = .missingProfile
        }
        L10n.currentLanguage = configuration.language
    }
    func save(_ configuration: Configuration) throws {
        guard !needsRecovery else { throw AppError(.errorSettings) }
        try persist(configuration)
    }

    /// Preserve the exact defaults value, even if it was not JSON data. A
    /// cancelled export or a concurrent repair must leave the original in place.
    func recover(endpoint: String, backup: URL? = nil) throws {
        guard let defaults, let recovery else { throw AppError(.errorSettings) }
        var replacement = Configuration()
        replacement.apiBaseURL = try APIEndpoint(endpoint).normalizedURL
        switch recovery {
        case .missingProfile:
            guard defaults.object(forKey: "configuration") == nil else { throw AppError(.recoveryChanged) }
        case .unreadable(let original):
            guard let backup else { throw AppError(.recoveryFailed) }
            do {
                let archive = try PropertyListSerialization.data(fromPropertyList: ["configuration": original],
                                                                  format: .binary, options: 0)
                try archive.write(to: backup, options: .withoutOverwriting)
                guard try Data(contentsOf: backup) == archive else { throw AppError(.recoveryFailed) }
            } catch { throw AppError(.recoveryFailed) }
            guard original.isEqual(defaults.object(forKey: "configuration")) else { throw AppError(.recoveryChanged) }
        }
        try persist(replacement)
        self.recovery = nil
    }

    private func persist(_ configuration: Configuration) throws {
        try configuration.validate()
        let data = try JSONEncoder().encode(configuration)
        defaults?.set(data, forKey: "configuration")
        self.configuration = configuration
        L10n.currentLanguage = configuration.language
    }
}
