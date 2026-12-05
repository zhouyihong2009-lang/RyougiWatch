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
        case phase
        case thinkingPreview = "thinking_preview"
    }
}

struct BridgeHealth: Decodable, Equatable {
    let success: Bool
    let status: String
    let mode: String
    let capabilities: [String]?
    private let thinkingLevels: [String]?
    private let directModels: [String]?
    private let imageModels: [String]?

    private enum CodingKeys: String, CodingKey {
        case success, status, mode, capabilities
        case thinkingLevels = "thinking_levels"
        case directModels = "direct_models"
        case imageModels = "image_models"
    }

    var supportsAsyncJobs: Bool {
        capabilities?.contains("async_chat_jobs") == true
    }

    var supportsImages: Bool {
        supportsAsyncJobs && capabilities?.contains("image_attachments") == true
    }

    var supportedThinkingLevels: [ThinkingLevel] {
        (thinkingLevels ?? []).compactMap(ThinkingLevel.init(rawValue:))
    }

    var supportedDirectModels: [String] { directModels ?? [] }
    var supportedImageModels: [String] { imageModels ?? [] }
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
