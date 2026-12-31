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

/// "Was this Website?" for a stretch with no project where you ticked one project's tasks. It asks; it never fills it in by itself.
struct ProjectAsk {
    let session: Session
    let project: Project
    let count: Int

    /// Stretches you said to leave.
    static let key = "projectAsk.left"

    /// The latest stretch to ask about: five minutes or more, with every project task ticked in it from the same project.
    static func find(in sessions: [Session], done: [TaskItem], projects: [Project], skipping left: Set<String>) -> ProjectAsk? {
        guard !projects.isEmpty, !done.isEmpty else { return nil }
        for s in sessions where !left.contains(s.id.uuidString) && s.end.timeIntervalSince(s.start) >= 300 {
            let ticked = done.filter { t in
                guard t.projectID != nil, t.modeID == s.modeID, let at = t.doneAt else { return false }
                return at >= s.start && at <= s.end
            }
            let ids = Set(ticked.compactMap(\.projectID))
            if ids.count == 1, let p = projects.first(where: { $0.id == ids.first && $0.modeID == s.modeID }) {
                return ProjectAsk(session: s, project: p, count: ticked.count)
            }
        }
        return nil
    }
}

struct ProjectAskCard: View {
    let ask: ProjectAsk
    let leave: () -> Void
    @Environment(\.modelContext) private var ctx

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Was this \(ask.project.name)?")
                .font(.title3.weight(.heavy)).tracking(-0.4)
                .foregroundStyle(Color.ink)
            Text("\(when(ask.session)). You ticked \(ask.count == 1 ? "one of its tasks" : "\(ask.count) of its tasks") in that time.")
                .font(.subheadline).foregroundStyle(Color.mute)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 6) {
                Button("Yes, count it") {
                    withAnimation(.snappy) { ask.session.projectID = ask.project.id; try? ctx.save() }
                }
                .font(.subheadline.weight(.bold))
                .padding(.horizontal, 16).frame(minHeight: 44)
                .foregroundStyle(Color.paper)
                .background(Color.ink, in: Capsule())
                Button("Leave it") {
                    leave()
                    // Only recent stretches are ever asked about, so a short list is plenty.
                    let kept = (Store.defaults.stringArray(forKey: ProjectAsk.key) ?? []) + [ask.session.id.uuidString]
                    Store.defaults.set(Array(kept.suffix(60)), forKey: ProjectAsk.key)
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
    }

    /// "Today, 9:10 AM to 9:55 AM"
    private func when(_ s: Session) -> String {
        let cal = Calendar.current
        let day = cal.isDateInToday(s.start) ? "Today" : cal.isDateInYesterday(s.start) ? "Yesterday" : s.start.formatted(.dateTime.weekday(.wide))
        return "\(day), \(s.start.formatted(date: .omitted, time: .shortened)) to \(s.end.formatted(date: .omitted, time: .shortened))"
    }
}
