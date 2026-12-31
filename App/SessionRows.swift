import SwiftUI
import SwiftData

/// Everything a session holds, so a delete can be taken back.
@MainActor
struct SessionCopy {
    private let id: UUID, modeID: UUID, projectID: UUID?, start: Date, end: Date

    init(_ s: Session) { id = s.id; modeID = s.modeID; projectID = s.projectID; start = s.start; end = s.end }

    func bringBack(_ ctx: ModelContext) {
        let s = Session(modeID: modeID, start: start, end: end, projectID: projectID)
        s.id = id
        ctx.insert(s)
        try? ctx.save()
        Clock.changed(ctx)
    }

    /// Delete it, with Undo.
    static func delete(_ s: Session, _ ctx: ModelContext, _ app: AppModel) {
        let copy = SessionCopy(s)
        ctx.delete(s)
        try? ctx.save()
        Clock.changed(ctx)
        app.show("Session deleted") { copy.bringBack(ctx) }
    }
}

/// One day's sessions, newest first, each a tap from its times, then a way to add one that was missed.
struct SessionRows: View {
    let day: Date
    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query private var projects: [Project]
    @Query(sort: \Session.start) private var sessions: [Session]
    @Environment(\.dynamicTypeSize) private var type
    @State private var editing: TimeEditTarget?

    var body: some View {
        // As they were saved, so each can be opened, even two that overlap.
        let spans = Clock.spans(on: day, ctx, raw: true).sorted { $0.start < $1.start }
        VStack(alignment: .leading, spacing: 0) {
            ForEach(spans.reversed()) { s in
                Button { edit(s, among: spans) } label: { row(s, last: s.id == spans.last?.id) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Change its times or mode")
                    .contextMenu { if !s.live { Button("Delete session", role: .destructive) { delete(s.id) } } }
            }
            add(FixTime.free(spans, on: day))
        }
        .sheet(item: $editing) { TimeEditSheet(target: $0) }
    }

    private func row(_ s: Span, last: Bool) -> some View {
        let m = modes.first { $0.id == s.modeID }
        let now = s.live && last && Calendar.current.isDateInToday(day)
        // The arrow stays beside the words at every text size.
        return HStack(spacing: 12) {
            Beside(spacing: type.isAccessibilitySize ? 4 : 12) {
                HStack(spacing: 12) {
                    RoughCircle().fill(Palette.dot(m?.colorHex ?? "#9A958D")).frame(width: 10, height: 10)
                    Text((m?.name ?? "Deleted mode") + (projects.first { $0.id == s.projectID }.map { " · \($0.name)" } ?? "")).lineLimit(1)
                }
                if !type.isAccessibilitySize { Spacer(minLength: 8) }
                Text("\(clock(s.start))–\(now ? "now" : clock(s.end)) · \(fmt(s.duration))")
                    .font(.subheadline).foregroundStyle(Color.mute).monospacedDigit()
            }
            if type.isAccessibilitySize { Spacer(minLength: 0) }
            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
        }
        .foregroundStyle(Color.ink)
        .padding(.vertical, type.isAccessibilitySize ? 8 : 0)
        .frame(minHeight: 48)
        .contentShape(Rectangle())
    }

    /// One free stretch opens straight away; with several, you pick which.
    @ViewBuilder
    private func add(_ free: [FixTime.Gap]) -> some View {
        let label = HStack(spacing: 10) {
            Image(systemName: "plus").font(.footnote.weight(.semibold))
            Text("Add time").fontWeight(.semibold)
        }
        .font(.subheadline)
        .foregroundStyle(Color.ink)
        .frame(minHeight: 48)
        .contentShape(Rectangle())

        if free.count == 1 {
            Button { editing = .gap(free[0]) } label: { label }.buttonStyle(.plain)
        } else if free.count > 1 {
            Menu {
                ForEach(free) { g in Button("\(clock(g.start)) – \(clock(g.end))") { editing = .gap(g) } }
            } label: { label }
        }
    }

    private func clock(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    private func delete(_ id: UUID) {
        if let s = sessions.first(where: { $0.id == id }) { SessionCopy.delete(s, ctx, app) }
    }

    /// Open a session to move its ends. Its start can go back into the one before, which then ends there: a switch made
    /// late is fixed in one go. Its end stops at the next. The running one only moves its start.
    private func edit(_ s: Span, among spans: [Span]) {
        let cal = Calendar.current
        let dayStart = cal.startOfDay(for: s.start)
        // The running stretch moves as one, even when it has changed project partway or began before midnight.
        if s.live, let since = Clock.runningSince {
            let before = sessions.filter { $0.end <= since }.max { $0.end < $1.end }
            editing = .live(since: since, lower: max(before.map(room) ?? .distantPast, cal.startOfDay(for: since)), before: before)
            return
        }
        guard let saved = sessions.first(where: { $0.id == s.id }) else { return }
        let others = spans.filter { $0.id != s.id }
        let previous = others.filter { !$0.live && $0.end <= s.start }.max { $0.end < $1.end }
        let before = previous.flatMap { p in sessions.first { $0.id == p.id } }
        let lower = max(before.map(room) ?? dayStart, dayStart)
        let upper = others.map(\.start).filter { $0 >= s.end }.min() ?? min(.now, cal.date(byAdding: .day, value: 1, to: dayStart)!)
        editing = .session(saved, lower: lower, upper: max(upper, s.end), before: before)
    }

    /// How far back into a session the next one can reach: all but its first minute.
    private func room(_ s: Session) -> Date { min(s.start.addingTimeInterval(60), s.end) }
}

/// A past day, opened from History to fix it.
struct DaySheet: View {
    let day: Date
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Environment(\.dynamicTypeSize) private var type
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query private var sessions: [Session]

    var body: some View {
        // Read, so the strip redraws when a session changes.
        let _ = sessions.count
        let spans = Clock.spans(on: day, ctx)
        let sum = spans.reduce(0) { $0 + $1.duration }
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    Text(sum >= 60 ? "\(fmt(sum)) tracked" : "Nothing tracked.")
                        .foregroundStyle(Color.mute)
                        .padding(.bottom, 14)
                    DayStrip(spans: spans, day: day, color: { s in Palette.dot(modes.first { $0.id == s.modeID }?.colorHex ?? "#9A958D") },
                             height: 52, showNow: false)
                        .padding(.bottom, 14)
                    SessionRows(day: day)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 48)
            }
            .background(Color.paper)
            // The month is always short: "Wednesday, December 30" is cut off even at the usual text size.
            .navigationTitle(day.formatted(type.isAccessibilitySize ? .dateTime.weekday(.abbreviated).day().month(.abbreviated)
                                                                    : .dateTime.weekday(.wide).day().month(.abbreviated)))
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } } }
            .tint(Color.ink)
        }
        .overlay(alignment: .bottom) { ToastBar() }
    }
}

/// The past day being fixed.
struct PastDay: Identifiable {
    let start: Date
    var id: Date { start }
}
