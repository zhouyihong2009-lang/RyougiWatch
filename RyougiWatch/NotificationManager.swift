import Combine
import Foundation
import UserNotifications

enum LocalNotificationDeliveryError: Error, Equatable {
    case notAuthorized
}

struct ReplyNotificationContent: Equatable {
    static let title = "Ryougi"
    static let maximumBodyCharacters = 100

    let title: String
    let body: String
    let userInfo: [String: String]

    static func make(jobID: UUID, conversationID: UUID, previewText: String?) -> Self {
        Self(
            title: title,
            body: previewText.map(previewBody(from:)) ?? "两仪式已回复",
            userInfo: [
                "job_id": jobID.uuidString.lowercased(),
                "conversation_id": conversationID.uuidString.lowercased(),
            ]
        )
    }

    static func previewBody(from text: String) -> String {
        guard !containsSensitiveContent(text) else {
            return "回复已完成（内容已隐藏）"
        }
        let normalized = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        guard !normalized.isEmpty else { return "回复已完成" }

        let prefix = "回复已完成："
        let capacity = max(0, maximumBodyCharacters - prefix.count)
        guard normalized.count > capacity else { return prefix + normalized }
        let contentCapacity = max(0, capacity - 1)
        return prefix + String(normalized.prefix(contentCapacity)) + "…"
    }

    private static func containsSensitiveContent(_ text: String) -> Bool {
        let lowered = text.lowercased()
        let markers = [
            "api key", "api_key", "authorization:", "bearer ", "password",
            "secret", "token", "-----begin", "traceback", "exception:",
        ]
        return markers.contains { lowered.contains($0) }
            || lowered.contains("\n  file \"")
    }
}

@MainActor
protocol NotificationProvider {
    func authorizationStatus() async -> NotificationStatus
    func requestAuthorization() async throws
    func notifyReplyCompleted(jobID: UUID, conversationID: UUID, previewText: String?) async throws
}

@MainActor
final class LocalNotificationProvider: NotificationProvider {
    private let center: UNUserNotificationCenter

    init(center: UNUserNotificationCenter = .current()) {
        self.center = center
    }

    func authorizationStatus() async -> NotificationStatus {
        NotificationStatus((await center.notificationSettings()).authorizationStatus)
    }

    func requestAuthorization() async throws {
        _ = try await center.requestAuthorization(options: [.alert, .sound])
    }

    func notifyReplyCompleted(jobID: UUID, conversationID: UUID, previewText: String?) async throws {
        let values = ReplyNotificationContent.make(
            jobID: jobID,
            conversationID: conversationID,
            previewText: previewText
        )
        let content = UNMutableNotificationContent()
        content.title = values.title
        content.body = values.body
        content.sound = .default
        content.categoryIdentifier = "RYOUGI_REPLY_COMPLETED"
        content.userInfo = values.userInfo
        let request = UNNotificationRequest(
            identifier: "reply-\(jobID.uuidString.lowercased())",
            content: content,
            trigger: nil
        )
        try await center.add(request)
    }
}

@MainActor
final class NotificationManager: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    @Published private(set) var authorizationStatus: NotificationStatus = .notDetermined
    @Published private(set) var pendingDeepLink: NotificationDeepLink?
    @Published private(set) var lastDeliveryErrorCode: String?

    private static let authorizationAttemptedKey = "RyougiNotificationAuthorizationAttempted"
    private let center: UNUserNotificationCenter
    private let provider: NotificationProvider

    init(
        center: UNUserNotificationCenter = .current(),
        provider: NotificationProvider? = nil
    ) {
        self.center = center
        self.provider = provider ?? LocalNotificationProvider(center: center)
        super.init()
        center.delegate = self
    }

    func configureForLaunch(requestPermission: Bool = true) async {
        await refreshStatus()
        guard requestPermission, authorizationStatus == .notDetermined,
              !UserDefaults.standard.bool(forKey: Self.authorizationAttemptedKey) else {
            return
        }
        UserDefaults.standard.set(true, forKey: Self.authorizationAttemptedKey)
        do {
            try await provider.requestAuthorization()
        } catch {
            lastDeliveryErrorCode = "LOCAL_NOTIFICATION_AUTHORIZATION_FAILED"
        }
        await refreshStatus()
    }

    func refreshStatus() async {
        authorizationStatus = await provider.authorizationStatus()
    }

    func notifyReplyCompleted(jobID: UUID, conversationID: UUID, previewText: String?) async throws {
        await refreshStatus()
        guard authorizationStatus.permitsLocalNotifications else {
            lastDeliveryErrorCode = "LOCAL_NOTIFICATION_NOT_AUTHORIZED"
            throw LocalNotificationDeliveryError.notAuthorized
        }
        do {
            try await provider.notifyReplyCompleted(
                jobID: jobID,
                conversationID: conversationID,
                previewText: previewText
            )
            lastDeliveryErrorCode = nil
        } catch {
            lastDeliveryErrorCode = "LOCAL_NOTIFICATION_SCHEDULING_FAILED"
            throw error
        }
    }

    func consumeDeepLink() {
        pendingDeepLink = nil
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        pendingDeepLink = NotificationDeepLink(
            userInfo: response.notification.request.content.userInfo
        )
        completionHandler()
    }
}
