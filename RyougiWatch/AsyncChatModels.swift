import Foundation
import Network
import UserNotifications

enum ServerCompatibilityMode: String, Codable, Equatable {
    case unknown
    case async
    case legacy

    var displayName: String {
        switch self {
        case .unknown: return "检测中"
        case .async: return "Async Mode"
        case .legacy: return "Legacy Server Mode"
        }
    }
}

enum AsyncJobStatus: String, Codable, Equatable {
    case queued
    case running
    case completed
    case failed

    var requestLifecycleState: RequestLifecycleState {
        switch self {
        case .queued, .running: return .waitingForReply
        case .completed: return .completed
        case .failed: return .failed
        }
    }
}

enum ChatProgress: String, Equatable {
    case sending, queued, dispatching, delivered, thinking, replying, reconnecting

    func title(direct: Bool) -> String {
        switch self {
        case .sending: return "正在发送"
        case .queued: return "Bridge 已接收 · 排队中"
        case .dispatching: return direct ? "正在连接模型" : "正在连接 OpenClaw"
        case .delivered: return direct ? "模型服务已接收" : "已送达 OpenClaw"
        case .thinking: return "思考中"
        case .replying: return "正在回复"
        case .reconnecting: return "正在恢复连接"
        }
    }
}

struct AsyncChatJob: Codable, Equatable {
    let success: Bool
    let jobID: UUID
    let requestID: UUID
    let conversationID: UUID
    let status: AsyncJobStatus
    let result: String?
    let streaming: Bool?
    let partialResult: String?
    let errorCode: String?
    let completedAt: Double?
    private let phase: String?
    let thinkingPreview: String?
    let attachments: [AgentAttachment]?
    let activity: [AgentActivity]?

    var progress: ChatProgress {
        if partialResult?.isEmpty == false { return .replying }
        return phase.flatMap(ChatProgress.init(rawValue:))
            ?? (status == .queued ? .queued : .dispatching)
    }

    private enum CodingKeys: String, CodingKey {
        case success
        case jobID = "job_id"
        case requestID = "request_id"
        case conversationID = "conversation_id"
        case status
        case result
        case streaming
        case partialResult = "partial_result"
        case errorCode = "error_code"
        case completedAt = "completed_at"
        case phase, attachments, activity
        case thinkingPreview = "thinking_preview"
    }
}

struct AgentActivity: Codable, Equatable, Identifiable {
    let id: String
    let kind: String
    let title: String
    let detail: String?
    let phase: String?
}

struct AgentExtension: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let kind: String
    let available: Bool

    var rowID: String { kind + ":" + id }
}

struct AgentExtensionInventory: Decodable {
    let rows: [AgentExtension]
    let pluginsComplete: Bool
    let skillsComplete: Bool
}

struct BridgeHealth: Decodable, Equatable {
    let success: Bool
    let status: String
    let mode: String
    let capabilities: [String]?
    private let thinkingLevels: [String]?
    private let directModels: [String]?
    private let imageModels: [String]?
    private let managedModels: [ManagedModel]?
    private let directModelDetails: [ManagedModel]?
    private let catalogFailures: [String]?
    private let catalogCheckedAt: TimeInterval?

    private enum CodingKeys: String, CodingKey {
        case success, status, mode, capabilities
        case thinkingLevels = "thinking_levels"
        case directModels = "direct_models"
        case imageModels = "image_models"
        case managedModels = "managed_models"
        case directModelDetails = "direct_model_details"
        case catalogFailures = "model_catalog_failures"
        case catalogCheckedAt = "model_catalog_checked_at"
    }

    var supportsAsyncJobs: Bool {
        capabilities?.contains("async_chat_jobs") == true
    }

    var supportsImages: Bool {
        supportsAsyncJobs && capabilities?.contains("image_attachments") == true
    }

    var supportedThinkingLevels: [ThinkingLevel] {
        (thinkingLevels ?? []).map(ThinkingLevel.init(rawValue:))
    }

    var supportedDirectModels: [String] { (directModels ?? []) + availableManagedModels.map(\.id) }
    var supportedImageModels: [String] { imageModels ?? [] }
    var availableManagedModels: [ManagedModel] { managedModels ?? [] }
    var supportsLiveModelCatalog: Bool { capabilities?.contains("live_model_catalog") == true }
    var modelCatalogFailures: [String] { catalogFailures ?? [] }
    var modelCatalogCheckedAt: Date? { catalogCheckedAt.map(Date.init(timeIntervalSince1970:)) }
    func modelDetails(for id: String?) -> ManagedModel? {
        guard let id else { return nil }
        return (directModelDetails ?? []).first { $0.id == id } ?? availableManagedModels.first { $0.id == id }
    }
    var supportsManagedProviders: Bool { capabilities?.contains("managed_providers") == true }
    var supportsAgentMode: Bool { capabilities?.contains("agent_mode") == true }
    var supportsPersona: Bool { capabilities?.contains("direct_persona") == true }
    var supportsManualEffort: Bool { capabilities?.contains("manual_reasoning_effort") == true }
    var supportsBridgeWebSearch: Bool { capabilities?.contains("bridge_web_search") == true }
    var supportsAgentFiles: Bool { capabilities?.contains("agent_file_attachments") == true }
}

struct ManagedModel: Decodable, Equatable, Identifiable {
    let id: String
    let name: String
    let provider: String
    let efforts: [String]
    let vision: Bool
}

struct ProviderModel: Codable, Equatable, Identifiable {
    var id = ""
    var name = ""
    var efforts: [String] = []
    var vision = false
}

enum ProviderProtocol: String, Codable, CaseIterable, Identifiable {
    case compatible, deepseek
    var id: String { rawValue }
    var title: String { self == .deepseek ? "DeepSeek" : "OpenAI 兼容" }
    var efforts: [String] {
        switch self {
        case .compatible: return ["none", "minimal", "low", "medium", "high", "xhigh", "max", "ultra"]
        case .deepseek: return ["off", "low", "high", "max"]
        }
    }
}

struct ModelProvider: Codable, Equatable, Identifiable {
    let id: String
    var name: String
    var url: String
    var format: ProviderProtocol
    var models: [ProviderModel]

    enum CodingKeys: String, CodingKey {
        case id, name, url, models
        case format = "protocol"
    }
}

struct ProviderDraft: Encodable {
    let id: String?
    let name: String
    let url: String
    let format: ProviderProtocol
    let apiKey: String?
    let models: [ProviderModel]

    enum CodingKeys: String, CodingKey {
        case id, name, url, models
        case format = "protocol"
        case apiKey = "api_key"
    }
}

struct AgentAttachment: Codable, Equatable, Identifiable {
    let id: UUID
    let name: String
    let size: Int

    static var downloadDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("AgentFiles", isDirectory: true)
    }

    var isValid: Bool {
        !name.isEmpty && name == name.trimmingCharacters(in: .whitespacesAndNewlines) &&
        name != "." && name != ".." && name.utf8.count <= 240 &&
        !name.contains("/") && !name.contains("\\") &&
        name.rangeOfCharacter(from: .controlCharacters) == nil &&
        (0...10 * 1024 * 1024).contains(size)
    }

    func localURL(in directory: URL) -> URL? {
        guard isValid else { return nil }
        return directory.appendingPathComponent(id.uuidString, isDirectory: true).appendingPathComponent(name)
    }
}

struct DeepDiagnosticsResponse: Decodable, Equatable {
    let success: Bool
    let components: [String: String]
    let durationMS: Int?

    private enum CodingKeys: String, CodingKey {
        case success, components
        case durationMS = "duration_ms"
    }
}

enum NotificationStatus: String, Codable, Equatable {
    case notDetermined
    case authorized
    case denied
    case provisional
    case unknown

    init(_ status: UNAuthorizationStatus) {
        switch status {
        case .notDetermined: self = .notDetermined
        case .denied: self = .denied
        case .authorized: self = .authorized
        case .provisional: self = .provisional
        @unknown default: self = .unknown
        }
    }

    var permitsLocalNotifications: Bool {
        switch self {
        case .authorized, .provisional: return true
        case .notDetermined, .denied, .unknown: return false
        }
    }
}

enum WatchNetworkStatus: String, Equatable {
    case satisfied
    case unsatisfied
    case requiresConnection
    case unknown

    init(_ status: NWPath.Status) {
        switch status {
        case .satisfied: self = .satisfied
        case .unsatisfied: self = .unsatisfied
        case .requiresConnection: self = .requiresConnection
        @unknown default: self = .unknown
        }
    }
}

struct NotificationDeepLink: Equatable {
    let jobID: UUID
    let conversationID: UUID

    init?(userInfo: [AnyHashable: Any]) {
        guard let rawJobID = userInfo["job_id"] as? String,
              let rawConversationID = userInfo["conversation_id"] as? String,
              let jobID = UUID(uuidString: rawJobID),
              let conversationID = UUID(uuidString: rawConversationID) else {
            return nil
        }
        self.jobID = jobID
        self.conversationID = conversationID
    }
}

enum AsyncResultDeduplicator {
    static func shouldInsert(jobID: UUID, conversations: [Conversation]) -> Bool {
        !conversations.contains { conversation in
            conversation.messages.contains { $0.jobID == jobID }
        }
    }
}
