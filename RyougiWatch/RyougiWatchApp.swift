import SwiftUI

@main
struct RyougiWatchApp: App {
    @StateObject private var viewModel = ChatViewModel()
    @StateObject private var themeManager = ThemeManager()
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        WindowGroup {
            ChatView(viewModel: viewModel)
                .environmentObject(themeManager)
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
