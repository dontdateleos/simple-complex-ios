import SwiftUI
import SwiftData

@main
struct SimpleComplexApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            FocusView()
                .environment(app)
        }
        .modelContainer(Store.container)
    }
}

/// Mirrors the shared clock so SwiftUI redraws when it changes
/// (including changes made by the widget, Siri or a Focus Filter while the app was closed).
@MainActor
@Observable
final class AppModel {
    var activeID: UUID? = Clock.activeModeID
    var runningSince: Date? = Clock.runningSince
    var block: Int = Clock.blockMinutes
    var toast: String?

    func refresh() {
        activeID = Clock.activeModeID
        runningSince = Clock.runningSince
        block = Clock.blockMinutes
    }

    func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            if toast == message { toast = nil }
        }
    }
}
