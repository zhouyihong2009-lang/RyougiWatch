import Foundation
import Combine

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var conversations: [Conversation]
    @Published private(set) var activeConversationID: UUID
    @Published private(set) var requestState: RequestLifecycleState = .idle
    @Published private(set) var pendingRequest: PendingRequest?
    @Published private(set) var recentErrors: [ErrorHistoryEntry]

    private let client: OpenClawClient
    private var requestTask: Task<Void, Never>?
    private var requestErrorsByRequestID: [UUID: AppRequestError]

    var isSending: Bool {
        requestState == .sending || requestState == .receiving
    }

    var activeConversation: Conversation? {
        conversations.first { $0.id == activeConversationID }
    }

    var messages: [Message] {
        activeConversation?.messages ?? []
    }

    init(client: OpenClawClient = OpenClawClient()) {
        self.client = client
        let archive = LocalHistory.load()
        let loadedErrors = ErrorHistory.load()
        let restoredRequest = archive.pendingRequest
        var restoredErrors: [UUID: AppRequestError] = [:]
        for entry in loadedErrors.reversed() {
            restoredErrors[entry.requestID] = entry.appError
        }
        self.recentErrors = loadedErrors
        self.requestErrorsByRequestID = restoredErrors
        if let activeID = archive.activeConversationID,
           archive.conversations.contains(where: { $0.id == activeID }) {
            self.conversations = archive.conversations
            self.activeConversationID = activeID
        } else if let first = archive.conversations.first {
            self.conversations = archive.conversations
            self.activeConversationID = first.id
        } else {
            let conversation = Conversation()
            self.conversations = [conversation]
            self.activeConversationID = conversation.id
        }

        if var restoredRequest {
            let wasInterrupted = restoredRequest.state == .sending || restoredRequest.state == .receiving
            if restoredRequest.state == .sending || restoredRequest.state == .receiving {
                restoredRequest.state = .failed
            }
            self.pendingRequest = restoredRequest
            self.requestState = restoredRequest.state
            if let pendingError = restoredRequest.error?.appError {
                requestErrorsByRequestID[restoredRequest.requestID] = pendingError
            }
            setMessageDeliveryState(
                restoredRequest.messageID,
                in: restoredRequest.conversationID,
                to: restoredRequest.state == .failed ? .failed : .sending
            )
            if restoredRequest.state == .failed,
               requestErrorsByRequestID[restoredRequest.requestID] == nil {
                let restoredError = AppRequestError.interrupted(requestID: restoredRequest.requestID)
                restoredRequest.error = ErrorHistoryEntry(error: restoredError)
                self.pendingRequest = restoredRequest
                requestErrorsByRequestID[restoredRequest.requestID] = restoredError
                if wasInterrupted {
                    record(restoredError)
                }
            }
        } else {
            self.pendingRequest = nil
        }
        persist()
    }

    func send(_ rawText: String) {
        let text = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isSending else { return }

        let conversationID = activeConversationID
        guard let sessionID = activeConversation?.sessionID else { return }

        let requestID = UUID()
        let userMessage = Message(
            role: .user,
            text: text,
            requestID: requestID,
            deliveryState: .sending
        )
        requestState = .sending
        pendingRequest = PendingRequest(
            requestID: requestID,
            messageID: userMessage.id,
            conversationID: conversationID,
            sessionID: sessionID,
            text: text,
            createdAt: Date(),
            attemptCount: 1,
            state: .sending
        )
        append(userMessage, to: conversationID)
        startPendingRequest()
    }

    func retry(messageID: UUID) {
        guard !isSending,
              let conversationIndex = conversations.firstIndex(where: { conversation in
                  conversation.messages.contains(where: { $0.id == messageID })
              }),
              let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }

        let conversation = conversations[conversationIndex]
        let message = conversation.messages[messageIndex]
        guard message.role == .user, message.deliveryState == .failed else { return }

        let previousPending = pendingRequest?.messageID == messageID ? pendingRequest : nil
        let requestID = message.requestID ?? previousPending?.requestID ?? UUID()
        let attemptCount = (previousPending?.attemptCount ?? 1) + 1
        if let error = requestErrorsByRequestID[requestID], !error.isRetryable {
            return
        }

        requestErrorsByRequestID.removeValue(forKey: requestID)
        requestState = .sending
        setMessageDeliveryState(messageID, in: conversation.id, to: .sending)
        pendingRequest = PendingRequest(
            requestID: requestID,
            messageID: messageID,
            conversationID: conversation.id,
            sessionID: conversation.sessionID,
            text: message.text,
            createdAt: previousPending?.createdAt ?? message.createdAt,
            attemptCount: attemptCount,
            state: .sending
        )
        persist()
        startPendingRequest()
    }

    func handleScenePhaseBecameActive() {
        guard requestTask == nil,
              var pendingRequest,
              pendingRequest.state == .sending || pendingRequest.state == .receiving else {
            return
        }
        pendingRequest.state = .failed
        let interruptionError = AppRequestError.interrupted(requestID: pendingRequest.requestID)
        pendingRequest.error = ErrorHistoryEntry(error: interruptionError)
        self.pendingRequest = pendingRequest
        requestState = .failed
        setMessageDeliveryState(
            pendingRequest.messageID,
            in: pendingRequest.conversationID,
            to: .failed
        )
        record(interruptionError)
        persist()
    }

    func handleScenePhaseBecameInactive() {
        // Persist only. Do not cancel a request just because the UI dimmed or left the foreground.
        persist()
    }

    private func startPendingRequest() {
        guard requestTask == nil, pendingRequest != nil else { return }
        requestTask = Task { [weak self] in
            await self?.performPendingRequest()
        }
    }

    private func performPendingRequest() async {
        guard var pendingRequest else {
            requestTask = nil
            return
        }

        pendingRequest.state = .receiving
        self.pendingRequest = pendingRequest
        requestState = .receiving
        persist()

        do {
            let reply = try await client.send(
                message: pendingRequest.text,
                sessionID: pendingRequest.sessionID,
                requestID: pendingRequest.requestID
            )
            setMessageDeliveryState(
                pendingRequest.messageID,
                in: pendingRequest.conversationID,
                to: .sent
            )
            append(
                Message(role: .assistant, text: reply),
                to: pendingRequest.conversationID,
                shouldPersist: false
            )
            requestErrorsByRequestID.removeValue(forKey: pendingRequest.requestID)
            requestState = .completed
            self.pendingRequest = nil
        } catch let error as AppRequestError {
            markPendingRequestFailed(with: error)
        } catch is CancellationError {
            markPendingRequestFailed(
                with: AppRequestError.fromURL(
                    URLError(.cancelled),
                    requestID: pendingRequest.requestID
                )
            )
        } catch let error as URLError {
            markPendingRequestFailed(
                with: AppRequestError.fromURL(error, requestID: pendingRequest.requestID)
            )
        } catch {
            markPendingRequestFailed(
                with: AppRequestError.unknown(error, requestID: pendingRequest.requestID)
            )
        }
        requestTask = nil
        persist()
    }

    func newConversation() {
        guard !isSending else { return }
        let conversation = Conversation()
        conversations.insert(conversation, at: 0)
        activeConversationID = conversation.id
        persist()
    }

    func resetCurrentConversation() {
        newConversation()
    }

    func selectConversation(_ id: UUID) {
        guard !isSending, conversations.contains(where: { $0.id == id }) else { return }
        activeConversationID = id
        persist()
    }

    func deleteConversation(_ id: UUID) {
        guard !isSending else { return }
        conversations.removeAll { $0.id == id }
        if pendingRequest?.conversationID == id {
            if let requestID = pendingRequest?.requestID {
                requestErrorsByRequestID.removeValue(forKey: requestID)
            }
            pendingRequest = nil
            requestState = .idle
        }
        if conversations.isEmpty {
            let conversation = Conversation()
            conversations = [conversation]
            activeConversationID = conversation.id
        } else if activeConversationID == id {
            activeConversationID = conversations[0].id
        }
        persist()
    }

    func error(for message: Message) -> AppRequestError? {
        guard let requestID = requestID(for: message) else { return nil }
        return requestErrorsByRequestID[requestID]
    }

    func diagnosticError(for message: Message) -> AppRequestError {
        error(for: message) ?? AppRequestError.interrupted(requestID: requestID(for: message) ?? message.id)
    }

    func clearErrorHistory() {
        recentErrors.removeAll()
        ErrorHistory.save([])
    }

    private func append(
        _ message: Message,
        to conversationID: UUID,
        shouldPersist: Bool = true
    ) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        var conversation = conversations[index]
        conversation.append(message)
        if conversation.messages.count > 40 {
            conversation.messages.removeFirst(conversation.messages.count - 40)
        }
        conversations[index] = conversation
        conversations.sort { $0.updatedAt > $1.updatedAt }
        if shouldPersist {
            persist()
        }
    }

    private func persist() {
        LocalHistory.save(
            ConversationArchive(
                activeConversationID: activeConversationID,
                conversations: conversations,
                pendingRequest: pendingRequest
            )
        )
    }

    private func markPendingRequestFailed(with error: AppRequestError) {
        guard var pendingRequest else {
            requestState = .failed
            record(error)
            return
        }
        pendingRequest.state = .failed
        pendingRequest.error = ErrorHistoryEntry(error: error)
        self.pendingRequest = pendingRequest
        requestState = .failed
        setMessageDeliveryState(
            pendingRequest.messageID,
            in: pendingRequest.conversationID,
            to: .failed
        )
        record(error)
    }

    private func setMessageDeliveryState(
        _ messageID: UUID,
        in conversationID: UUID,
        to state: MessageDeliveryState
    ) {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        conversations[conversationIndex].messages[messageIndex].deliveryState = state
    }

    private func requestID(for message: Message) -> UUID? {
        message.requestID ?? (pendingRequest?.messageID == message.id ? pendingRequest?.requestID : nil)
    }

    private func record(_ error: AppRequestError) {
        requestErrorsByRequestID[error.requestID] = error
        let entry = ErrorHistoryEntry(error: error)
        recentErrors.removeAll { $0.id == entry.id }
        recentErrors.insert(entry, at: 0)
        if recentErrors.count > 20 {
            recentErrors.removeLast(recentErrors.count - 20)
        }
        ErrorHistory.save(recentErrors)
    }
}
