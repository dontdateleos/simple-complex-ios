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
                #if DEBUG
                .overlay { if Shots.screen == nil { Splash() } }
                .overlay { if Shots.screen == "glance" { GlanceGallery() } }
                #else
                .overlay { Splash() }
                #endif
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
    /// The project the running clock counts toward.
    var projectID: UUID? = Clock.projectID
    var toast: String?
    /// The mode you're looking at, when it isn't the one the clock is running in. Browsing never moves the clock.
    var viewID: UUID?

    /// The mode on screen.
    var shownID: UUID? { viewID ?? activeID }

    func refresh() {
        // When the clock's mode changes (play, a calendar event, a place), the screen follows it.
        if Clock.activeModeID != activeID { viewID = nil }
        activeID = Clock.activeModeID
        runningSince = Clock.runningSince
        block = Clock.blockMinutes
        projectID = Clock.projectID
    }

    func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            if toast == message { toast = nil }
        }
    }
}
