import Combine
import Foundation

enum ReplyDisplay: String, CaseIterable {
    case typewriter, chunks, complete

    var title: String {
        switch self {
        case .typewriter: return "逐字显示"
        case .chunks: return "分段显示"
        case .complete: return "整条显示"
        }
    }
}

enum TypingSpeed: String, CaseIterable {
    case slow, standard, fast

    var title: String {
        switch self {
        case .slow: return "慢"
        case .standard: return "标准"
        case .fast: return "快"
        }
    }
}

enum ChatTextSize: String, CaseIterable {
    case system, larger, largest

    var title: String {
        switch self {
        case .system: return "跟随系统"
        case .larger: return "稍大"
        case .largest: return "更大"
        }
    }
}

enum ThinkingLevel: String, Codable {
    case off, high, max

    var title: String {
        switch self {
        case .off: return "关闭"
        case .high: return "高"
        case .max: return "最高"
        }
    }
}

@MainActor
final class WatchPreferences: ObservableObject {
    private enum Key: String {
        case replyDisplay, typingSpeed, chatTextSize, replyNotificationsEnabled, notificationPreview, thinkingLevel

        var name: String { "Ryougi.settings." + rawValue }
    }

    @Published var replyDisplay: ReplyDisplay {
        didSet { defaults.set(replyDisplay.rawValue, forKey: Key.replyDisplay.name) }
    }
    @Published var typingSpeed: TypingSpeed {
        didSet { defaults.set(typingSpeed.rawValue, forKey: Key.typingSpeed.name) }
    }
    @Published var chatTextSize: ChatTextSize {
        didSet { defaults.set(chatTextSize.rawValue, forKey: Key.chatTextSize.name) }
    }
    @Published var replyNotificationsEnabled: Bool {
        didSet { defaults.set(replyNotificationsEnabled, forKey: Key.replyNotificationsEnabled.name) }
    }
    @Published var notificationPreview: Bool {
        didSet { defaults.set(notificationPreview, forKey: Key.notificationPreview.name) }
    }
    @Published var thinkingLevel: ThinkingLevel {
        didSet { defaults.set(thinkingLevel.rawValue, forKey: Key.thinkingLevel.name) }
    }

    private let defaults: UserDefaults

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        replyDisplay = defaults.string(forKey: Key.replyDisplay.name).flatMap(ReplyDisplay.init(rawValue:)) ?? .typewriter
        typingSpeed = defaults.string(forKey: Key.typingSpeed.name).flatMap(TypingSpeed.init(rawValue:)) ?? .standard
        chatTextSize = defaults.string(forKey: Key.chatTextSize.name).flatMap(ChatTextSize.init(rawValue:)) ?? .system
        replyNotificationsEnabled = defaults.object(forKey: Key.replyNotificationsEnabled.name) as? Bool ?? true
        notificationPreview = defaults.object(forKey: Key.notificationPreview.name) as? Bool ?? true
        thinkingLevel = defaults.string(forKey: Key.thinkingLevel.name).flatMap(ThinkingLevel.init(rawValue:)) ?? .off
    }
}
