import SwiftUI
import SwiftData

/// Everything a task holds, so it can be put back the way it was.
struct TaskCopy {
    private let id: UUID, modeID: UUID, projectID: UUID?, title: String, done: Bool, doneAt: Date?, createdAt: Date
    private let note: String, stepsJSON: String, repeatDays: String, ticksJSON: String, origin: String
    let isHabit: Bool
    private let target: Int, focusDay: String, letGoAt: Date?, symbol: String

    init(_ t: TaskItem) {
        id = t.id; modeID = t.modeID; projectID = t.projectID; title = t.title; done = t.done; doneAt = t.doneAt
        createdAt = t.createdAt; note = t.note; stepsJSON = t.stepsJSON; repeatDays = t.repeatDays; ticksJSON = t.ticksJSON
        origin = t.origin; isHabit = t.isHabit; target = t.target; focusDay = t.focusDay; letGoAt = t.letGoAt; symbol = t.symbol
    }

    /// Back into the list after a delete.
    func bringBack(_ ctx: ModelContext) {
        let t = TaskItem(modeID: modeID, projectID: projectID, title: title, createdAt: createdAt)
        t.id = id; t.note = note; t.stepsJSON = stepsJSON; t.repeatDays = repeatDays
        t.origin = origin; t.isHabit = isHabit; t.target = target; t.symbol = symbol
        ctx.insert(t)
        apply(t)
        try? ctx.save()
    }

    /// Only what a tick, a move or a let go changes: a title you've edited since stays edited.
    func putBack(_ ctx: ModelContext) {
        let id = id
        guard let t = try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })).first else { return }
        t.modeID = modeID
        t.projectID = projectID
        apply(t)
        try? ctx.save()
    }

    private func apply(_ t: TaskItem) {
        t.done = done; t.doneAt = doneAt; t.ticksJSON = ticksJSON; t.focusDay = focusDay; t.letGoAt = letGoAt
    }
}

/// The dark line at the bottom that says what just happened, with Undo when it can be taken back.
struct ToastBar: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        ZStack {
            if let t = app.toast {
                HStack(spacing: 14) {
                    Text(t.text).lineLimit(2)
                    if let undo = t.undo {
                        Button(t.button) { withAnimation(.snappy) { undo() }; app.toast = nil }
                            .fontWeight(.bold)
                            .fixedSize()
                            .frame(minWidth: 44, minHeight: 44)
                            .contentShape(Rectangle())
                            .buttonStyle(.plain)
                    }
                }
                .font(.subheadline)
                .padding(.leading, 18).padding(.trailing, t.undo == nil ? 18 : 12)
                .padding(.vertical, t.undo == nil ? 12 : 2)
                .background(Color.ink, in: RoundedRectangle(cornerRadius: 24))
                .foregroundStyle(Color.paper)
                .padding(.horizontal, 16)
                .padding(.bottom, 24)
                .transition(.move(edge: .bottom).combined(with: .opacity))
                .id(t.id)
            }
        }
        .animation(.spring(duration: 0.3), value: app.toast?.id)
    }
}
