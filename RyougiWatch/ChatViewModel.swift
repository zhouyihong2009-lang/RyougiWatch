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
    let live = LiveChat()

    let preferences: WatchPreferences
    let agentMode: Bool
    @Published var selectedAgentExtension: AgentExtension?
    private let client: OpenClawClient
    private var requestTask: Task<Void, Never>?
    private var streamTask: Task<AsyncChatJob?, Never>?
    private var cachedHealth: (health: BridgeHealth, fetchedAt: Date)?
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
        guard isDisplayingLiveReply, let liveReply = live.reply else { return history }
        return history + [liveReply]
    }

    var isDisplayingLiveReply: Bool {
        guard let pendingRequest, let liveReply = live.reply else { return false }
        return pendingRequest.conversationID == activeConversationID && pendingRequest.jobID == liveReply.jobID
    }

    init(client: OpenClawClient = OpenClawClient(), preferences: WatchPreferences? = nil, agentMode: Bool = false) {
        self.agentMode = agentMode
        self.client = client
        self.preferences = preferences ?? WatchPreferences()
        let archive = LocalHistory.load(agent: agentMode)
        let loadedErrors = ErrorHistory.load(agent: agentMode)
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
            if restoredRequest.jobID != nil { live.progress = .reconnecting }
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

    func send(_ rawText: String, useOpenClaw: Bool = false, photo: Data? = nil) {
        let model = agentMode || (useOpenClaw && photo == nil) ? nil : preferences.directModel
        enqueue(rawText, model: model, photo: photo)
    }

    private func enqueue(_ rawText: String, model: String?, photo: Data?, regenerating jobID: UUID? = nil) {
        let trimmed = rawText.trimmingCharacters(in: .whitespacesAndNewlines)
        let text = trimmed.isEmpty && photo != nil ? "请看看这张照片。" : trimmed
        guard !text.isEmpty, !isSending, !agentMode || preferences.agentEnabled else { return }
        let conversationID = activeConversationID
        guard let sessionID = activeConversation?.sessionID else { return }

        let requestID = UUID()
        let persona = preferences.persona.trimmingCharacters(in: .whitespacesAndNewlines)
        let userMessage = Message(
            role: .user,
            text: text,
            requestID: requestID,
            deliveryState: .sending,
            directModel: model,
            showThinkingSummary: agentMode || preferences.showThinkingSummary,
            thinkingLevel: preferences.thinkingLevel,
            photo: photo,
            reasoningEffort: model.flatMap { preferences.modelEfforts[$0] },
            persona: model != nil && !persona.isEmpty ? persona : nil,
            webSearch: preferences.bridgeWebSearch ? true : nil,
            agentExtension: agentMode ? selectedAgentExtension?.id : nil,
            regenerateJobID: jobID
        )
        requestState = .sending
        live.progress = .sending
        pendingRequest = PendingRequest(
            requestID: requestID,
            messageID: userMessage.id,
            conversationID: conversationID,
            sessionID: sessionID,
            text: text,
            createdAt: Date(),
            attemptCount: 1,
            state: .sending,
            thinkingLevel: userMessage.thinkingLevel,
            directModel: userMessage.directModel,
            showThinkingSummary: userMessage.showThinkingSummary,
            photo: photo,
            reasoningEffort: userMessage.reasoningEffort,
            persona: userMessage.persona,
            webSearch: userMessage.webSearch,
            agentExtension: userMessage.agentExtension,
            regenerateJobID: userMessage.regenerateJobID
        )
        append(userMessage, to: conversationID)
        startPendingRequest()
    }

    func originalQuestion(for reply: Message) -> Message? {
        guard reply.role == .assistant, let conversation = activeConversation,
              let index = conversation.messages.firstIndex(where: { $0.id == reply.id }) else { return nil }
        let earlier = conversation.messages[..<index]
        if let requestID = reply.requestID {
            return earlier.last { $0.role == .user && $0.requestID == requestID }
        }
        return earlier.last { $0.role == .user && $0.deliveryState == .sent }
    }

    func regenerate(_ reply: Message, model: String?) {
        guard let question = originalQuestion(for: reply) else { return }
        enqueue(question.text, model: agentMode ? nil : model, photo: question.photo,
                regenerating: question.regenerateJobID ?? reply.jobID)
    }

    func agentExtensions() async throws -> AgentExtensionInventory {
        try await client.agentExtensions()
    }

    func retry(messageID: UUID) {
        guard !agentMode, !isSending,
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
        live.progress = .sending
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
            thinkingLevel: previousPending?.thinkingLevel ?? message.thinkingLevel,
            directModel: previousPending?.directModel ?? message.directModel,
            showThinkingSummary: previousPending?.showThinkingSummary ?? message.showThinkingSummary,
            photo: previousPending?.photo ?? message.photo,
            reasoningEffort: previousPending?.reasoningEffort ?? message.reasoningEffort,
            persona: previousPending?.persona ?? message.persona,
            webSearch: previousPending?.webSearch ?? message.webSearch,
            regenerateJobID: previousPending?.regenerateJobID ?? message.regenerateJobID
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
            let health = try await bridgeHealth(requestID: request.requestID,
                                                refresh: request.photo != nil || request.directModel != nil)
            if agentMode && !health.supportsAgentMode {
                throw AppRequestError.fromJobCode("AGENT_UNAVAILABLE", requestID: request.requestID)
            }
            if request.webSearch == true && !health.supportsBridgeWebSearch {
                throw AppRequestError.fromJobCode("WEB_SEARCH_UNAVAILABLE", requestID: request.requestID)
            }
            if request.photo != nil && !health.supportsImages {
                throw AppRequestError.fromJobCode("PHOTO_UNSUPPORTED", requestID: request.requestID)
            }
            if request.photo != nil, let model = request.directModel, !health.supportedImageModels.contains(model) {
                throw AppRequestError.fromJobCode("PHOTO_MODEL_UNSUPPORTED", requestID: request.requestID)
            }
            if let model = request.directModel, !health.supportedDirectModels.contains(model) {
                throw AppRequestError.fromJobCode("DIRECT_MODEL_UNAVAILABLE", requestID: request.requestID)
            }
            if health.supportsAsyncJobs {
                serverMode = .async
                let thinkingLevel = request.thinkingLevel.flatMap { level in
                    health.supportedThinkingLevels.contains(level) ? level : nil
                }
                let effort = request.reasoningEffort.flatMap { selected in
                    let advertised = health.modelDetails(for: request.directModel)?.efforts ?? []
                    return advertised.contains(selected) || (advertised.isEmpty && health.supportsManualEffort)
                        ? selected : nil
                }
                let job = try await client.createJob(
                    message: request.text,
                    sessionID: request.sessionID,
                    requestID: request.requestID,
                    conversationID: request.conversationID,
                    thinkingLevel: request.directModel == nil ? thinkingLevel : nil,
                    directModel: request.directModel,
                    showThinking: request.showThinkingSummary == true,
                    photo: request.photo,
                    reasoningEffort: effort,
                    persona: health.supportsPersona ? request.persona : nil,
                    agent: agentMode,
                    agentExtension: request.agentExtension,
                    webSearch: request.webSearch == true,
                    regenerateJobID: request.regenerateJobID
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
                    await poll(jobID: job.jobID, requestID: request.requestID, firstJob: job)
                }
            } else {
                if request.directModel != nil {
                    throw AppRequestError.fromJobCode("DIRECT_MODEL_UNAVAILABLE", requestID: request.requestID)
                }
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
        live.progress = .dispatching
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

    private func poll(jobID: UUID, requestID: UUID, firstJob: AsyncChatJob? = nil) async {
        if !isAppActive, inactivePollDeadline == nil {
            inactivePollDeadline = Date().addingTimeInterval(Self.inactiveObservationSeconds)
        }
        var delay: UInt64 = isAppActive ? 1_000_000_000 : 3_000_000_000
        let clock = ContinuousClock()
        var nextStreamAttempt = clock.now
        var subscribedForeground: UUID?
        var initialJob = firstJob
        var reconnectDeadline: ContinuousClock.Instant?
        while shouldContinuePolling, !Task.isCancelled {
            do {
                let job: AsyncChatJob
                if let initial = initialJob {
                    job = initial
                    initialJob = nil
                } else {
                    job = try await client.fetchJob(jobID, requestID: requestID)
                }
                guard !Task.isCancelled, pendingRequest?.requestID == requestID else { return }
                reconnectDeadline = nil
                switch job.status {
                case .completed, .failed:
                    consume(job)
                    return
                case .queued, .running:
                    updateLiveReply(job)
                    if job.streaming == true, isAppActive,
                       subscribedForeground != foregroundID || clock.now >= nextStreamAttempt {
                        subscribedForeground = foregroundID
                        let terminal = await observeStream(jobID: jobID, requestID: requestID)
                        guard !Task.isCancelled, pendingRequest?.requestID == requestID else { return }
                        if let terminal {
                            consume(terminal)
                            return
                        }
                        nextStreamAttempt = clock.now + .seconds(2)
                        if isAppActive { live.progress = .reconnecting }
                        delay = isAppActive ? 450_000_000 : 3_000_000_000
                    }
                }
            } catch is CancellationError {
                return
            } catch let error as AppRequestError {
                if error.category == .endpointNotFound || !error.isRetryable {
                    markPendingRequestFailed(with: error)
                    persist()
                    return
                }
                if reconnectDeadline == nil {
                    reconnectDeadline = clock.now + .seconds(45)
                    record(error)
                }
                if let reconnectDeadline, clock.now >= reconnectDeadline {
                    markPendingRequestFailed(with: error)
                    persist()
                    return
                }
                live.progress = .reconnecting
            } catch {
                markPendingRequestFailed(with: AppRequestError.unknown(error, requestID: requestID))
                persist()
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
        if let activity = job.activity, live.activity != activity { live.activity = activity }
        if live.progress != job.progress { live.progress = job.progress }
        if pendingRequest?.showThinkingSummary == true, let preview = job.thinkingPreview,
           preview != live.thinkingPreview {
            live.thinkingPreview = preview
        }
        guard job.status == .running, let text = job.partialResult, !text.isEmpty,
              live.reply?.text != text else { return }
        live.reply = Message(
            id: job.jobID,
            role: .assistant,
            text: text,
            createdAt: live.reply?.createdAt ?? Date(),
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
            if let activity = job.activity, !activity.isEmpty, let request = pendingRequest,
               let conversation = conversations.firstIndex(where: { $0.id == request.conversationID }),
               let message = conversations[conversation].messages.firstIndex(where: { $0.id == request.messageID }) {
                conversations[conversation].messages[message].activity = activity
            }
            markPendingRequestFailed(with: AppRequestError.fromJobCode(job.errorCode, requestID: job.requestID))
            persist()
            return
        }
        guard job.status == .completed else { return }
        let reply = job.result?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let files = (job.attachments ?? []).filter(\.isValid)
        guard !reply.isEmpty || !files.isEmpty else {
            if pendingRequest?.requestID == job.requestID {
                markPendingRequestFailed(with: .emptyReply(requestID: job.requestID))
                persist()
            }
            return
        }

        let messageID = pendingRequest?.requestID == job.requestID ? pendingRequest?.messageID : nil
        finish(
            reply: reply,
            jobID: job.jobID,
            requestID: job.requestID,
            conversationID: job.conversationID,
            messageID: messageID,
            attachments: files,
            activity: job.activity,
            thinkingPreview: agentMode ? job.thinkingPreview : nil
        )
    }

    private func finish(
        reply: String,
        jobID: UUID?,
        requestID: UUID,
        conversationID: UUID,
        messageID: UUID?,
        attachments: [AgentAttachment] = [],
        activity: [AgentActivity]? = nil,
        thinkingPreview: String? = nil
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
                jobID: jobID,
                attachments: attachments.isEmpty ? nil : attachments,
                activity: activity,
                thinkingPreview: thinkingPreview
            )
            if !reply.isEmpty, isAppActive, pendingRequest?.requestID == requestID, activeConversationID == conversationID,
               preferences.replyDisplay == .typewriter {
                replyToRevealID = message.id
            }
            append(message, to: conversationID, shouldPersist: false)
        }
        requestErrorsByRequestID.removeValue(forKey: requestID)
        if pendingRequest?.requestID == requestID {
            pendingRequest = nil
            live.clear()
            streamTask?.cancel()
            requestState = .completed
        }
        if !isAppActive, shouldAppend, preferences.replyNotificationsEnabled, let jobID {
            let manager = notificationManager
            let preview = preferences.notificationPreview ? (reply.isEmpty ? "收到 \(attachments.count) 个附件" : reply) : nil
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

    func bridgeHealth(requestID: UUID = UUID(), refresh: Bool = false) async throws -> BridgeHealth {
        if !refresh, let cachedHealth, Date().timeIntervalSince(cachedHealth.fetchedAt) < 180 {
            return cachedHealth.health
        }
        let health = try await client.health(requestID: requestID)
        cachedHealth = (health, Date())
        return health
    }

    func refreshModelCatalog() async throws -> BridgeHealth {
        let health = try await client.refreshModelCatalog()
        cachedHealth = (health, Date())
        return health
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
        if let conversation = conversations.first(where: { $0.id == id }) {
            removeDownloads(in: conversation.messages[...])
        }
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
        ErrorHistory.save([], agent: agentMode)
    }

    private func append(_ message: Message, to conversationID: UUID, shouldPersist: Bool = true) {
        guard let index = conversations.firstIndex(where: { $0.id == conversationID }) else { return }
        var conversation = conversations[index]
        conversation.append(message)
        if conversation.messages.count > 40 {
            let overflow = conversation.messages.count - 40
            removeDownloads(in: conversation.messages.prefix(overflow))
            conversation.messages.removeFirst(overflow)
        }
        conversations[index] = conversation
        conversations.sort { $0.updatedAt > $1.updatedAt }
        if shouldPersist { persist() }
    }

    private func removeDownloads(in messages: ArraySlice<Message>) {
        for message in messages {
            for attachment in message.attachments ?? [] {
                if let file = attachment.localURL(in: AgentAttachment.downloadDirectory) {
                    try? FileManager.default.removeItem(at: file.deletingLastPathComponent())
                }
            }
        }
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
            ),
            agent: agentMode
        )
    }

    private func markPendingRequestFailed(with error: AppRequestError) {
        live.clear()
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
        ErrorHistory.save(recentErrors, agent: agentMode)
    }
}

@MainActor
final class LiveChat: ObservableObject {
    @Published var progress: ChatProgress = .sending
    @Published var reply: Message?
    @Published var thinkingPreview: String?
    @Published var activity: [AgentActivity] = []

    func clear() {
        reply = nil
        thinkingPreview = nil
        activity = []
    }
}
