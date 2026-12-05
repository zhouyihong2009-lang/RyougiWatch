import Foundation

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
        let thinking_level: ThinkingLevel?
        let model: String?
        let show_thinking: Bool?
        let photo: Data?
    }

    private let session: URLSession

    init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let configuration = URLSessionConfiguration.ephemeral
            configuration.timeoutIntervalForRequest = 60
            configuration.timeoutIntervalForResource = 650
            self.session = URLSession(configuration: configuration)
        }
    }

    func health(requestID: UUID = UUID()) async throws -> BridgeHealth {
        guard let url = AppConfiguration.endpointURL(path: "health") else {
            throw AppRequestError.notConfigured(requestID: requestID)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 5
        request.httpMethod = "GET"
        return try await decode(BridgeHealth.self, request: request, requestID: requestID)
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
        photo: Data? = nil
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
                    retry_failed: true,
                    thinking_level: thinkingLevel,
                    model: directModel,
                    show_thinking: showThinking ? true : nil,
                    photo: photo
                )
            )
        } catch {
            throw AppRequestError.requestEncoding(requestID: requestID)
        }
        return try await decode(AsyncChatJob.self, request: request, requestID: requestID)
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
        requestID: UUID
    ) async throws -> Response {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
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
