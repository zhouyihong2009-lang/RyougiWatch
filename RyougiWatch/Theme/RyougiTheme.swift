/// Optional example theme preserving the original project's visual identity.
/// It is never selected for a fresh installation unless the user chooses it.
enum RyougiTheme {
    static let config = ThemeConfig(
        theme: ThemePreset.ryougi.rawValue,
        appName: "RyougiWatch",
        assistantName: "两仪式",
        accentColor: "#D12E38",
        backgroundColor: "#000000",
        userBubbleColor: "#212121",
        assistantBubbleColor: "#29090C",
        avatar: "moon.stars.fill"
    )
}
