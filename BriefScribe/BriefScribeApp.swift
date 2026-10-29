import SwiftUI

@main
@MainActor
struct BriefScribeApp: App {
    @Environment(\.scenePhase) private var scenePhase
    @State private var workspace = WorkspaceModel()

    var body: some Scene {
        WindowGroup {
            ContentView(model: workspace)
                .onChange(of: scenePhase) { _, newPhase in
                    guard newPhase != .active else {
                        return
                    }
                    Task {
                        await workspace.handleSceneDeactivation()
                    }
                }
        }
    }
}
