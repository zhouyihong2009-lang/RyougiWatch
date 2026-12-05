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
        let descriptor = descriptor(for: category)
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

    init(
        id: UUID = UUID(),
        role: Role,
        text: String,
        createdAt: Date = Date(),
        requestID: UUID? = nil,
        jobID: UUID? = nil,
        deliveryState: MessageDeliveryState = .sent
    ) {
        self.id = id
        self.role = role
        self.text = text
        self.createdAt = createdAt
        self.requestID = requestID
        self.jobID = jobID
        self.deliveryState = deliveryState
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case role
        case text
        case createdAt
        case requestID
        case jobID
        case deliveryState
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
