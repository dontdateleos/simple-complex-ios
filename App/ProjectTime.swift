import SwiftUI
import SwiftData

/// "7h 10m this week", kept up to date while the clock runs. Shows the fallback until there's a minute to show.
struct ProjectWeek: View {
    let id: UUID
    var fallback = ""
    @Environment(\.modelContext) private var ctx

    var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { _ in
            let t = Clock.projectTotal(id, ctx)
            Text(t >= 60 ? "\(fmt(t)) this week" : fallback)
        }
    }
}

/// Under the chips when a project is picked: its hours, and the button that moves the clock to it.
/// Looking at a project never moves time; this button does.
struct ProjectHeader: View {
    let project: Project
    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app

    private var live: Bool { app.runningSince != nil && app.projectID == project.id }

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                ProjectWeek(id: project.id, fallback: "No time yet this week")
                    .font(.title3.weight(.heavy))
                    .tracking(-0.4)
                    .foregroundStyle(Color.ink)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                TimelineView(.periodic(from: .now, by: 30)) { _ in
                    let ever = Clock.projectTotal(project.id, ever: true, ctx)
                    let line = [ever >= 60 ? "\(fmt(ever)) so far" : nil, project.goal.isEmpty ? nil : project.goal]
                        .compactMap { $0 }.joined(separator: " · ")
                    if !line.isEmpty {
                        Text(line).font(.footnote).foregroundStyle(Color.mute).monospacedDigit().lineLimit(2)
                    }
                }
            }
            Spacer(minLength: 0)
            Button {
                Clock.count(live ? nil : project.id, in: project.modeID, ctx)
                app.refresh()
            } label: {
                HStack(spacing: 7) {
                    if live { RoughCircle().fill(Color.ink).frame(width: 9, height: 9) }
                    Text(live ? "Counting here" : "Count time here")
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16)
                .frame(minHeight: 44)
                .foregroundStyle(live ? Color.ink : Color.paper)
                .background(live ? Color.card : Color.ink, in: Capsule())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .accessibilityHint(live ? "Stops counting toward \(project.name). The clock keeps running" : "Counts the clock's time toward \(project.name)")
            .sensoryFeedback(.selection, trigger: live)
        }
        .padding(.top, 14)
        .padding(.bottom, 6)
    }
}

/// "Was this Print Run?" for a stretch with no project where you ticked one project's tasks. It asks; it never fills it in by itself.
struct ProjectAsk: View {
    let mode: UUID
    @Environment(\.modelContext) private var ctx
    @Query private var sessions: [Session]
    @Query(filter: #Predicate<TaskItem> { $0.done }) private var done: [TaskItem]
    @Query private var projects: [Project]
    @State private var left = Set(Store.defaults.stringArray(forKey: ProjectAsk.key) ?? [])

    private static let key = "projectAsk.left"

    init(mode: UUID) {
        self.mode = mode
        // Looking back three days is enough to remember what it was.
        let from = Calendar.current.date(byAdding: .day, value: -3, to: Calendar.current.startOfDay(for: .now))!
        _sessions = Query(filter: #Predicate<Session> { $0.modeID == mode && $0.start > from && $0.projectID == nil },
                          sort: \Session.start, order: .reverse)
    }

    /// The latest stretch to ask about: five minutes or more, with every project task ticked in it from the same project.
    private var ask: (session: Session, project: Project, count: Int)? {
        for s in sessions where !left.contains(s.id.uuidString) && s.end.timeIntervalSince(s.start) >= 300 {
            let ticked = done.filter { t in
                guard t.projectID != nil, t.modeID == mode, let at = t.doneAt else { return false }
                return at >= s.start && at <= s.end
            }
            let ids = Set(ticked.compactMap(\.projectID))
            if ids.count == 1, let p = projects.first(where: { $0.id == ids.first && $0.modeID == mode }) { return (s, p, ticked.count) }
        }
        return nil
    }

    var body: some View {
        if let a = ask {
            VStack(alignment: .leading, spacing: 6) {
                Text("Was this \(a.project.name)?")
                    .font(.title3.weight(.heavy)).tracking(-0.4)
                    .foregroundStyle(Color.ink)
                Text("\(when(a.session)). You ticked \(a.count == 1 ? "one of its tasks" : "\(a.count) of its tasks") in that time.")
                    .font(.subheadline).foregroundStyle(Color.mute)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 6) {
                    Button("Yes, count it") {
                        withAnimation(.snappy) { a.session.projectID = a.project.id; try? ctx.save() }
                    }
                    .font(.subheadline.weight(.bold))
                    .padding(.horizontal, 16).frame(minHeight: 44)
                    .foregroundStyle(Color.paper)
                    .background(Color.ink, in: Capsule())
                    Button("Leave it") {
                        withAnimation(.snappy) { _ = left.insert(a.session.id.uuidString) }
                        // Only recent stretches are ever asked about, so a short list is plenty.
                        let kept = (Store.defaults.stringArray(forKey: Self.key) ?? []) + [a.session.id.uuidString]
                        Store.defaults.set(Array(kept.suffix(60)), forKey: Self.key)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 14).frame(minHeight: 44)
                    .foregroundStyle(Color.mute)
                }
                .buttonStyle(.plain)
                .padding(.top, 6)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color.card, in: RoundedRectangle(cornerRadius: 22))
            .padding(.bottom, 14)
            .transition(.opacity)
        }
    }

    /// "Today, 9:10 AM to 9:55 AM"
    private func when(_ s: Session) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(s.start) ? "Today" : cal.isDateInYesterday(s.start) ? "Yesterday" : s.start.formatted(.dateTime.weekday(.wide))
        return "\(day), \(s.start.formatted(date: .omitted, time: .shortened)) to \(s.end.formatted(date: .omitted, time: .shortened))"
    }
}
