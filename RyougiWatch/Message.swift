import Foundation

enum AppRequestErrorCategory: String, Codable, Equatable {
    case timeout
    case offline
    case connectionLost
    case secureConnection
    case cannotConnect
    case authentication
    case forbidden
    case endpointNotFound
    case rateLimited
    case bridgeServer
    case upstreamUnavailable
    case invalidResponse
    case bridgeRejected
    case emptyReply
    case notConfigured
    case cancelled
    case interrupted
    case unknown
}

enum AppRequestErrorStage: String, Codable, Equatable {
    case watchNetwork
    case tunnelOrServer
    case bridgeAuthentication
    case bridgeRequest
    case openClaw
    case responseParsing
    case notifications
    case unknown

    var displayName: String {
        switch self {
        case .watchNetwork:
            return "Watch → Network"
        case .tunnelOrServer:
            return "Network → Bridge"
        case .bridgeAuthentication:
            return "Bridge Authentication"
        case .bridgeRequest:
            return "Bridge Request"
        case .openClaw:
            return "Bridge → OpenClaw"
        case .responseParsing:
            return "Bridge → Watch Parsing"
        case .notifications:
            return "Local Notifications"
        case .unknown:
            return "Unknown"
        }
    }
}

struct AppRequestError: Error, Identifiable, Equatable {
    let category: AppRequestErrorCategory
    let title: String
    let userMessage: String
    let technicalCode: String
    let httpStatus: Int?
    let stage: AppRequestErrorStage
    let requestID: UUID
    let timestamp: Date
    let isRetryable: Bool

    var id: String {
        "\(requestID.uuidString)-\(timestamp.timeIntervalSince1970)-\(technicalCode)"
    }

    var shortRequestID: String {
        String(requestID.uuidString.prefix(4)).uppercased() + "…"
    }

    static func fromURL(_ error: URLError, requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        switch error.code {
        case .timedOut:
            return make(
                category: .timeout,
                technicalCode: "NSURLErrorTimedOut",
                stage: .watchNetwork,
                requestID: requestID,
                timestamp: timestamp
            )
        case .notConnectedToInternet:
            return make(
                category: .offline,
                technicalCode: "NSURLErrorNotConnectedToInternet",
                stage: .watchNetwork,
                requestID: requestID,
                timestamp: timestamp
            )
        case .networkConnectionLost:
            return make(
                category: .connectionLost,
                technicalCode: "NSURLErrorNetworkConnectionLost",
                stage: .watchNetwork,
                requestID: requestID,
                timestamp: timestamp
            )
        case .secureConnectionFailed,
             .serverCertificateHasBadDate,
             .serverCertificateUntrusted,
             .serverCertificateHasUnknownRoot,
             .serverCertificateNotYetValid,
             .clientCertificateRejected,
             .clientCertificateRequired:
            return make(
                category: .secureConnection,
                technicalCode: tlsTechnicalCode(for: error.code),
                stage: .tunnelOrServer,
                requestID: requestID,
                timestamp: timestamp
            )
        case .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            return make(
                category: .cannotConnect,
                technicalCode: connectionTechnicalCode(for: error.code),
                stage: .tunnelOrServer,
                requestID: requestID,
                timestamp: timestamp
            )
        case .cancelled:
            return make(
                category: .cancelled,
                technicalCode: "NSURLErrorCancelled",
                stage: .watchNetwork,
                requestID: requestID,
                timestamp: timestamp
            )
        default:
            return make(
                category: .unknown,
                technicalCode: "NSURLError\(error.code.rawValue)",
                stage: .watchNetwork,
                requestID: requestID,
                timestamp: timestamp
            )
        }
    }

    static func fromHTTPStatus(_ status: Int, requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        let category: AppRequestErrorCategory
        let stage: AppRequestErrorStage

        switch status {
        case 401:
            category = .authentication
            stage = .bridgeAuthentication
        case 403:
            category = .forbidden
            stage = .tunnelOrServer
        case 404:
            category = .endpointNotFound
            stage = .bridgeRequest
        case 429:
            category = .rateLimited
            stage = .tunnelOrServer
        case 408:
            category = .timeout
            stage = .tunnelOrServer
        case 504:
            category = .timeout
            stage = .openClaw
        case 502, 503:
            category = .upstreamUnavailable
            stage = .openClaw
        case 500...599:
            category = .bridgeServer
            stage = .bridgeRequest
        default:
            category = .bridgeRejected
            stage = .bridgeRequest
        }

        return make(
            category: category,
            technicalCode: "HTTP_\(status)",
            httpStatus: status,
            stage: stage,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func responseParsing(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .invalidResponse,
            technicalCode: "JSONDecodingFailed",
            stage: .responseParsing,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func fromJobCode(_ code: String?, requestID: UUID, httpStatus: Int? = nil) -> AppRequestError {
        let code = code.flatMap { upstreamDescriptor(for: $0) != nil ? $0 : nil } ?? "OPENCLAW_UNAVAILABLE"
        let category: AppRequestErrorCategory
        let stage: AppRequestErrorStage
        switch code {
        case "OPENCLAW_TIMEOUT", "DIRECT_TIMEOUT":
            category = .timeout
            stage = .openClaw
        case "DIRECT_MODEL_UNAVAILABLE", "DIRECT_NOT_CONFIGURED", "DIRECT_AUTH", "DIRECT_AUTH_FAILED":
            category = .notConfigured
            stage = .openClaw
        case "DIRECT_RATE_LIMITED", "UPSTREAM_RATE_LIMITED":
            category = .rateLimited
            stage = .openClaw
        case "DIRECT_BAD_RESPONSE", "DIRECT_INVALID_RESPONSE", "OPENCLAW_BAD_RESPONSE":
            category = .invalidResponse
            stage = .openClaw
        case "DIRECT_REDIRECT_BLOCKED":
            category = .secureConnection
            stage = .openClaw
        case "DIRECT_EMPTY_REPLY":
            category = .emptyReply
            stage = .openClaw
        case "INVALID_MODEL", "DIRECT_UPSTREAM_REJECTED", "DIRECT_REASONING_UNSUPPORTED":
            category = .bridgeRejected
            stage = .openClaw
        case "INVALID_SHOW_THINKING", "PHOTO_UNSUPPORTED", "PHOTO_MODEL_UNSUPPORTED", "INVALID_PHOTO":
            category = .bridgeRejected
            stage = .bridgeRequest
        case "QUEUE_FULL":
            category = .rateLimited
            stage = .bridgeRequest
        default:
            category = .upstreamUnavailable
            stage = .openClaw
        }
        return make(
            category: category, technicalCode: code, httpStatus: httpStatus,
            stage: stage, requestID: requestID, timestamp: Date()
        )
    }

    static func invalidHTTPResponse(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .invalidResponse,
            technicalCode: "InvalidHTTPResponse",
            stage: .responseParsing,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func bridgeRejected(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .bridgeRejected,
            technicalCode: "BridgeSuccessFalse",
            stage: .bridgeRequest,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func emptyReply(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .emptyReply,
            technicalCode: "EmptyReply",
            stage: .openClaw,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func notConfigured(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .notConfigured,
            technicalCode: "BridgeConfigurationMissing",
            stage: .bridgeRequest,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func requestEncoding(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .unknown,
            technicalCode: "RequestEncodingFailed",
            stage: .bridgeRequest,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func interrupted(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .interrupted,
            technicalCode: "RequestInterrupted",
            stage: .watchNetwork,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func localNotificationFailed(requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
        make(
            category: .unknown,
            technicalCode: "LocalNotificationSchedulingFailed",
            stage: .notifications,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func unknown(_ error: Error, requestID: UUID, timestamp: Date = Date()) -> AppRequestError {
#if DEBUG
        let nsError = error as NSError
        let technicalCode = "\(nsError.domain)#\(nsError.code)"
#else
        let technicalCode = "UnknownError"
#endif
        return make(
            category: .unknown,
            technicalCode: technicalCode,
            stage: .unknown,
            requestID: requestID,
            timestamp: timestamp
        )
    }

    static func restored(from entry: ErrorHistoryEntry) -> AppRequestError {
        make(
            category: entry.category,
            technicalCode: entry.technicalCode,
            httpStatus: entry.httpStatus,
            stage: entry.stage,
            requestID: entry.requestID,
            timestamp: entry.timestamp
        )
    }

    private static func make(
        category: AppRequestErrorCategory,
        technicalCode: String,
        httpStatus: Int? = nil,
        stage: AppRequestErrorStage,
        requestID: UUID,
        timestamp: Date
    ) -> AppRequestError {
        let descriptor = upstreamDescriptor(for: technicalCode) ?? descriptor(for: category)
        let sanitizedCode = sanitizeTechnicalCode(technicalCode)
        return AppRequestError(
            category: category,
            title: descriptor.title,
            userMessage: descriptor.message,
            technicalCode: sanitizedCode,
            httpStatus: httpStatus,
            stage: stage,
            requestID: requestID,
            timestamp: timestamp,
            isRetryable: descriptor.isRetryable
        )
    }

    private static func upstreamDescriptor(
        for code: String
    ) -> (title: String, message: String, isRetryable: Bool)? {
        switch code {
        case "HTTP_504", "OPENCLAW_TIMEOUT":
            return ("OpenClaw 回复超时", "Bridge 已接收消息，但 OpenClaw 未在时限内完成。", true)
        case "OPENCLAW_UNAVAILABLE":
            return ("OpenClaw 未完成请求", "请检查 Bridge 的 Gateway 服务和模型连接，再重试。", true)
        case "DIRECT_TIMEOUT":
            return ("中转模型回复超时", "Bridge 未能在时限内收到完整回复。", true)
        case "DIRECT_MODEL_UNAVAILABLE", "DIRECT_NOT_CONFIGURED":
            return ("中转模型不可用", "请在设置中重新选择模型，或切回 OpenClaw。", false)
        case "DIRECT_AUTH", "DIRECT_AUTH_FAILED":
            return ("中转 API 认证失败", "请检查 Bridge 上配置的中转 API Key。", false)
        case "DIRECT_RATE_LIMITED", "UPSTREAM_RATE_LIMITED":
            return ("中转站限流", "稍候重试，或切换到其他模型。", true)
        case "DIRECT_BAD_RESPONSE", "DIRECT_INVALID_RESPONSE", "OPENCLAW_BAD_RESPONSE":
            return ("上游响应格式异常", "Bridge 无法读取模型返回的流式数据。", false)
        case "DIRECT_REDIRECT_BLOCKED":
            return ("中转站重定向", "请在 Bridge 配置中填写最终的 HTTPS 接口地址。", false)
        case "DIRECT_EMPTY_REPLY":
            return ("中转模型返回空回复", "上游已结束请求，但没有返回可显示的文字。", true)
        case "DIRECT_UPSTREAM_REJECTED", "INVALID_MODEL":
            return ("中转模型拒绝请求", "请检查模型名称、服务权限或请求大小。", false)
        case "DIRECT_REASONING_UNSUPPORTED":
            return ("当前模型不支持所选推理强度", "请在设置中改用该模型支持的档位或上游默认。", false)
        case "AGENT_UNAVAILABLE":
            return ("Agent 未连接", "请在 Bridge 配置 RyougiCodex 使用的 OpenClaw Agent。", false)
        case "AGENT_INTERRUPTED":
            return ("Agent 执行中断", "请先检查 OpenClaw 上的执行结果，再决定是否重新发送。", false)
        case "WEB_SEARCH_FAILED":
            return ("联网搜索失败", "检查 Bridge 的 Brave Search 配置后重试，或关闭联网搜索。", true)
        case "WEB_SEARCH_UNAVAILABLE":
            return ("联网搜索未配置", "请配置 Bridge 的 Brave Search 密钥。", false)
        case "DIRECT_UPSTREAM_UNAVAILABLE":
            return ("中转站暂不可用", "Bridge 无法完成与中转站的连接。", true)
        case "INVALID_SHOW_THINKING":
            return ("思考摘要选项无效", "请检查手表和 Bridge 的版本是否匹配。", false)
        case "PHOTO_UNSUPPORTED":
            return ("Bridge 暂不支持照片", "请更新 Bridge，并使用支持图片的 OpenClaw Gateway 模型后重试。", true)
        case "PHOTO_MODEL_UNSUPPORTED":
            return ("当前模型不支持图片", "请选择 Bridge 上已配置的视觉模型，再重新发送照片。", false)
        case "INVALID_PHOTO":
            return ("照片无效", "请选择其他照片后重新发送。", false)
        case "QUEUE_FULL":
            return ("Bridge 队列已满", "已有请求正在等待，稍候可重试。", true)
        default:
            return nil
        }
    }

    private static func sanitizeTechnicalCode(_ value: String) -> String {
        let sanitized = String(value.prefix(80).map { character in
            character.isLetter || character.isNumber || "._#-".contains(character) ? character : "_"
        })
        return sanitized.isEmpty ? "UnknownError" : sanitized
    }

    private static func descriptor(
        for category: AppRequestErrorCategory
    ) -> (title: String, message: String, isRetryable: Bool) {
        switch category {
        case .timeout:
            return ("连接超时", "服务器在规定时间内没有响应", true)
        case .offline:
            return ("当前没有网络", "请检查 Apple Watch 的网络连接", true)
        case .connectionLost:
            return ("网络连接中断", "传输过程中网络连接已断开", true)
        case .secureConnection:
            return ("HTTPS 安全连接失败", "无法建立可信的加密连接", false)
        case .cannotConnect:
            return ("无法连接服务器", "Bridge 当前不可达，请稍后再试", true)
        case .authentication:
            return ("Bridge 认证失败", "Bridge Token 无效或配置不一致", false)
        case .forbidden:
            return ("请求被服务器拒绝", "服务器不允许当前请求", false)
        case .endpointNotFound:
            return ("Bridge 接口不存在", "服务器没有找到聊天接口", false)
        case .rateLimited:
            return ("请求过于频繁", "请稍候片刻后重试", true)
        case .bridgeServer:
            return ("Bridge 内部错误", "Bridge 处理请求时发生错误", true)
        case .upstreamUnavailable:
            return ("上游服务暂不可用", "OpenClaw 或上游服务暂时无法响应", true)
        case .invalidResponse:
            return ("响应格式异常", "服务器返回了当前 App 无法识别的数据", false)
        case .bridgeRejected:
            return ("Bridge 请求失败", "Bridge 未能完成这次请求", false)
        case .emptyReply:
            return ("回复内容为空", "OpenClaw 没有返回可显示的文字", true)
        case .notConfigured:
            return ("Bridge 配置缺失", "服务器地址或认证配置不可用", false)
        case .cancelled:
            return ("请求已取消", "这次请求没有完成", true)
        case .interrupted:
            return ("请求已中断", "App 恢复后未找到仍在运行的请求", true)
        case .unknown:
            return ("未知网络错误", "请求未能完成，请查看详情", false)
        }
    }

    private static func tlsTechnicalCode(for code: URLError.Code) -> String {
        switch code {
        case .secureConnectionFailed: return "NSURLErrorSecureConnectionFailed"
        case .serverCertificateHasBadDate: return "NSURLErrorServerCertificateHasBadDate"
        case .serverCertificateUntrusted: return "NSURLErrorServerCertificateUntrusted"
        case .serverCertificateHasUnknownRoot: return "NSURLErrorServerCertificateHasUnknownRoot"
        case .serverCertificateNotYetValid: return "NSURLErrorServerCertificateNotYetValid"
        case .clientCertificateRejected: return "NSURLErrorClientCertificateRejected"
        case .clientCertificateRequired: return "NSURLErrorClientCertificateRequired"
        default: return "NSURLErrorSecureConnectionFailed"
        }
    }

    private static func connectionTechnicalCode(for code: URLError.Code) -> String {
        switch code {
        case .cannotFindHost: return "NSURLErrorCannotFindHost"
        case .cannotConnectToHost: return "NSURLErrorCannotConnectToHost"
        case .dnsLookupFailed: return "NSURLErrorDNSLookupFailed"
        default: return "NSURLErrorCannotConnectToHost"
        }
    }
}

struct ErrorHistoryEntry: Identifiable, Codable, Equatable {
    let timestamp: Date
    let category: AppRequestErrorCategory
    let technicalCode: String
    let httpStatus: Int?
    let stage: AppRequestErrorStage
    let requestID: UUID

    var id: String {
        "\(requestID.uuidString)-\(timestamp.timeIntervalSince1970)-\(technicalCode)"
    }

    init(error: AppRequestError) {
        timestamp = error.timestamp
        category = error.category
        technicalCode = error.technicalCode
        httpStatus = error.httpStatus
        stage = error.stage
        requestID = error.requestID
    }

    var appError: AppRequestError {
        AppRequestError.restored(from: self)
    }
}

enum RequestLifecycleState: String, Codable, Equatable {
    case idle
    case sending
    case receiving
    case waitingForReply
    case completed
    case failed
}

struct PendingRequest: Identifiable, Codable, Equatable {
    let requestID: UUID
    let messageID: UUID
    let conversationID: UUID
    let sessionID: String
    let text: String
    let createdAt: Date
    var attemptCount: Int
    var state: RequestLifecycleState
    var jobID: UUID? = nil
    var error: ErrorHistoryEntry? = nil
    var thinkingLevel: ThinkingLevel? = nil
    var directModel: String? = nil
    var showThinkingSummary: Bool? = nil
    var photo: Data? = nil
    var reasoningEffort: String? = nil
    var persona: String? = nil
    var webSearch: Bool? = nil
    var agentExtension: String? = nil
    var regenerateJobID: UUID? = nil

    var id: UUID { requestID }
}

enum MessageDeliveryState: String, Codable, Equatable {
    case sending
    case sent
    case failed
}

struct Message: Identifiable, Codable, Equatable {
    enum Role: String, Codable {
        case user
        case assistant
    }

    let id: UUID
    let role: Role
    let text: String
    let createdAt: Date
    let requestID: UUID?
    let jobID: UUID?
    var deliveryState: MessageDeliveryState
    let directModel: String?
    let showThinkingSummary: Bool?
    let thinkingLevel: ThinkingLevel?
    let photo: Data?
    let reasoningEffort: String?
    let attachments: [AgentAttachment]?
    var activity: [AgentActivity]?
    let thinkingPreview: String?
    let persona: String?
    let webSearch: Bool?
    let agentExtension: String?
    let regenerateJobID: UUID?

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        requestID: UUID? = nil,
        jobID: UUID? = nil,
        deliveryState: MessageDeliveryState = .sent,
        directModel: String? = nil,
        showThinkingSummary: Bool? = nil,
        thinkingLevel: ThinkingLevel? = nil,
        photo: Data? = nil,
        reasoningEffort: String? = nil,
        attachments: [AgentAttachment]? = nil,
        activity: [AgentActivity]? = nil,
        thinkingPreview: String? = nil,
        persona: String? = nil,
        webSearch: Bool? = nil,
        agentExtension: String? = nil,
        regenerateJobID: UUID? = nil
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.requestID = requestID
        self.jobID = jobID
        self.deliveryState = deliveryState
        self.directModel = directModel
        self.showThinkingSummary = showThinkingSummary
        self.thinkingLevel = thinkingLevel
        self.photo = photo
        self.reasoningEffort = reasoningEffort
        self.attachments = attachments
        self.activity = activity
        self.thinkingPreview = thinkingPreview
        self.persona = persona
        self.webSearch = webSearch
        self.agentExtension = agentExtension
        self.regenerateJobID = regenerateJobID
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case createdAt
        case requestID
        case jobID
        case deliveryState
        case directModel, showThinkingSummary, thinkingLevel, photo, reasoningEffort, attachments
        case activity, thinkingPreview, persona, webSearch, agentExtension, regenerateJobID
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        role = try container.decode(Role.self, forKey: .role)
        text = try container.decode(String.self, forKey: .text)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        requestID = try container.decodeIfPresent(UUID.self, forKey: .requestID)
        jobID = try container.decodeIfPresent(UUID.self, forKey: .jobID)
        deliveryState = try container.decodeIfPresent(MessageDeliveryState.self, forKey: .deliveryState) ?? .sent
        directModel = try container.decodeIfPresent(String.self, forKey: .directModel)
        showThinkingSummary = try container.decodeIfPresent(Bool.self, forKey: .showThinkingSummary)
        thinkingLevel = try container.decodeIfPresent(ThinkingLevel.self, forKey: .thinkingLevel)
        photo = try container.decodeIfPresent(Data.self, forKey: .photo)
        reasoningEffort = try container.decodeIfPresent(String.self, forKey: .reasoningEffort)
        attachments = try container.decodeIfPresent([AgentAttachment].self, forKey: .attachments)
        regenerateJobID = try container.decodeIfPresent(UUID.self, forKey: .regenerateJobID)
        agentExtension = try container.decodeIfPresent(String.self, forKey: .agentExtension)
        webSearch = try container.decodeIfPresent(Bool.self, forKey: .webSearch)
        persona = try container.decodeIfPresent(String.self, forKey: .persona)
        thinkingPreview = try container.decodeIfPresent(String.self, forKey: .thinkingPreview)
        activity = try container.decodeIfPresent([AgentActivity].self, forKey: .activity)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(role, forKey: .role)
        try container.encode(text, forKey: .text)
        try container.encode(createdAt, forKey: .createdAt)
        try container.encodeIfPresent(requestID, forKey: .requestID)
        try container.encodeIfPresent(jobID, forKey: .jobID)
        try container.encode(deliveryState, forKey: .deliveryState)
        try container.encodeIfPresent(directModel, forKey: .directModel)
        try container.encodeIfPresent(showThinkingSummary, forKey: .showThinkingSummary)
        try container.encodeIfPresent(thinkingLevel, forKey: .thinkingLevel)
        try container.encodeIfPresent(photo, forKey: .photo)
        try container.encodeIfPresent(reasoningEffort, forKey: .reasoningEffort)
        try container.encodeIfPresent(attachments, forKey: .attachments)
        try container.encodeIfPresent(regenerateJobID, forKey: .regenerateJobID)
        try container.encodeIfPresent(agentExtension, forKey: .agentExtension)
        try container.encodeIfPresent(webSearch, forKey: .webSearch)
        try container.encodeIfPresent(persona, forKey: .persona)
        try container.encodeIfPresent(thinkingPreview, forKey: .thinkingPreview)
        try container.encodeIfPresent(activity, forKey: .activity)
    }
}

struct Conversation: Identifiable, Codable, Equatable {
    static let defaultTitle = "新对话"

    let id: UUID
    var title: String
    let createdAt: Date
    var updatedAt: Date
    var messages: [Message]

    init(
        id: UUID = UUID(),
        title: String = Conversation.defaultTitle,
        createdAt: Date = Date(),
        updatedAt: Date? = nil,
        messages: [Message] = []
    ) {
        self.id = id
        self.title = title
        self.createdAt = createdAt
        self.updatedAt = updatedAt ?? createdAt
        self.messages = messages
    }

    var sessionID: String {
        "watch-\(id.uuidString.lowercased())"
    }

    mutating func append(_ message: Message) {
        messages.append(message)
        updatedAt = message.createdAt

        if title == Self.defaultTitle, message.role == .user {
            let normalized = message.text
                .components(separatedBy: .whitespacesAndNewlines)
                .filter { !$0.isEmpty }
                .joined(separator: " ")
            if !normalized.isEmpty {
                let prefix = String(normalized.prefix(22))
                title = normalized.count > 22 ? prefix + "…" : prefix
            }
        }
    }
}

struct ConversationArchive: Codable, Equatable {
    var activeConversationID: UUID?
    var conversations: [Conversation]
    var pendingRequest: PendingRequest?

    init(
        activeConversationID: UUID?,
        conversations: [Conversation],
        pendingRequest: PendingRequest? = nil
    ) {
        self.activeConversationID = activeConversationID
        self.conversations = conversations
        self.pendingRequest = pendingRequest
    }
}
