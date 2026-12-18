import SwiftUI

@main
struct RyougiWatch2_0App: App {
    @StateObject private var notificationManager = NotificationManager()
    @StateObject private var viewModel = ChatViewModel()
    @State private var showStartupDiagnostics = true
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ChatView(viewModel: viewModel)
                .environmentObject(notificationManager)
                .sheet(isPresented: $showStartupDiagnostics) {
                    StartupDiagnosticsView()
                        .environmentObject(notificationManager)
                }
                .task {
                    viewModel.attach(notificationManager: notificationManager)
                    viewModel.handleScenePhaseBecameActive()
                    await notificationManager.configureForLaunch(requestPermission: viewModel.preferences.replyNotificationsEnabled)
                }
                .onChange(of: notificationManager.pendingDeepLink) { deepLink in
                    guard let deepLink, viewModel.conversations.contains(where: { $0.id == deepLink.conversationID }) else { return }
                    viewModel.handleNotificationDeepLink(deepLink)
                    notificationManager.consumeDeepLink()
                }
                .onChange(of: scenePhase) { phase in
                    switch phase {
                    case .active:
                        viewModel.handleScenePhaseBecameActive()
                    case .inactive, .background:
                        viewModel.handleScenePhaseBecameInactive()
                    @unknown default:
                        break
                    }
                }
        }
    }
}
