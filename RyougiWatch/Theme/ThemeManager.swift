import Foundation
import Combine

@MainActor
final class ThemeManager: ObservableObject {
    @Published private(set) var theme: ThemeConfig
    @Published private(set) var selectedPreset: ThemePreset

    private let defaults: UserDefaults
    private let customThemeKey = "WatchAI.CustomThemeConfig"
    private let presetKey = "WatchAI.ThemePreset"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let storedPreset = defaults.string(forKey: presetKey).flatMap(ThemePreset.init(rawValue:))
        let storedTheme = defaults.data(forKey: customThemeKey).flatMap { try? JSONDecoder().decode(ThemeConfig.self, from: $0) }

        if storedPreset == .ryougi {
            selectedPreset = .ryougi
            theme = RyougiTheme.config
        } else if storedPreset == .custom, let storedTheme {
            selectedPreset = .custom
            theme = storedTheme.sanitized()
        } else {
            selectedPreset = .defaultTheme
            theme = DefaultTheme.config
        }
    }

    func apply(_ preset: ThemePreset) {
        switch preset {
        case .defaultTheme:
            theme = DefaultTheme.config
        case .ryougi:
            theme = RyougiTheme.config
        case .custom:
            theme = storedCustomTheme ?? theme
            theme.theme = ThemePreset.custom.rawValue
        }
        selectedPreset = preset
        persist()
    }

    func saveCustom(_ config: ThemeConfig) {
        var sanitized = config.sanitized()
        sanitized.theme = ThemePreset.custom.rawValue
        theme = sanitized
        selectedPreset = .custom
        persist()
    }

    private var storedCustomTheme: ThemeConfig? {
        defaults.data(forKey: customThemeKey).flatMap { try? JSONDecoder().decode(ThemeConfig.self, from: $0) }
    }

    private func persist() {
        defaults.set(selectedPreset.rawValue, forKey: presetKey)
        if selectedPreset == .custom,
           let encoded = try? JSONEncoder().encode(theme) {
            defaults.set(encoded, forKey: customThemeKey)
        }
    }
}
