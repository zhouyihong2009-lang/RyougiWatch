import Foundation

enum AppEnvironment: String {
    case local
    case production
}

struct ConfigurationValidation: Equatable {
    let isValid: Bool
    let summary: String
    let technicalCode: String?
}

enum AppConfiguration {
    static var environment: AppEnvironment {
        guard let raw = Bundle.main.object(forInfoDictionaryKey: "AppEnvironment") as? String else {
            return .production
        }
        return AppEnvironment(rawValue: raw.lowercased()) ?? .production
    }

    static var bridgeURL: URL? {
        endpointURL(path: "chat")
    }

    static var productionHealthURL: URL? {
        baseURL(for: .production)?.appendingPathComponent("health")
    }

    static func endpointURL(path: String, environment: AppEnvironment? = nil) -> URL? {
        guard var url = baseURL(for: environment ?? self.environment) else { return nil }
        for component in path.split(separator: "/") {
            url.appendPathComponent(String(component))
        }
        return url
    }

    static func baseURL(for environment: AppEnvironment) -> URL? {
        let key = environment == .production ? "BridgeProductionBaseURL" : "BridgeLocalBaseURL"
        guard let raw = Bundle.main.object(forInfoDictionaryKey: key) as? String,
              !raw.contains("replace-with"),
              !raw.contains("your-"),
              !raw.contains("example.com"),
              !raw.contains(".invalid"),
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
        components.path = components.path.replacingOccurrences(
            of: "/+$",
            with: "",
            options: .regularExpression
        )
        return components.url
    }

    static var bridgeToken: String? {
        normalizedBridgeToken(Bundle.main.object(forInfoDictionaryKey: "BridgeToken") as? String)
    }

    static func normalizedBridgeToken(_ rawValue: String?) -> String? {
        guard let token = rawValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !token.isEmpty,
              !token.contains("paste-your"),
              !token.contains("replace-with") else {
            return nil
        }
        return token
    }

    static var startupValidation: ConfigurationValidation {
        validate(
            environment: environment,
            productionURL: baseURL(for: .production),
            tokenConfigured: bridgeToken != nil,
            releaseRequiresProduction: releaseRequiresProduction
        )
    }

    static func validate(
        environment: AppEnvironment,
        productionURL: URL?,
        tokenConfigured: Bool,
        releaseRequiresProduction: Bool
    ) -> ConfigurationValidation {
        if releaseRequiresProduction && environment != .production {
            return ConfigurationValidation(
                isValid: false,
                summary: "Release 必须使用 Production",
                technicalCode: "RELEASE_ENVIRONMENT_NOT_PRODUCTION"
            )
        }
        guard let productionURL else {
            return ConfigurationValidation(
                isValid: false,
                summary: "Production URL missing",
                technicalCode: "PRODUCTION_URL_MISSING"
            )
        }
        guard productionURL.scheme?.lowercased() == "https" else {
            return ConfigurationValidation(
                isValid: false,
                summary: "Production URL 必须使用 HTTPS",
                technicalCode: "PRODUCTION_URL_NOT_HTTPS"
            )
        }
        if environment == .production, isLocalHost(productionURL.host) {
            return ConfigurationValidation(
                isValid: false,
                summary: "Production 不能指向本地地址",
                technicalCode: "PRODUCTION_URL_IS_LOCAL"
            )
        }
        guard tokenConfigured else {
            return ConfigurationValidation(
                isValid: false,
                summary: "Bridge Token missing",
                technicalCode: "BRIDGE_TOKEN_MISSING"
            )
        }
        return ConfigurationValidation(
            isValid: true,
            summary: "Production · URL 与认证已配置",
            technicalCode: nil
        )
    }

    private static var releaseRequiresProduction: Bool {
#if DEBUG
        false
#else
        true
#endif
    }

    private static func isLocalHost(_ host: String?) -> Bool {
        guard let host = host?.lowercased() else { return true }
        if host == "localhost" || host == "127.0.0.1" || host == "::1" || host.hasSuffix(".local") {
            return true
        }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        guard octets.count == 4 else { return false }
        return octets[0] == 10
            || (octets[0] == 172 && (16...31).contains(octets[1]))
            || (octets[0] == 192 && octets[1] == 168)
            || (octets[0] == 169 && octets[1] == 254)
    }
}
