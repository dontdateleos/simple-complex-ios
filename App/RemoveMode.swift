import SwiftUI
import SwiftData

extension Store {
    /// Delete a mode, with Undo: it comes back with its open tasks and its habits where they were.
    @MainActor
    static func removeMode(_ m: Mode, _ ctx: ModelContext, _ app: AppModel) {
        let undo = removable(m, ctx)
        deleteMode(m, ctx)
        app.refresh()
        app.show("Deleted \(m.name)") { undo(); app.refresh() }
    }

    /// What it takes to put the mode back, noted before it goes.
    @MainActor
    static func removable(_ m: Mode, _ ctx: ModelContext) -> () -> Void {
        let id = m.id
        let mine = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.modeID == id }))) ?? []
        let going = mine.filter { !$0.isHabit && (!$0.done || $0.isLetGo || $0.repeats) }.map(TaskCopy.init)
        let habits = mine.filter(\.isHabit).map { ($0.id, $0.projectID) }
        let active = Clock.activeModeID == id, ran = active && Clock.isRunning, at = Date.now
        return {
            m.isGone = false
            defaults.set((defaults.stringArray(forKey: "restDeleted") ?? []).filter { $0 != id.uuidString }, forKey: "restDeleted")
            for (h, project) in habits {
                guard let t = try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == h })).first else { continue }
                t.modeID = id
                t.projectID = project
            }
            going.forEach { $0.bringBack(ctx) }
            try? ctx.save()
            // The clock was here: it carries on, unless you've started it somewhere else since.
            if active && !Clock.isRunning {
                if ran { Clock.start(id, ctx, from: at) } else { Clock.activeModeID = id }
            }
            Clock.changed(ctx)
        }
    }
}
