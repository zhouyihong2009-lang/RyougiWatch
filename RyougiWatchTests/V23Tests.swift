import Network
import UserNotifications
import XCTest
@testable import RyougiWatchV23

@MainActor
private final class TestNotificationProvider: NotificationProvider {
    var status: NotificationStatus
    var delivered: ReplyNotificationContent?

    init(status: NotificationStatus) {
        self.status = status
    }

    func authorizationStatus() async -> NotificationStatus { status }
    func requestAuthorization() async throws { status = .authorized }

    func notifyReplyCompleted(jobID: UUID, conversationID: UUID, previewText: String?) async throws {
        delivered = ReplyNotificationContent.make(
            jobID: jobID,
            conversationID: conversationID,
            previewText: previewText
        )
    }
}

final class V23ModelTests: XCTestCase {
    func testNotificationStatusMapping() {
        XCTAssertEqual(NotificationStatus(.notDetermined), .notDetermined)
        XCTAssertEqual(NotificationStatus(.authorized), .authorized)
        XCTAssertEqual(NotificationStatus(.denied), .denied)
        XCTAssertEqual(NotificationStatus(.provisional), .provisional)
        XCTAssertTrue(NotificationStatus(.authorized).permitsLocalNotifications)
        XCTAssertFalse(NotificationStatus(.denied).permitsLocalNotifications)
    }

    func testReplyNotificationPreviewAndIdentifiers() {
        let jobID = UUID()
        let conversationID = UUID()
        let text = String(repeating: "回答 内容\n", count: 30)
        let content = ReplyNotificationContent.make(
            jobID: jobID,
            conversationID: conversationID,
            previewText: text
        )
        XCTAssertEqual(content.title, "Ryougi")
        XCTAssertTrue(content.body.hasPrefix("回复已完成："))
        XCTAssertLessThanOrEqual(content.body.count, ReplyNotificationContent.maximumBodyCharacters)
        XCTAssertFalse(content.body.contains("\n"))
        XCTAssertEqual(content.userInfo["job_id"], jobID.uuidString.lowercased())
        XCTAssertEqual(content.userInfo["conversation_id"], conversationID.uuidString.lowercased())
        XCTAssertEqual(
            ReplyNotificationContent.previewBody(from: "Authorization: Bearer hidden"),
            "回复已完成（内容已隐藏）"
        )
    }

    func testReplyNotificationWithoutPreviewKeepsDeepLink() {
        let jobID = UUID()
        let conversationID = UUID()
        let content = ReplyNotificationContent.make(jobID: jobID, conversationID: conversationID, previewText: nil)
        XCTAssertEqual(content.body, "两仪式已回复")
        XCTAssertEqual(content.userInfo["job_id"], jobID.uuidString.lowercased())
        XCTAssertEqual(content.userInfo["conversation_id"], conversationID.uuidString.lowercased())
    }

    @MainActor
    func testWatchPreferencesPersistAndPreserveFirstLaunchDefaults() throws {
        let domain = "RyougiPreferencesTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = WatchPreferences(defaults: defaults)
        XCTAssertEqual(settings.replyDisplay, .typewriter)
        XCTAssertEqual(settings.typingSpeed, .standard)
        XCTAssertEqual(settings.chatTextSize, .system)
        XCTAssertTrue(settings.replyNotificationsEnabled)
        XCTAssertTrue(settings.notificationPreview)
        XCTAssertEqual(settings.thinkingLevel, .off)

        settings.replyDisplay = .complete
        settings.typingSpeed = .fast
        settings.chatTextSize = .larger
        settings.replyNotificationsEnabled = false
        settings.notificationPreview = false
        settings.thinkingLevel = .high

        let restored = WatchPreferences(defaults: defaults)
        XCTAssertEqual(restored.replyDisplay, .complete)
        XCTAssertEqual(restored.typingSpeed, .fast)
        XCTAssertEqual(restored.chatTextSize, .larger)
        XCTAssertFalse(restored.replyNotificationsEnabled)
        XCTAssertFalse(restored.notificationPreview)
        XCTAssertEqual(restored.thinkingLevel, .high)
    }

    @MainActor
    func testLocalNotificationProviderAuthorizationGate() async throws {
        let deniedProvider = TestNotificationProvider(status: .denied)
        let deniedManager = NotificationManager(provider: deniedProvider)
        do {
            try await deniedManager.notifyReplyCompleted(
                jobID: UUID(), conversationID: UUID(), previewText: "done"
            )
            XCTFail("Denied notifications must not schedule")
        } catch LocalNotificationDeliveryError.notAuthorized {
            XCTAssertNil(deniedProvider.delivered)
        }

        let authorizedProvider = TestNotificationProvider(status: .authorized)
        let authorizedManager = NotificationManager(provider: authorizedProvider)
        try await authorizedManager.notifyReplyCompleted(
            jobID: UUID(), conversationID: UUID(), previewText: "done"
        )
        XCTAssertNotNil(authorizedProvider.delivered)
    }

    func testJobDecodingAndStateMachine() throws {
        let data = #"{"success":true,"job_id":"d2719b27-f22e-4e25-a17a-29bc4720040f","request_id":"fc94f7d3-f2e0-4248-b212-545c91806eb1","conversation_id":"785d3435-a03e-4024-ad68-b777b2cc4866","status":"completed","result":"done","completed_at":1789000000.0}"#.data(using: .utf8)!
        let job = try JSONDecoder().decode(AsyncChatJob.self, from: data)
        XCTAssertEqual(job.status, .completed)
        XCTAssertEqual(job.result, "done")
        XCTAssertEqual(job.completedAt, 1_789_000_000)
        XCTAssertNil(job.streaming)
        XCTAssertNil(job.partialResult)
        XCTAssertEqual(job.status.requestLifecycleState, .completed)
        XCTAssertEqual(AsyncJobStatus.queued.requestLifecycleState, .waitingForReply)
        XCTAssertEqual(AsyncJobStatus.failed.requestLifecycleState, .failed)
    }

    func testJobStreamDecodesRunningTextAndSkipsKeepalives() throws {
        XCTAssertNil(try OpenClawClient.decodeJobEvent(": heartbeat"))
        XCTAssertNil(try OpenClawClient.decodeJobEvent(""))
        let snapshot = try XCTUnwrap(OpenClawClient.decodeJobEvent(
            #"data: {"success":true,"job_id":"d2719b27-f22e-4e25-a17a-29bc4720040f","request_id":"fc94f7d3-f2e0-4248-b212-545c91806eb1","conversation_id":"785d3435-a03e-4024-ad68-b777b2cc4866","status":"running","streaming":true,"partial_result":"第一段\n第二段"}"#
        ))
        XCTAssertEqual(snapshot.status, .running)
        XCTAssertEqual(snapshot.streaming, true)
        XCTAssertEqual(snapshot.partialResult, "第一段\n第二段")
        XCTAssertNil(snapshot.result)
    }

    func testStreamingReplyRevealsOneCharacterAtATimeAcrossSnapshots() {
        var reveal = ReplyTextReveal(text: "你好", isLive: true)
        XCTAssertEqual(reveal.visibleText, "你")

        reveal.advance()
        XCTAssertEqual(reveal.visibleText, "你好")
        XCTAssertFalse(reveal.hasPendingCharacters)

        reveal.updateTarget("你好👩🏽‍💻！")
        XCTAssertEqual(reveal.visibleText, "你好")
        reveal.advance()
        XCTAssertEqual(reveal.visibleText, "你好👩🏽‍💻")
        reveal.advance()
        XCTAssertEqual(reveal.visibleText, "你好👩🏽‍💻！")
        XCTAssertFalse(reveal.hasPendingCharacters)
    }

    func testStreamingReplyReconcilesCorrectionsInTheFinalText() {
        var reveal = ReplyTextReveal(text: "你号", isLive: true)
        reveal.advance()
        XCTAssertEqual(reveal.visibleText, "你号")

        reveal.updateTarget("你好。")
        XCTAssertEqual(reveal.visibleText, "你")
        reveal.advance()
        XCTAssertEqual(reveal.visibleText, "你好")
        reveal.advance()
        XCTAssertEqual(reveal.visibleText, "你好。")
    }

    func testSavedReplyIsFullyVisibleOnFirstDisplay() {
        let reveal = ReplyTextReveal(text: "已保存的回复", isLive: false)
        XCTAssertEqual(reveal.visibleText, "已保存的回复")
        XCTAssertFalse(reveal.hasPendingCharacters)
    }

    func testDuplicateResultPrevention() {
        let jobID = UUID()
        let message = Message(role: .assistant, text: "done", jobID: jobID)
        let conversation = Conversation(messages: [message])
        XCTAssertFalse(AsyncResultDeduplicator.shouldInsert(jobID: jobID, conversations: [conversation]))
        XCTAssertTrue(AsyncResultDeduplicator.shouldInsert(jobID: UUID(), conversations: [conversation]))
    }

    func testLegacyFallbackCapabilityMapping() throws {
        let legacy = try JSONDecoder().decode(
            BridgeHealth.self,
            from: #"{"success":true,"status":"ok","mode":"cli"}"#.data(using: .utf8)!
        )
        XCTAssertFalse(legacy.supportsAsyncJobs)
        let current = try JSONDecoder().decode(
            BridgeHealth.self,
            from: #"{"success":true,"status":"ok","mode":"cli","capabilities":["async_chat_jobs","persistent_job_results"]}"#.data(using: .utf8)!
        )
        XCTAssertTrue(current.supportsAsyncJobs)
    }

    func testThinkingLevelsOnlyOfferRecognizedBridgeValues() throws {
        let health = try JSONDecoder().decode(
            BridgeHealth.self,
            from: Data(#"{"success":true,"status":"ok","mode":"openclaw-gateway","thinking_levels":["off","high","max","future"]}"#.utf8)
        )
        XCTAssertEqual(health.supportedThinkingLevels, [.off, .high, .max])
    }

    func testBridgeTokenTrimsWhitespaceFromBuildSettings() {
        XCTAssertEqual(AppConfiguration.normalizedBridgeToken("  bridge-token \n"), "bridge-token")
        XCTAssertNil(AppConfiguration.normalizedBridgeToken(" \n"))
        XCTAssertNil(AppConfiguration.normalizedBridgeToken("replace-with-your-token"))
    }

    func testProductionConfigurationRejectsLocalEndpoint() {
        let invalid = AppConfiguration.validate(
            environment: .production,
            productionURL: URL(string: "http://127.0.0.1:8787")!,
            tokenConfigured: true,
            releaseRequiresProduction: true
        )
        XCTAssertFalse(invalid.isValid)
        XCTAssertEqual(invalid.technicalCode, "PRODUCTION_URL_NOT_HTTPS")

        let localHTTPS = AppConfiguration.validate(
            environment: .production,
            productionURL: URL(string: "https://127.0.0.1:8787")!,
            tokenConfigured: true,
            releaseRequiresProduction: true
        )
        XCTAssertFalse(localHTTPS.isValid)
        XCTAssertEqual(localHTTPS.technicalCode, "PRODUCTION_URL_IS_LOCAL")

        let valid = AppConfiguration.validate(
            environment: .production,
            productionURL: URL(string: "https://bridge.example.net:17032")!,
            tokenConfigured: true,
            releaseRequiresProduction: true
        )
        XCTAssertTrue(valid.isValid)
    }

    func testNWPathMapping() {
        XCTAssertEqual(WatchNetworkStatus(.satisfied), .satisfied)
        XCTAssertEqual(WatchNetworkStatus(.unsatisfied), .unsatisfied)
        XCTAssertEqual(WatchNetworkStatus(.requiresConnection), .requiresConnection)
    }

    func testHTTPErrorMapping() {
        let id = UUID()
        XCTAssertEqual(AppRequestError.fromHTTPStatus(401, requestID: id).category, .authentication)
        XCTAssertEqual(AppRequestError.fromHTTPStatus(404, requestID: id).category, .endpointNotFound)
        XCTAssertEqual(AppRequestError.fromHTTPStatus(500, requestID: id).category, .bridgeServer)
    }

    func testTimeoutMapping() {
        let error = AppRequestError.fromURL(URLError(.timedOut), requestID: UUID())
        XCTAssertEqual(error.category, .timeout)
        XCTAssertEqual(error.technicalCode, "NSURLErrorTimedOut")
    }

    func testOfflineTunnelAndTLSMapping() {
        let id = UUID()
        XCTAssertEqual(
            AppRequestError.fromURL(URLError(.notConnectedToInternet), requestID: id).category,
            .offline
        )
        XCTAssertEqual(
            AppRequestError.fromURL(URLError(.cannotFindHost), requestID: id).stage,
            .tunnelOrServer
        )
        XCTAssertEqual(
            AppRequestError.fromURL(URLError(.secureConnectionFailed), requestID: id).category,
            .secureConnection
        )
    }

    func testNotificationDeepLinkParsing() {
        let jobID = UUID()
        let conversationID = UUID()
        let link = NotificationDeepLink(userInfo: [
            "job_id": jobID.uuidString,
            "conversation_id": conversationID.uuidString,
        ])
        XCTAssertEqual(link?.jobID, jobID)
        XCTAssertEqual(link?.conversationID, conversationID)
        XCTAssertNil(NotificationDeepLink(userInfo: ["job_id": "invalid"]))
    }

    func testPendingAsyncJobRestoration() throws {
        let message = Message(role: .user, text: "hello", requestID: UUID(), deliveryState: .sending)
        let conversation = Conversation(messages: [message])
        let jobID = UUID()
        let pending = PendingRequest(
            requestID: message.requestID!,
            messageID: message.id,
            conversationID: conversation.id,
            sessionID: conversation.sessionID,
            text: message.text,
            createdAt: Date(),
            attemptCount: 1,
            state: .waitingForReply,
            jobID: jobID
        )
        let archive = ConversationArchive(
            activeConversationID: conversation.id,
            conversations: [conversation],
            pendingRequest: pending
        )
        let restored = try JSONDecoder().decode(
            ConversationArchive.self,
            from: JSONEncoder().encode(archive)
        )
        XCTAssertEqual(restored.pendingRequest?.jobID, jobID)
        XCTAssertEqual(restored.pendingRequest?.state, .waitingForReply)
    }

    func testDiagnosticsSnapshotRoundTrip() throws {
        let snapshot = StartupDiagnosticsSnapshot(
            completedAt: Date(),
            rows: [DiagnosticRow(layer: .bridge, level: .success, summary: "Online", durationMS: 12)]
        )
        let decoded = try JSONDecoder().decode(
            StartupDiagnosticsSnapshot.self,
            from: JSONEncoder().encode(snapshot)
        )
        XCTAssertEqual(decoded, snapshot)
    }
}
