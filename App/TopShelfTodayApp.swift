import SwiftUI

@main
struct TopShelfTodayApp: App {
  @StateObject private var model = DashboardModel()
  @Environment(\.scenePhase) private var scenePhase

  var body: some Scene {
    WindowGroup {
      DashboardView(model: model)
        .preferredColorScheme(.dark)
        .task { await model.start() }
        .onChange(of: scenePhase) { _, phase in
          if phase == .active { model.resume() } else { model.pause() }
        }
        .onOpenURL { _ in model.settingsPresented = false }
    }
  }
}
