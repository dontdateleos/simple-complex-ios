import SwiftUI
import SwiftData

@main
struct SimpleComplexApp: App {
    @UIApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()

    var body: some Scene {
        WindowGroup {
            FocusView()
                #if DEBUG
                .overlay { if Shots.screen == nil || Shots.screen == "splash" { Splash(frozen: Shots.at) } }
                .overlay { if Shots.screen == "glance" { GlanceGallery() } }
                #else
                .overlay { Splash() }
                #endif
                // After the overlays, or the opening can't see it and the app stops at launch.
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

    /// The mode colour, sinking a little toward ink after the day ends.
    func flood(_ hex: String, _ now: Date = .now) -> Color {
        Color(hex: hex).mix(with: Color(hex: "#1D1C1A"), by: DayWrap.evening(now, running: runningSince != nil))
    }

    func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.6))
            if toast == message { toast = nil }
        }
    }
}
