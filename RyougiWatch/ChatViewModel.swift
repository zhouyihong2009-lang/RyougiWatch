import Combine
import Foundation

@MainActor
final class ChatViewModel: ObservableObject {
    @Published private(set) var conversations: [Conversation]
    @Published private(set) var activeConversationID: UUID
    @Published private(set) var requestState: RequestLifecycleState = .idle
    @Published private(set) var pendingRequest: PendingRequest?
    @Published private(set) var recentErrors: [ErrorHistoryEntry]
    @Published private(set) var serverMode: ServerCompatibilityMode = .unknown
    @Published private(set) var replyToRevealID: UUID?
    @Published private var liveReply: Message?

    let preferences: WatchPreferences
    private let client: OpenClawClient
    private var requestTask: Task<Void, Never>?
    private var streamTask: Task<AsyncChatJob?, Never>?
    private var requestErrorsByRequestID: [UUID: AppRequestError]
    private var isAppActive = true
    private var foregroundID = UUID()
    private var inactivePollDeadline: Date?
    private weak var notificationManager: NotificationManager?

    private static let inactiveObservationSeconds: TimeInterval = 30

    var isSending: Bool {
        switch requestState {
        case .sending, .receiving, .waitingForReply: return true
        case .idle, .completed, .failed: return false
        }
    }

    var activeConversation: Conversation? {
        conversations.first { $0.id == activeConversationID }
    }

    var messages: [Message] {
        let history = activeConversation?.messages ?? []
        guard isDisplayingLiveReply, let liveReply else { return history }
        return history + [liveReply]
    }

    var isDisplayingLiveReply: Bool {
        guard let pendingRequest, let liveReply else { return false }
        return pendingRequest.conversationID == activeConversationID && pendingRequest.jobID == liveReply.jobID
    }

    init(client: OpenClawClient = OpenClawClient(), preferences: WatchPreferences? = nil) {
        self.client = client
        self.preferences = preferences ?? WatchPreferences()
        let archive = LocalHistory.load()
        let loadedErrors = ErrorHistory.load()
        let restoredRequest: PendingRequest? = archive.pendingRequest
        var restoredErrors: [UUID: AppRequestError] = [:]
        for entry in loadedErrors.reversed() {
            restoredErrors[entry.requestID] = entry.appError
        }
        recentErrors = loadedErrors
        requestErrorsByRequestID = restoredErrors

        if let activeID = archive.activeConversationID,
           archive.conversations.contains(where: { $0.id == activeID }) {
            conversations = archive.conversations
            activeConversationID = activeID
        } else if let first = archive.conversations.first {
            conversations = archive.conversations
            activeConversationID = first.id
        } else {
            let conversation = Conversation()
            conversations = [conversation]
            activeConversationID = conversation.id
        }

        pendingRequest = restoredRequest
        if let restoredRequest {
            requestState = restoredRequest.state
            if restoredRequest.jobID != nil {
                serverMode = .async
            }
            if let pendingError = restoredRequest.error?.appError {
                requestErrorsByRequestID[restoredRequest.requestID] = pendingError
            }
            setMessageDeliveryState(
                restoredRequest.messageID,
                in: restoredRequest.conversationID,
                to: restoredRequest.state == .failed ? .failed : .sending
            )
        }
        persist()
    }

    func attach(notificationManager: NotificationManager) {
        self.notificationManager = notificationManager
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
            state: .sending,
            thinkingLevel: preferences.thinkingLevel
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

        let previousPending: PendingRequest? = pendingRequest?.messageID == messageID ? pendingRequest : nil
        let requestID = message.requestID ?? previousPending?.requestID ?? UUID()
        if let error = requestErrorsByRequestID[requestID], !error.isRetryable { return }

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
            attemptCount: (previousPending?.attemptCount ?? 1) + 1,
            state: .sending,
            jobID: nil,
            thinkingLevel: previousPending?.thinkingLevel ?? preferences.thinkingLevel
        )
        persist()
        startPendingRequest()
    }

    func handleScenePhaseBecameActive() {
        if !isAppActive { foregroundID = UUID() }
        isAppActive = true
        inactivePollDeadline = nil
        if pendingRequest?.state != .failed, pendingRequest != nil, requestTask == nil {
            startPendingRequest()
        }
    }

    func handleScenePhaseBecameInactive() {
        isAppActive = false
        streamTask?.cancel()
        if pendingRequest?.state == .waitingForReply {
            inactivePollDeadline = Date().addingTimeInterval(Self.inactiveObservationSeconds)
            if requestTask == nil {
                startPendingRequest()
            }
        }
        persist()
    }

    func handleNotificationDeepLink(_ deepLink: NotificationDeepLink) {
        if !conversations.contains(where: { $0.id == deepLink.conversationID }) {
            conversations.insert(Conversation(id: deepLink.conversationID), at: 0)
        }
        activeConversationID = deepLink.conversationID
        guard !contains(jobID: deepLink.jobID) else {
            persist()
            return
        }
        Task { [weak self] in
            guard let self else { return }
            do {
                let job = try await self.client.fetchJob(deepLink.jobID, requestID: deepLink.jobID)
                self.consume(job)
            } catch let error as AppRequestError {
                self.record(error)
            } catch {
                self.record(AppRequestError.unknown(error, requestID: deepLink.jobID))
            }
            self.persist()
        }
    }

    private func startPendingRequest() {
        guard requestTask == nil,
              let pendingRequest,
              pendingRequest.state != .failed else { return }
        requestTask = Task { [weak self] in
            guard let self else { return }
            await self.performPendingRequest()
            self.requestTask = nil
        }
    }

    private func performPendingRequest() async {
        guard let request = pendingRequest else { return }
        if let jobID = request.jobID {
            await poll(jobID: jobID, requestID: request.requestID)
            return
        }

        do {
            let health = try await client.health()
            if health.supportsAsyncJobs {
                serverMode = .async
                let thinkingLevel = request.thinkingLevel.flatMap { level in
                    health.supportedThinkingLevels.contains(level) ? level : nil
                }
                let job = try await client.createJob(
                    message: request.text,
                    sessionID: request.sessionID,
                    requestID: request.requestID,
                    conversationID: request.conversationID,
                    thinkingLevel: thinkingLevel
                )
                guard var current = pendingRequest, current.requestID == request.requestID else { return }
                current.jobID = job.jobID
                current.state = .waitingForReply
                pendingRequest = current
                requestState = .waitingForReply
                persist()
                if job.status == .completed || job.status == .failed {
                    consume(job)
                } else {
                    await poll(jobID: job.jobID, requestID: request.requestID)
                }
            } else {
                serverMode = .legacy
                await performLegacyRequest(request)
            }
        } catch is CancellationError {
            // The job may already exist. Reusing request_id on the next active
            // transition safely discovers it through Bridge idempotency.
        } catch let error as AppRequestError {
            markPendingRequestFailed(with: error)
        } catch {
            markPendingRequestFailed(with: AppRequestError.unknown(error, requestID: request.requestID))
        }
        persist()
    }

    private func performLegacyRequest(_ request: PendingRequest) async {
        guard var current = pendingRequest, current.requestID == request.requestID else { return }
        current.state = .receiving
        pendingRequest = current
        requestState = .receiving
        persist()
        do {
            let reply = try await client.send(
                message: request.text,
                sessionID: request.sessionID,
                requestID: request.requestID
            )
            finish(
                reply: reply,
                jobID: nil,
                requestID: request.requestID,
                conversationID: request.conversationID,
                messageID: request.messageID
            )
        } catch is CancellationError {
            return
        } catch let error as AppRequestError {
            markPendingRequestFailed(with: error)
        } catch {
            markPendingRequestFailed(with: AppRequestError.unknown(error, requestID: request.requestID))
        }
    }

    private func poll(jobID: UUID, requestID: UUID) async {
        if !isAppActive, inactivePollDeadline == nil {
            inactivePollDeadline = Date().addingTimeInterval(Self.inactiveObservationSeconds)
        }
        var delay: UInt64 = isAppActive ? 1_000_000_000 : 3_000_000_000
        var subscribedForeground: UUID?
        while shouldContinuePolling, !Task.isCancelled {
            do {
                let job = try await client.fetchJob(jobID, requestID: requestID)
                guard !Task.isCancelled, pendingRequest?.requestID == requestID else { return }
                switch job.status {
                case .completed, .failed:
                    consume(job)
                    return
                case .queued, .running:
                    updateLiveReply(job)
                    if job.streaming == true, isAppActive, subscribedForeground != foregroundID {
                        subscribedForeground = foregroundID
                        let terminal = await observeStream(jobID: jobID, requestID: requestID)
                        guard !Task.isCancelled, pendingRequest?.requestID == requestID else { return }
                        if let terminal {
                            consume(terminal)
                            return
                        }
                        continue
                    }
                }
            } catch is CancellationError {
                return
            } catch let error as AppRequestError {
                // A transient poll error must not convert a server-side job to
                // failed. Record it once and retry when the app becomes active.
                record(error)
                return
            } catch {
                record(AppRequestError.unknown(error, requestID: requestID))
                return
            }
            do {
                try await Task.sleep(nanoseconds: delay)
            } catch {
                return
            }
            delay = min(UInt64(Double(delay) * 1.6), 5_000_000_000)
            if !isAppActive {
                delay = max(delay, 3_000_000_000)
            }
        }
        persist()
    }

    private func observeStream(jobID: UUID, requestID: UUID) async -> AsyncChatJob? {
        let task = Task { [weak self, client] in
            try? await client.streamJob(jobID, requestID: requestID) { [weak self] job in
                guard self?.isAppActive == true else { return }
                self?.updateLiveReply(job)
            }
        }
        streamTask = task
        defer { streamTask = nil }
        return await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func updateLiveReply(_ job: AsyncChatJob) {
        guard pendingRequest?.requestID == job.requestID, pendingRequest?.jobID == job.jobID else { return }
        guard job.status == .running, let text = job.partialResult, !text.isEmpty else {
            if liveReply != nil { liveReply = nil }
            return
        }
        guard liveReply?.text != text else { return }
        liveReply = Message(
            id: job.jobID,
            role: .assistant,
            text: text,
            createdAt: liveReply?.createdAt ?? Date(),
            requestID: job.requestID,
            jobID: job.jobID
        )
    }

    private var shouldContinuePolling: Bool {
        if isAppActive { return true }
        guard let inactivePollDeadline else { return false }
        return Date() < inactivePollDeadline
    }

    private func consume(_ job: AsyncChatJob) {
        guard job.success else { return }
        if job.status == .failed {
            guard pendingRequest?.requestID == job.requestID else { return }
            let status = job.errorCode == "OPENCLAW_TIMEOUT" ? 504 : 502
            markPendingRequestFailed(with: AppRequestError.fromHTTPStatus(status, requestID: job.requestID))
            return
        }
        guard job.status == .completed,
              let reply = job.result?.trimmingCharacters(in: .whitespacesAndNewlines),
              !reply.isEmpty else { return }

        let messageID = pendingRequest?.requestID == job.requestID ? pendingRequest?.messageID : nil
        finish(
            reply: reply,
            jobID: job.jobID,
            requestID: job.requestID,
            conversationID: job.conversationID,
            messageID: messageID
        )
    }

    private func finish(
        reply: String,
        jobID: UUID?,
        requestID: UUID,
        conversationID: UUID,
        messageID: UUID?
    ) {
        if let messageID {
            setMessageDeliveryState(messageID, in: conversationID, to: .sent)
        } else {
            setDeliveryState(for: requestID, in: conversationID, to: .sent)
        }
        let shouldAppend = jobID.map { !contains(jobID: $0) } ?? true
        if shouldAppend {
            let message = Message(
                id: jobID ?? UUID(),
                role: .assistant,
                text: reply,
                requestID: requestID,
                jobID: jobID
            )
            if isAppActive, pendingRequest?.requestID == requestID, activeConversationID == conversationID,
               preferences.replyDisplay == .typewriter {
                replyToRevealID = message.id
            }
            append(message, to: conversationID, shouldPersist: false)
        }
        requestErrorsByRequestID.removeValue(forKey: requestID)
        if pendingRequest?.requestID == requestID {
            pendingRequest = nil
            liveReply = nil
            streamTask?.cancel()
            requestState = .completed
        }
        if !isAppActive, shouldAppend, preferences.replyNotificationsEnabled, let jobID {
            let manager = notificationManager
            let preview = preferences.notificationPreview ? reply : nil
            Task { [weak self, weak manager] in
                do {
                    try await manager?.notifyReplyCompleted(
                        jobID: jobID,
                        conversationID: conversationID,
                        previewText: preview
                    )
                } catch LocalNotificationDeliveryError.notAuthorized {
                    // Permission status is visible in Startup Diagnostics. Chat
                    // completion remains successful and error history stays useful.
                } catch {
                    self?.record(.localNotificationFailed(requestID: requestID))
                }
            }
        }
        persist()
    }

    func replyRevealDidStart(_ messageID: UUID) {
        if replyToRevealID == messageID { replyToRevealID = nil }
    }

    func fetchThinkingLevels() async throws -> [ThinkingLevel] {
        try await client.health().supportedThinkingLevels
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
        guard conversations.contains(where: { $0.id == id }) else { return }
        if activeConversationID != id { replyToRevealID = nil }
        activeConversationID = id
        persist()
    }

    func deleteConversation(_ id: UUID) {
        guard pendingRequest?.conversationID != id else { return }
        conversations.removeAll { $0.id == id }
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

    private func append(_ message: Message, to conversationID: UUID, shouldPersist: Bool = true) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        var conversation = conversations[index]
        conversation.append(message)
        if conversation.messages.count > 40 {
            conversation.messages.removeFirst(conversation.messages.count - 40)
        }
        conversations[index] = conversation
        conversations.sort { $0.updatedAt > $1.updatedAt }
        if shouldPersist { persist() }
    }

    private func contains(jobID: UUID) -> Bool {
        !AsyncResultDeduplicator.shouldInsert(jobID: jobID, conversations: conversations)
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
        liveReply = nil
        streamTask?.cancel()
        guard var current = pendingRequest else {
            requestState = .failed
            record(error)
            return
        }
        current.state = .failed
        current.error = ErrorHistoryEntry(error: error)
        pendingRequest = current
        requestState = .failed
        setMessageDeliveryState(current.messageID, in: current.conversationID, to: .failed)
        record(error)
    }

    private func setMessageDeliveryState(_ messageID: UUID, in conversationID: UUID, to state: MessageDeliveryState) {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = conversations[conversationIndex].messages.firstIndex(where: { $0.id == messageID }) else {
            return
        }
        conversations[conversationIndex].messages[messageIndex].deliveryState = state
    }

    private func setDeliveryState(for requestID: UUID, in conversationID: UUID, to state: MessageDeliveryState) {
        guard let conversationIndex = conversations.firstIndex(where: { $0.id == conversationID }),
              let messageIndex = conversations[conversationIndex].messages.firstIndex(where: {
                  $0.role == .user && $0.requestID == requestID
              }) else { return }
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
