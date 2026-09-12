import Foundation
import SwiftUI

struct ThemeConfig: Codable, Equatable {
    var theme: String
    var appName: String
    var assistantName: String
    var accentColor: String
    var backgroundColor: String
    var userBubbleColor: String
    var assistantBubbleColor: String
    var avatar: String

    var resolvedAccentColor: Color { Color(themeHex: accentColor) }
    var resolvedBackgroundColor: Color { Color(themeHex: backgroundColor) }
    var resolvedUserBubbleColor: Color { Color(themeHex: userBubbleColor) }
    var resolvedAssistantBubbleColor: Color { Color(themeHex: assistantBubbleColor) }

    func sanitized() -> ThemeConfig {
        ThemeConfig(
            theme: theme.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "custom" : theme,
            appName: Self.nonEmpty(appName, fallback: DefaultTheme.config.appName, limit: 30),
            assistantName: Self.nonEmpty(assistantName, fallback: DefaultTheme.config.assistantName, limit: 30),
            accentColor: Self.normalizedHex(accentColor, fallback: DefaultTheme.config.accentColor),
            backgroundColor: Self.normalizedHex(backgroundColor, fallback: DefaultTheme.config.backgroundColor),
            userBubbleColor: Self.normalizedHex(userBubbleColor, fallback: DefaultTheme.config.userBubbleColor),
            assistantBubbleColor: Self.normalizedHex(assistantBubbleColor, fallback: DefaultTheme.config.assistantBubbleColor),
            avatar: Self.nonEmpty(avatar, fallback: DefaultTheme.config.avatar, limit: 60)
        )
    }

    private static func nonEmpty(_ value: String, fallback: String, limit: Int) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : String(trimmed.prefix(limit))
    }

    private static func normalizedHex(_ value: String, fallback: String) -> String {
        let candidate = value.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "#"))
            .uppercased()
        guard candidate.count == 6,
              candidate.allSatisfy({ $0.isHexDigit }) else {
            return fallback
        }
        return "#" + candidate
    }
}

enum ThemePreset: String, CaseIterable, Identifiable {
    case defaultTheme = "dark"
    case ryougi = "ryougi"
    case custom = "custom"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .defaultTheme: return "Default Dark"
        case .ryougi: return "Ryougi Example"
        case .custom: return "Custom"
        }
    }
}

extension Color {
    init(themeHex value: String) {
        let normalized = value.trimmingCharacters(in: CharacterSet(charactersIn: "#"))
        var rgb: UInt64 = 0
        guard normalized.count == 6, Scanner(string: normalized).scanHexInt64(&rgb) else {
            self = .blue
            return
        }
        self.init(
            red: Double((rgb >> 16) & 0xFF) / 255,
            green: Double((rgb >> 8) & 0xFF) / 255,
            blue: Double(rgb & 0xFF) / 255
        )
    }
}
