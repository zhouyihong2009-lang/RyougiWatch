import Foundation

struct OpenClawClient {
    private struct ChatRequest: Encodable {
        let message: String
        let session_id: String
        let request_id: String
    }

    private struct ChatResponse: Decodable {
        let reply: String?
        let success: Bool
    }

    private let session: URLSession

    init() {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 60
        configuration.timeoutIntervalForResource = 120
        configuration.waitsForConnectivity = true
        session = URLSession(configuration: configuration)
    }

    func send(message: String, sessionID: String, requestID: UUID) async throws -> String {
        guard let url = AppConfiguration.bridgeURL,
              let token = AppConfiguration.bridgeToken else {
            throw AppRequestError.notConfigured(requestID: requestID)
        }

        var request = URLRequest(url: url)
        request.timeoutInterval = 60
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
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

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: request)
        } catch let error as URLError {
            throw AppRequestError.fromURL(error, requestID: requestID)
        } catch is CancellationError {
            throw AppRequestError.fromURL(URLError(.cancelled), requestID: requestID)
        } catch {
            throw AppRequestError.unknown(error, requestID: requestID)
        }

        guard let http = response as? HTTPURLResponse else {
            throw AppRequestError.invalidHTTPResponse(requestID: requestID)
        }

        guard (200...299).contains(http.statusCode) else {
            throw AppRequestError.fromHTTPStatus(http.statusCode, requestID: requestID)
        }

        let decoded: ChatResponse
        do {
            decoded = try JSONDecoder().decode(ChatResponse.self, from: data)
        } catch {
            throw AppRequestError.responseParsing(requestID: requestID)
        }

        guard decoded.success else {
            throw AppRequestError.bridgeRejected(requestID: requestID)
        }

        let reply = (decoded.reply ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !reply.isEmpty else {
            throw AppRequestError.emptyReply(requestID: requestID)
        }
        return reply
    }
}
