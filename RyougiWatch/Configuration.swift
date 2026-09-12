import Foundation
import Security

enum AppEnvironment: String {
    case local
    case production
}

enum ConfigurationError: LocalizedError {
    case invalidURL
    case missingToken
    case keychain(OSStatus)

    var errorDescription: String? {
        switch self {
        case .invalidURL:
            return "请输入完整的 HTTP 或 HTTPS Bridge 地址；不能包含账号、查询参数或片段。"
        case .missingToken:
            return "首次配置时必须输入 Bridge Token。"
        case .keychain:
            return "无法安全保存 Token，请稍后重试。"
        }
    }
}

enum AppConfiguration {
    private static let baseURLDefaultsKey = "BridgeBaseURL"
    private static let keychainAccount = "bridge-token"
    private static let keychainService = "org.example.RyougiWatch.configuration"

    static var environment: AppEnvironment {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "AppEnvironment") as? String else {
            return .production
        }
        return AppEnvironment(rawValue: raw.lowercased()) ?? .production
    }

    static var savedBaseURL: String {
        UserDefaults.standard.string(forKey: baseURLDefaultsKey) ?? ""
    }

    static var bridgeURL: URL? {
        let saved = savedBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let bundled = bundledBaseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        return validatedBaseURL(saved.isEmpty ? bundled : saved)?.appendingPathComponent("chat")
    }

    static var bridgeToken: String? {
        KeychainTokenStore.read(service: keychainService, account: keychainAccount)
    }

    static var hasStoredToken: Bool {
        bridgeToken != nil
    }

    static var isConfigured: Bool {
        bridgeURL != nil && bridgeToken != nil
    }

    static func save(baseURL: String, token: String) throws {
        let trimmedURL = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let validated = validatedBaseURL(trimmedURL) else {
            throw ConfigurationError.invalidURL
        }

        let trimmedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmedToken.isEmpty && bridgeToken == nil {
            throw ConfigurationError.missingToken
        }
        if !trimmedToken.isEmpty {
            try KeychainTokenStore.save(trimmedToken, service: keychainService, account: keychainAccount)
        }
        UserDefaults.standard.set(validated.absoluteString, forKey: baseURLDefaultsKey)
    }

    static func clear() throws {
        UserDefaults.standard.removeObject(forKey: baseURLDefaultsKey)
        try KeychainTokenStore.delete(service: keychainService, account: keychainAccount)
    }

    private static var bundledBaseURL: String {
        let key = environment == .production ? "BridgeProductionBaseURL" : "BridgeLocalBaseURL"
        return Bundle.main.object(forInfoDictionaryKey: key) as? String ?? ""
    }

    private static func validatedBaseURL(_ raw: String) -> URL? {
        guard !raw.isEmpty,
              !raw.lowercased().contains("example.invalid"),
              var components = URLComponents(string: raw),
              let scheme = components.scheme?.lowercased(),
              ["http", "https"].contains(scheme),
              components.host != nil,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            return nil
        }
        components.path = components.path.replacingOccurrences(of: "/+$", with: "", options: .regularExpression)
        return components.url
    }
}

private enum KeychainTokenStore {
    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let token = String(data: data, encoding: .utf8),
              !token.isEmpty else {
            return nil
        }
        return token
    }

    static func save(_ token: String, service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        let status: OSStatus
        if SecItemCopyMatching(query as CFDictionary, nil) == errSecSuccess {
            status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        } else {
            status = SecItemAdd(query.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ConfigurationError.keychain(status) }
    }

    static func delete(service: String, account: String) throws {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
        let status = SecItemDelete(query as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw ConfigurationError.keychain(status)
        }
    }
}
