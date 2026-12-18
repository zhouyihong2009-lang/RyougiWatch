import Foundation

private final class BridgeNoRedirect: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct OpenClawClient {
    private struct BridgeErrorResponse: Decodable {
        let error_code: String?
    }
    private struct ChatRequest: Encodable {
        let message: String
        let session_id: String
        let request_id: String
    }

    private struct ChatResponse: Decodable {
        let reply: String?
        let success: Bool
    }

    private struct AsyncChatRequest: Encodable {
        let message: String
        let session_id: String
        let request_id: String
        let conversation_id: String
        let retry_failed: Bool
        let thinking_level: String?
        let model: String?
        let show_thinking: Bool?
        let photo: Data?
        let persona: String?
        let agent: Bool?
        let agent_extension: String?
        let web_search: Bool?
        let regenerate_job_id: String?
    }

    private let session: URLSession
    private let protectedSession: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
            protectedSession = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 650
            self.session = URLSession(configuration: configuration, delegate: BridgeNoRedirect(), delegateQueue: nil)
            let secure = URLSessionConfiguration.ephemeral
            secure.timeoutIntervalForRequest = 20
            secure.timeoutIntervalForResource = 45
            protectedSession = URLSession(configuration: secure, delegate: BridgeNoRedirect(), delegateQueue: nil)
        }
    }

    func health(requestID: UUID = UUID()) async throws -> BridgeHealth {
        guard let url = AppConfiguration.endpointURL(path: "health") else {
            throw AppRequestError.notConfigured(requestID: requestID)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.httpMethod = "GET"
        request.cachePolicy = .reloadIgnoringLocalCacheData
        return try await decode(BridgeHealth.self, request: request, requestID: requestID)
    }

    func refreshModelCatalog() async throws -> BridgeHealth {
        let requestID = UUID()
        var request = try authenticatedRequest(path: "v1/models/refresh", method: "POST", requestID: requestID)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.httpBody = Data("{}".utf8)
        return try await decode(BridgeHealth.self, request: request, requestID: requestID, using: protectedSession)
    }

    func deepDiagnostics(environment: AppEnvironment = AppConfiguration.environment) async throws -> DeepDiagnosticsResponse {
        let requestID = UUID()
        let request = try authenticatedRequest(
            path: "v1/diagnostics",
            method: "GET",
            requestID: requestID,
            environment: environment
        )
        return try await decode(DeepDiagnosticsResponse.self, request: request, requestID: requestID)
    }

    func createJob(
        message: String,
        sessionID: String,
        requestID: UUID,
        conversationID: UUID,
        thinkingLevel: ThinkingLevel? = nil,
        directModel: String? = nil,
        showThinking: Bool = false,
        photo: Data? = nil,
        reasoningEffort: String? = nil,
        persona: String? = nil,
        agent: Bool = false,
        agentExtension: String? = nil,
        webSearch: Bool = false,
        regenerateJobID: UUID? = nil
    ) async throws -> AsyncChatJob {
        var request = try authenticatedRequest(path: "v1/chat/jobs", method: "POST", requestID: requestID)
        request.timeoutInterval = 15
        do {
            request.httpBody = try JSONEncoder().encode(
                AsyncChatRequest(
                    message: message,
                    session_id: sessionID,
                    request_id: requestID.uuidString.lowercased(),
                    conversation_id: conversationID.uuidString.lowercased(),
                    retry_failed: !agent,
                    thinking_level: reasoningEffort ?? thinkingLevel?.rawValue,
                    model: directModel,
                    show_thinking: showThinking ? true : nil,
                    photo: photo,
                    persona: persona,
                    agent: agent ? true : nil,
                    agent_extension: agentExtension,
                    web_search: webSearch ? true : nil,
                    regenerate_job_id: regenerateJobID?.uuidString.lowercased()
                )
            )
        } catch {
            throw AppRequestError.requestEncoding(requestID: requestID)
        }
        return try await decode(AsyncChatJob.self, request: request, requestID: requestID)
    }

    func agentExtensions() async throws -> AgentExtensionInventory {
        let id = UUID()
        let request = try authenticatedRequest(path: "v1/agent/extensions", method: "GET", requestID: id)
        return try await decode(AgentExtensionInventory.self, request: request, requestID: id, using: protectedSession)
    }

    private struct ProviderList: Decodable { let providers: [ModelProvider] }
    private struct ProviderResult: Decodable { let provider: ModelProvider }
    private struct ProviderDiscovery: Decodable { let models: [ProviderModel] }
    private struct ProviderDeletion: Codable { let id: String }
    private struct ProviderStatus: Decodable { let success: Bool }
    private struct ProviderFailure: Decodable { let error: String? }

    enum TransferError: LocalizedError {
        case expired, invalid, insecure, denied, provider(String)

        var errorDescription: String? {
            switch self {
            case .expired: return "Bridge 上的原文件已过期或不存在。"
            case .invalid: return "文件或 Bridge 响应无效。"
            case .insecure: return "供应商管理需要通过 HTTPS 连接 Bridge。"
            case .denied: return "配对令牌或供应商管理令牌不正确。"
            case .provider(let message): return message
            }
        }
    }

    func listProviders(admin: String) async throws -> [ModelProvider] {
        let result: ProviderList = try await providerRequest("", admin: admin, body: Optional<ProviderDraft>.none)
        return result.providers
    }

    func saveProvider(_ draft: ProviderDraft, admin: String) async throws -> ModelProvider {
        let result: ProviderResult = try await providerRequest("", admin: admin, body: draft)
        return result.provider
    }

    func discoverModels(_ draft: ProviderDraft, admin: String) async throws -> [ProviderModel] {
        let result: ProviderDiscovery = try await providerRequest("/discover", admin: admin, body: draft)
        return result.models
    }

    func deleteProvider(_ id: String, admin: String) async throws {
        let result: ProviderStatus = try await providerRequest("/delete", admin: admin, body: ProviderDeletion(id: id))
        guard result.success else { throw TransferError.invalid }
    }

    private func providerRequest<Body: Encodable, Result: Decodable>(
        _ suffix: String, admin: String, body: Body?
    ) async throws -> Result {
        var request = try authenticatedRequest(path: "v1/providers" + suffix, method: body == nil ? "GET" : "POST", requestID: UUID())
        guard request.url?.scheme == "https" || ["127.0.0.1", "localhost", "::1"].contains(request.url?.host ?? "") else {
            throw TransferError.insecure
        }
        request.setValue(admin, forHTTPHeaderField: "X-Provider-Admin")
        if let body { request.httpBody = try JSONEncoder().encode(body) }
        let (data, response) = try await protectedSession.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw TransferError.invalid }
        switch http.statusCode {
        case 200...299:
            return try JSONDecoder().decode(Result.self, from: data)
        case 401, 403:
            throw TransferError.denied
        default:
            let reason = (try? JSONDecoder().decode(ProviderFailure.self, from: data))?.error
            throw TransferError.provider(reason ?? "Bridge 无法完成此操作（HTTP \(http.statusCode)）。")
        }
    }

    func downloadAttachment(_ attachment: AgentAttachment, jobID: UUID, to file: URL) async throws {
        guard attachment.isValid else { throw TransferError.invalid }
        let path = "v1/chat/jobs/\(jobID.uuidString.lowercased())/files/\(attachment.id.uuidString.lowercased())"
        let request = try authenticatedRequest(path: path, method: "GET", requestID: UUID())
        let (temp, response) = try await protectedSession.download(for: request)
        defer { try? FileManager.default.removeItem(at: temp) }
        guard let http = response as? HTTPURLResponse else { throw TransferError.invalid }
        if http.statusCode == 404 { throw TransferError.expired }
        if http.statusCode == 401 || http.statusCode == 403 { throw TransferError.denied }
        let size = try temp.resourceValues(forKeys: [.fileSizeKey]).fileSize
        guard http.statusCode == 200, http.mimeType == "application/octet-stream", size == attachment.size else {
            throw TransferError.invalid
        }
        try Task.checkCancellation()
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: temp, to: file)
    }

    func fetchJob(_ jobID: UUID, requestID: UUID) async throws -> AsyncChatJob {
        var request = try authenticatedRequest(
            path: "v1/chat/jobs/\(jobID.uuidString.lowercased())",
            method: "GET",
            requestID: requestID
        )
        request.timeoutInterval = 10
        return try await decode(AsyncChatJob.self, request: request, requestID: requestID)
    }

    func streamJob(
        _ jobID: UUID,
        requestID: UUID,
        onUpdate: @MainActor (AsyncChatJob) -> Void
    ) async throws -> AsyncChatJob? {
        var request = try authenticatedRequest(
            path: "v1/chat/jobs/\(jobID.uuidString.lowercased())/events",
            method: "GET",
            requestID: requestID
        )
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 30
        let (bytes, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              http.mimeType == "text/event-stream" else {
            throw AppRequestError.invalidHTTPResponse(requestID: requestID)
        }
        for try await line in bytes.lines {
            try Task.checkCancellation()
            guard let job = try Self.decodeJobEvent(line) else { continue }
            guard job.success, job.jobID == jobID, job.requestID == requestID else {
                throw AppRequestError.responseParsing(requestID: requestID)
            }
            switch job.status {
            case .completed, .failed:
                return job
            case .queued, .running:
                await onUpdate(job)
            }
        }
        return nil
    }

    static func decodeJobEvent(_ line: String) throws -> AsyncChatJob? {
        // The Bridge sends one JSON snapshot on each data line.
        guard line.hasPrefix("data: ") else { return nil }
        return try JSONDecoder().decode(AsyncChatJob.self, from: Data(line.dropFirst(6).utf8))
    }

    func send(message: String, sessionID: String, requestID: UUID) async throws -> String {
        var request = try authenticatedRequest(path: "chat", method: "POST", requestID: requestID)
        request.timeoutInterval = 150
        do {
            request.httpBody = try JSONEncoder().encode(
                ChatRequest(
                    message: message,
                    session_id: sessionID,
                    request_id: requestID.uuidString.lowercased()
                )
            )
        } catch {
            throw AppRequestError.requestEncoding(requestID: requestID)
        }
        let decoded = try await decode(ChatResponse.self, request: request, requestID: requestID)
        guard decoded.success else {
            throw AppRequestError.bridgeRejected(requestID: requestID)
        }
        let reply = (decoded.reply ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else {
            throw AppRequestError.emptyReply(requestID: requestID)
        }
        return reply
    }

    private func authenticatedRequest(
        path: String,
        method: String,
        requestID: UUID,
        environment: AppEnvironment? = nil
    ) throws -> URLRequest {
        guard let url = AppConfiguration.endpointURL(path: path, environment: environment),
              let token = AppConfiguration.bridgeToken else {
            throw AppRequestError.notConfigured(requestID: requestID)
        }
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        return request
    }

    private func decode<Response: Decodable>(
        _ type: Response.Type,
        request: URLRequest,
        requestID: UUID,
        using transport: URLSession? = nil
    ) async throws -> Response {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await (transport ?? session).data(for: request)
        } catch let error as URLError {
            throw AppRequestError.fromURL(error, requestID: requestID)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            throw AppRequestError.unknown(error, requestID: requestID)
        }
        guard let http = response as? HTTPURLResponse else {
            throw AppRequestError.invalidHTTPResponse(requestID: requestID)
        }
        guard (200...299).contains(http.statusCode) else {
            if let failure = try? JSONDecoder().decode(BridgeErrorResponse.self, from: data),
               let code = failure.error_code {
                throw AppRequestError.fromJobCode(code, requestID: requestID, httpStatus: http.statusCode)
            }
            throw AppRequestError.fromHTTPStatus(http.statusCode, requestID: requestID)
        }
        do {
            return try JSONDecoder().decode(type, from: data)
        } catch {
            throw AppRequestError.responseParsing(requestID: requestID)
        }
    }
}
