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
    /// Stretches that ran with nobody touching the clock, waiting for a yes or no.
    var unsure: [Unsure] = Clock.unsure
    var toast: Toast?
    /// The task whose Move and Delete are showing. Only one row is open at a time.
    var openRow: UUID?
    /// The task being dragged to a new place in its list.
    var dragging: UUID?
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
        if unsure != Clock.unsure { unsure = Clock.unsure }
    }

    /// The mode colour, sinking a little toward ink after the day ends.
    func flood(_ hex: String, _ now: Date = .now) -> Color {
        // Half as far on a light colour, whose words are dark already.
        Color(hex: hex).mix(with: Color(hex: "#1D1C1A"), by: DayWrap.evening(now, running: runningSince != nil) * (Palette.isLight(hex) ? 0.5 : 1))
    }

    struct Toast {
        let id = UUID()
        let text: String
        /// What the button does: takes it back, unless `button` says something else.
        let undo: (() -> Void)?
        var button = "Undo"
    }

    /// With `undo`, it stays longer and offers Undo; longer still with VoiceOver, which has to get to it.
    func show(_ message: String, button: String = "Undo", undo: (() -> Void)? = nil) {
        let t = Toast(text: message, undo: undo, button: button)
        toast = t
        let voice = UIAccessibility.isVoiceOverRunning
        if voice { UIAccessibility.post(notification: .announcement, argument: undo == nil ? message : "\(message). \(button) is at the bottom of the screen.") }
        #if DEBUG
        // Held for its picture.
        if Shots.screen == "undo" || ProcessInfo.processInfo.arguments.contains("-holdToast") { return }
        #endif
        Task { @MainActor in
            try? await Task.sleep(for: .seconds(undo == nil ? 2.6 : voice ? 20 : 6))
            if toast?.id == t.id { toast = nil }
        }
    }

    /// Doing this now: the clock starts (or moves) to the task's mode, counting toward its project.
    func start(_ task: TaskItem, _ ctx: ModelContext) {
        let undo = Clock.undoable(ctx) { Clock.count(task.projectID, in: task.modeID, ctx) }
        viewID = nil
        refresh()
        let project = task.projectID.flatMap { id in Store.projects(ctx).first { $0.id == id }?.name }
        show("Clock on \(project ?? Store.mode(task.modeID, ctx)?.name ?? "it")") { undo(); self.refresh() }
    }

    /// The clock is running where this task counts.
    func isOn(_ task: TaskItem) -> Bool {
        runningSince != nil && activeID == task.modeID && (task.projectID == nil || task.projectID == projectID)
    }
}
