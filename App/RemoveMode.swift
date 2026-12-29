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
        let going = mine.filter { !$0.isHabit && (!$0.done || $0.isLetGo) }.map(TaskCopy.init)
        let habits = mine.filter(\.isHabit).map { ($0.id, $0.projectID) }
        return {
            m.isGone = false
            for (h, project) in habits {
                guard let t = try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == h })).first else { continue }
                t.modeID = id
                t.projectID = project
            }
            going.forEach { $0.bringBack(ctx) }
            try? ctx.save()
            Clock.changed(ctx)
        }
    }
}
