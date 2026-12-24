import SwiftUI
import SwiftData

/// Fixing the day's time by hand: fill a stretch you forgot to track, or trim a session you forgot to stop.
enum FixTime {
    /// A stretch of today with nothing tracked, between two sessions (or since the last one, while stopped).
    struct Gap: Identifiable, Hashable {
        let start: Date
        let end: Date
        var id: Date { start }
        var duration: TimeInterval { end.timeIntervalSince(start) }
    }

    /// Gaps of ten minutes or more today. The night before the first session isn't one.
    static func gaps(_ spans: [Span], now: Date = .now) -> [Gap] {
        let sorted = spans.sorted { $0.start < $1.start }
        var out: [Gap] = []
        for (a, b) in zip(sorted, sorted.dropFirst()) where b.start.timeIntervalSince(a.end) >= 600 {
            out.append(Gap(start: a.end, end: b.start))
        }
        if let last = sorted.last, !last.live, now.timeIntervalSince(last.end) >= 600, now.timeIntervalSince(last.end) <= 6 * 3600 {
            out.append(Gap(start: last.end, end: now))
        }
        return out
    }

    static func snap(_ d: Date) -> Date {
        let t = d.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (t / 300).rounded() * 300)
    }
}

/// What the sheet is editing.
enum TimeEditTarget: Identifiable {
    case gap(FixTime.Gap)
    case session(Session, lower: Date, upper: Date)
    case live(since: Date, lower: Date)

    var id: String {
        switch self {
        case .gap(let g): "gap-\(g.start.timeIntervalSince1970)"
        case .session(let s, _, _): "s-\(s.id)"
        case .live: "live"
        }
    }
}

/// Drag either end to fit, pick a mode, log it. Or, for a session, move its ends, change its mode or delete it.
struct TimeEditSheet: View {
    let target: TimeEditTarget
    var onDone: () -> Void = {}
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Query(sort: \Mode.order) private var modes: [Mode]
    @State private var start = Date.now
    @State private var end = Date.now
    @State private var mode: UUID?
    @Query(sort: \Project.order) private var projects: [Project]
    @State private var project: UUID?

    private var bounds: (Date, Date) {
        switch target {
        case .gap(let g): (g.start, g.end)
        case .session(_, let lo, let hi): (lo, hi)
        case .live(_, let lo): (lo, .now)
        }
    }
    private var isLive: Bool { if case .live = target { true } else { false } }
    private var isGap: Bool { if case .gap = target { true } else { false } }

    var body: some View {
        let length = end.timeIntervalSince(start)
        let name = modes.first { $0.id == mode }?.name ?? "a mode"
        NavigationStack {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(isGap ? "Fill the gap" : isLive ? "When did this start?" : "Edit session")
                        .font(.footnote.weight(.semibold)).foregroundStyle(Color.mute).textCase(.uppercase)
                    Text("\(start.formatted(date: .omitted, time: .shortened)) – \(isLive ? "now" : end.formatted(date: .omitted, time: .shortened))")
                        .font(.system(size: 32, weight: .bold)).monospacedDigit()
                    Text(fmt(length) + (isLive ? " so far" : "") + " · drag the ends to fit")
                        .font(.subheadline).foregroundStyle(Color.mute)
                }

                RangeHandles(lower: bounds.0, upper: bounds.1, start: $start, end: $end, fixedEnd: isLive,
                             tint: Color(hex: modes.first { $0.id == mode }?.colorHex ?? "#9A958D"))
                    .padding(.vertical, 6)

                if !isLive {
                    FlowLayout(spacing: 8) {
                        ForEach(modes) { m in
                            Button { if mode != m.id { mode = m.id; project = nil } } label: {
                                HStack(spacing: 6) {
                                    RoughCircle().fill(Color(hex: m.colorHex)).frame(width: 10, height: 10)
                                        .overlay(RoughCircle().stroke(Color.line))
                                    Text(m.name)
                                }
                                .font(.subheadline.weight(.semibold))
                                .padding(.horizontal, 14).frame(minHeight: 40)
                                .foregroundStyle(mode == m.id ? Color.paper : Color.ink)
                                .background(mode == m.id ? Color.ink : Color.card, in: Capsule())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(mode == m.id ? .isSelected : [])
                        }
                    }
                    // Which project it was, when the mode has some.
                    let mine = projects.filter { $0.modeID == mode }
                    if !mine.isEmpty {
                        FlowLayout(spacing: 8) {
                            ForEach([(UUID?.none, "No project")] + mine.map { (Optional($0.id), $0.name) }, id: \.0) { id, title in
                                Button { project = id } label: {
                                    Text(title)
                                        .font(.subheadline)
                                        .padding(.horizontal, 14).frame(minHeight: 40)
                                        .foregroundStyle(project == id ? Color.paper : Color.mute)
                                        .background(project == id ? Color.ink : Color.clear, in: Capsule())
                                        .overlay(Capsule().stroke(project == id ? Color.clear : Color.line))
                                }
                                .buttonStyle(.plain)
                                .accessibilityAddTraits(project == id ? .isSelected : [])
                            }
                        }
                    }
                }

                Button { save() } label: {
                    Text(isGap ? "Log \(fmt(length)) as \(name)" : "Save")
                        .font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 52)
                        .background(Color.ink, in: Capsule())
                        .foregroundStyle(Color.paper)
                }
                .buttonStyle(.plain)
                .disabled(mode == nil || length < 60)
                .opacity(mode == nil || length < 60 ? 0.4 : 1)

                if case .session(let s, _, _) = target {
                    Button("Delete session", role: .destructive) {
                        ctx.delete(s); try? ctx.save(); Clock.changed(ctx); onDone(); dismiss()
                    }
                    .frame(maxWidth: .infinity)
                }
                Spacer()
            }
            .padding(22)
            .background(Color.paper)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
            .tint(Color.ink)
        }
        .presentationDetents([.medium, .large])
        .onAppear(perform: load)
    }

    private func load() {
        switch target {
        case .gap(let g):
            start = g.start; end = g.end
            mode = Clock.suggestedNext(after: UUID(), at: g.start, ctx)?.id ?? modes.first?.id
        case .session(let s, _, _):
            start = s.start; end = s.end; mode = s.modeID
            project = projects.contains { $0.id == s.projectID } ? s.projectID : nil
        case .live(let since, _):
            start = since; end = .now; mode = Clock.activeModeID
        }
    }

    private func save() {
        guard let mode else { return }
        switch target {
        case .gap:
            ctx.insert(Session(modeID: mode, start: start, end: end, projectID: project))
        case .session(let s, _, _):
            s.start = start; s.end = end; s.modeID = mode; s.projectID = project
        case .live:
            Clock.runningSince = start
            Clock.touch()
        }
        try? ctx.save()
        Clock.changed(ctx)
        app.refresh()
        onDone()
        dismiss()
    }
}

/// A track for the allowed stretch, with two handles for start and end, in five-minute steps.
struct RangeHandles: View {
    let lower: Date
    let upper: Date
    @Binding var start: Date
    @Binding var end: Date
    var fixedEnd = false
    let tint: Color

    var body: some View {
        GeometryReader { g in
            let w = g.size.width - 32
            let span = max(upper.timeIntervalSince(lower), 60)
            let x = { (d: Date) in 16 + w * CGFloat(d.timeIntervalSince(lower) / span) }
            let date = { (px: CGFloat) in lower.addingTimeInterval(span * Double(min(max((px - 16) / w, 0), 1))) }
            ZStack(alignment: .leading) {
                Capsule().fill(Color.card).frame(height: 14).padding(.horizontal, 16)
                Capsule().fill(tint)
                    .frame(width: max(x(end) - x(start), 4), height: 14)
                    .offset(x: x(start))
                handle(at: x(start)) { px in
                    let d = FixTime.snap(date(px))
                    start = min(max(d, lower), end.addingTimeInterval(-300))
                }
                .accessibilityLabel("Start")
                .accessibilityValue(start.formatted(date: .omitted, time: .shortened))
                .accessibilityAdjustableAction { dir in
                    let d = start.addingTimeInterval(dir == .increment ? 300 : -300)
                    start = min(max(d, lower), end.addingTimeInterval(-300))
                }
                if !fixedEnd {
                    handle(at: x(end)) { px in
                        let d = FixTime.snap(date(px))
                        end = max(min(d, upper), start.addingTimeInterval(300))
                    }
                    .accessibilityLabel("End")
                    .accessibilityValue(end.formatted(date: .omitted, time: .shortened))
                    .accessibilityAdjustableAction { dir in
                        let d = end.addingTimeInterval(dir == .increment ? 300 : -300)
                        end = max(min(d, upper), start.addingTimeInterval(300))
                    }
                }
            }
            .frame(height: 44)
            .coordinateSpace(.named("range"))
        }
        .frame(height: 44)
        .sensoryFeedback(.selection, trigger: start)
        .sensoryFeedback(.selection, trigger: end)
    }

    private func handle(at px: CGFloat, move: @escaping (CGFloat) -> Void) -> some View {
        RoughCircle().fill(Color.paper)
            .overlay(RoughCircle().stroke(Color.ink, lineWidth: 2.5))
            .frame(width: 32, height: 32)
            .shadow(color: .black.opacity(0.12), radius: 4, y: 2)
            .contentShape(RoughCircle().inset(by: -10))
            .offset(x: px - 16)
            .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("range")).onChanged { v in move(v.location.x) })
            .accessibilityElement()
    }
}

/// Diagonal stripes for a stretch with nothing tracked.
struct Stripes: View {
    var body: some View {
        Canvas { c, size in
            var p = Path()
            var x: CGFloat = -size.height
            while x < size.width {
                p.move(to: CGPoint(x: x, y: size.height))
                p.addLine(to: CGPoint(x: x + size.height, y: 0))
                x += 7
            }
            c.stroke(p, with: .color(Color.mute.opacity(0.45)), lineWidth: 1.5)
        }
    }
}
