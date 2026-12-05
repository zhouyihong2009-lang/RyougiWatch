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
    func testTextAttachmentKeepsItsNameAndTextThroughSaveAndSend() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = WatchAttachmentStore(directory: directory)
        let content = "第一行\n```\n末尾  "
        let attachment = try WatchAttachment(name: "笔记.md", text: content)
        try store.save(attachment)
        try store.save(WatchAttachment(name: "笔记.md", text: content))
        XCTAssertEqual(try store.load(), [attachment])
        let message = try attachment.message(instruction: "总结")
        let payload = try XCTUnwrap(message.components(separatedBy: "\n").last)
        let data = Data(payload.utf8)
        XCTAssertEqual(try JSONDecoder().decode([String: String].self, from: data), [
            "filename": "笔记.md", "content": content,
        ])
        try store.remove(attachment)
        XCTAssertEqual(try store.load(), [])
    }

    func testTextAttachmentExportPreservesNameAndUTF8Bytes() async throws {
        let contents = "第一行\n```\n末尾  "
        let attachment = try WatchAttachment(name: "demo.md", text: contents)
        let exported = try await attachment.exported(as: .plainText)
        XCTAssertEqual(attachment.name, "demo.md")
        XCTAssertEqual(exported, Data(contents.utf8))
    }

    func testAttachmentReplyRequiresCompleteFenceAndSafeFilename() async throws {
        let blocks = await ReplyBlock.parse("````file:report.txt\nA\n```\nB\n````")
        guard case .attachment(let attachment) = blocks.first else {
            return XCTFail("Expected an attachment")
        }
        XCTAssertEqual(attachment.name, "report.txt")
        XCTAssertEqual(attachment.text, "A\n```\nB")
        let unsafe = await ReplyBlock.parse("```file:../report.txt\nA\n```")
        XCTAssertEqual(unsafe, [.code(language: "file:../report.txt", text: "A")])
        XCTAssertThrowsError(try WatchAttachment(name: "large.txt", text: String(repeating: "中", count: 1400)))
    }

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
        XCTAssertFalse(settings.showThinkingSummary)
        XCTAssertNil(settings.directModel)

        settings.replyDisplay = .complete
        settings.typingSpeed = .fast
        settings.chatTextSize = .larger
        settings.replyNotificationsEnabled = false
        settings.notificationPreview = false
        settings.thinkingLevel = .high
        settings.showThinkingSummary = true
        settings.directModel = "vendor/fast"

        let restored = WatchPreferences(defaults: defaults)
        XCTAssertEqual(restored.replyDisplay, .complete)
        XCTAssertEqual(restored.typingSpeed, .fast)
        XCTAssertEqual(restored.chatTextSize, .larger)
        XCTAssertFalse(restored.replyNotificationsEnabled)
        XCTAssertFalse(restored.notificationPreview)
        XCTAssertEqual(restored.thinkingLevel, .high)
        XCTAssertTrue(restored.showThinkingSummary)
        XCTAssertEqual(restored.directModel, "vendor/fast")
    }

    @MainActor
    func testThemeAccentDefaultsAndPersists() throws {
        let domain = "RyougiThemePreferenceTests.\(UUID())"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }

        let settings = WatchPreferences(defaults: defaults)
        XCTAssertEqual(settings.themeAccent, .crimson)

        settings.themeAccent = .jade
        let restored = WatchPreferences(defaults: defaults)
        XCTAssertEqual(restored.themeAccent, .jade)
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

    func testLongReplyCatchesUpWithoutSplittingGraphemes() {
        var reply = ReplyTextReveal(text: String(repeating: "👩🏽‍💻", count: 250), isLive: true)
        reply.advanceFrame(for: .standard)
        XCTAssertGreaterThan(reply.visibleText.count, 1)
        XCTAssertLessThan(reply.visibleText.count, 250)
        XCTAssertTrue(reply.visibleText.allSatisfy { $0 == "👩🏽‍💻" })
    }

    func testNewConversationGetsAnIndependentSession() {
        let first = Conversation()
        let second = Conversation()
        XCTAssertNotEqual(first.sessionID, second.sessionID)
        XCTAssertEqual(Conversation(id: first.id).sessionID, first.sessionID)
    }

    func testReplyPreservesCodeAndSeparatesMathFromMarkdown() async {
        let markdown = "**计算**\n\n"
            + String(repeating: "\u{60}", count: 3) + "swift\nlet x = 2\n"
            + String(repeating: "\u{60}", count: 3) + "\n\n$$x^2 + 1$$"
        let blocks = await ReplyBlock.parse(markdown)
        XCTAssertEqual(blocks.count, 3)
        XCTAssertTrue(blocks.contains(.code(language: "swift", text: "let x = 2")))
        XCTAssertTrue(blocks.contains(.formula("x^2 + 1")))
    }

    func testPhotoMessageRoundTripsThroughHistory() throws {
        let bytes = Data([255, 216, 255, 217])
        let message = Message(role: .user, text: "看看这张照片", photo: bytes)
        let restored = try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(message))
        XCTAssertEqual(restored.photo, bytes)
        XCTAssertEqual(restored.text, message.text)
        let plain = Message(role: .user, text: "你好")
        XCTAssertNil(try JSONDecoder().decode(Message.self, from: JSONEncoder().encode(plain)).photo)
    }

    func testUnknownJobErrorsCannotEchoPrivateUpstreamDetails() {
        let id = UUID()
        let known = AppRequestError.fromJobCode("DIRECT_AUTH_FAILED", requestID: id, httpStatus: 401)
        XCTAssertEqual(known.httpStatus, 401)
        XCTAssertFalse(known.isRetryable)
        XCTAssertEqual(ErrorHistoryEntry(error: known).appError.title, known.title)
        let unknown = AppRequestError.fromJobCode("Unexpected upstream string", requestID: id)
        XCTAssertEqual(unknown.technicalCode, "OPENCLAW_UNAVAILABLE")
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

    func testRuntimeBridgeURLValidationAndNormalization() {
        XCTAssertEqual(
            AppConfiguration.validatedBaseURL(" https://bridge.example.net/api/ "),
            URL(string: "https://bridge.example.net/api")
        )
        XCTAssertEqual(
            AppConfiguration.validatedBaseURL("http://127.0.0.1:8787"),
            URL(string: "http://127.0.0.1:8787")
        )
        XCTAssertNil(AppConfiguration.validatedBaseURL(""))
        XCTAssertNil(AppConfiguration.validatedBaseURL("ftp://bridge.example.net"))
        XCTAssertNil(AppConfiguration.validatedBaseURL("https://user:password@bridge.example.net"))
        XCTAssertNil(AppConfiguration.validatedBaseURL("https://bridge.example.net?token=value"))
        XCTAssertNil(AppConfiguration.validatedBaseURL("https://replace-with-your-host.invalid"))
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
