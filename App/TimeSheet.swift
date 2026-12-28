import SwiftUI
import Combine
import SwiftData

/// Today, this week and every past day in one scroll.
struct TimeSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Environment(AppModel.self) private var app
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query(sort: \Session.start, order: .reverse) private var sessions: [Session]
    @Query private var tasks: [TaskItem]
    @Query(sort: \Project.order) private var projects: [Project]
    @State private var filter: UUID?
    @State private var tick = 0
    @State private var editing: TimeEditTarget?
    @State private var showYear = false
    @State private var showExport = false

    private let refresh = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        // Read, so the numbers redraw on each tick, and the lists you've opened stay open.
        let _ = tick
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    today
                    week
                    letGoList
                    history
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 48)
            }
            .background(Color.paper)
            .navigationTitle("Today")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }.accessibilityLabel("Close")
                }
            }
        }
        .onReceive(refresh) { _ in if app.runningSince != nil { tick += 1 } }
        .sheet(item: $editing) { TimeEditSheet(target: $0) { tick += 1 } }
        .sheet(isPresented: $showYear) { YearSheet() }
        .sheet(isPresented: $showExport) { ExportSheet() }
    }

    private func color(_ id: UUID) -> Color { Color(hex: modes.first { $0.id == id }?.colorHex ?? "#9A958D") }
    private func name(_ id: UUID) -> String { modes.first { $0.id == id }?.name ?? "Deleted mode" }
    private func isRest(_ id: UUID) -> Bool { Store.restIDs(modes).contains(id) }

    // MARK: Projects

    private struct Part: Identifiable {
        let id: String
        let name: String
        let detail: String
        let color: Color
        let time: TimeInterval
    }

    /// A mode's time split into its projects, then what had none. Empty when no project got any.
    private func parts(_ m: Mode, _ spans: [Span]) -> [Part] {
        let mine = projects.filter { $0.modeID == m.id }
        let here = spans.filter { $0.modeID == m.id }
        var out: [Part] = []
        for (i, p) in mine.enumerated() {
            let t = here.filter { $0.projectID == p.id }.reduce(0) { $0 + $1.duration }
            guard t > 0 else { continue }
            let detail = p.goal.isEmpty ? "" : "\(fmt(Clock.projectTotal(p.id, ever: true, ctx))) so far · \(p.goal)"
            out.append(Part(id: p.id.uuidString, name: p.name, detail: detail, color: Palette.shade(m.colorHex, i), time: t))
        }
        guard !out.isEmpty else { return [] }
        let rest = here.reduce(0) { $0 + $1.duration } - out.reduce(0) { $0 + $1.time }
        if rest >= 60 { out.append(Part(id: "none", name: "No project", detail: "", color: Palette.shade(m.colorHex, nil), time: rest)) }
        return out
    }

    /// A stretch's colour on a day strip: its project's shade, or the plain mode colour on days with no project time.
    private func shade(_ s: Span, among spans: [Span]) -> Color {
        guard let m = modes.first(where: { $0.id == s.modeID }) else { return color(s.modeID) }
        let mine = projects.filter { $0.modeID == m.id }.map(\.id)
        guard spans.contains(where: { $0.modeID == m.id && $0.projectID.map(mine.contains) == true }) else { return color(m.id) }
        return Palette.shade(m.colorHex, s.projectID.flatMap { mine.firstIndex(of: $0) })
    }

    // MARK: Today

    private var today: some View {
        let spans = Clock.spans(on: .now, ctx)
        let totals = spans.reduce(into: [UUID: TimeInterval]()) { $0[$1.modeID, default: 0] += $1.duration }
        let sum = totals.values.reduce(0, +)
        let rest = totals.filter { isRest($0.key) }.values.reduce(0, +)
        let maxT = max(totals.values.max() ?? 1, 1)

        return VStack(alignment: .leading, spacing: 0) {
            Text(sum >= 60 ? "\(fmt(sum)) tracked" + (rest >= 60 ? " · \(fmt(sum - rest)) on, \(fmt(rest)) off" : "") : "Nothing tracked yet today. Tap play to start.")
                .foregroundStyle(Color.mute)
                .padding(.bottom, 14)

            let gaps = FixTime.gaps(spans)
            DayStrip(spans: spans, day: .now, color: { shade($0, among: spans) }, height: 52, showNow: true, gaps: gaps)
            HStack {
                Text("12am"); Spacer(); Text("6am"); Spacer(); Text("12pm"); Spacer(); Text("6pm"); Spacer(); Text("12am")
            }
            .font(.footnote).foregroundStyle(Color.mute).lineLimit(1).padding(.top, 6)
            // Five labels across the strip: past this they'd break in two.
            .dynamicTypeSize(...DynamicTypeSize.xxLarge)

            // Forgot the clock? One row for every untracked stretch: Fill opens the first, and once it's
            // filled the row moves on to the next. A single gap still says when it was.
            if let g = gaps.first {
                Button { editing = .gap(g) } label: {
                    HStack(spacing: 10) {
                        Stripes().frame(width: 22, height: 14).clipShape(RoundedRectangle(cornerRadius: 4))
                        Text(gaps.count == 1
                             ? "Not tracked \(g.start.formatted(date: .omitted, time: .shortened))–\(g.end.formatted(date: .omitted, time: .shortened))"
                             : "\(gaps.count) gaps not tracked")
                            .foregroundStyle(Color.ink)
                        Text("· \(fmt(gaps.reduce(0) { $0 + $1.duration }))").foregroundStyle(Color.mute)
                        Spacer()
                        Text("Fill").fontWeight(.semibold).foregroundStyle(Color.ink)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .padding(.top, 4)
                .accessibilityHint(gaps.count > 1 ? "Fills the first, starting \(g.start.formatted(date: .omitted, time: .shortened))" : "")
            }

            VStack(spacing: 14) {
                ForEach(modes) { m in
                    let t = totals[m.id] ?? 0
                    let target = TimeInterval(m.targetMinutes * 60)
                    let split = parts(m, spans)
                    VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 12) {
                        RoughCircle().fill(Color(hex: m.colorHex)).frame(width: 14, height: 14)
                        VStack(alignment: .leading, spacing: 6) {
                            HStack(spacing: 4) {
                                Text(m.name)
                                if target > 0 { Text("· target \(fmt(target))").font(.subheadline).foregroundStyle(Color.mute) }
                            }
                            Bar(value: target > 0 ? t / target : t / maxT, color: Color(hex: m.colorHex),
                                parts: split.map { ($0.color, $0.time) })
                        }
                        Text(t > 0 ? fmt(t) : "–").font(.headline).monospacedDigit()
                    }
                    ForEach(split) { p in
                        HStack(alignment: .firstTextBaseline, spacing: 9) {
                            RoughCircle().fill(p.color).frame(width: 9, height: 9)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(p.name)
                                if !p.detail.isEmpty { Text(p.detail).font(.footnote).foregroundStyle(Color.mute) }
                            }
                            Spacer()
                            Text(fmt(p.time)).foregroundStyle(Color.mute).monospacedDigit()
                        }
                        .font(.subheadline)
                        .padding(.leading, 26)
                        .accessibilityElement(children: .combine)
                    }
                    }
                }
            }
            .padding(.vertical, 20)

            DisclosureGroup("Today's sessions (\(spans.count))") {
                ForEach(spans.reversed()) { s in
                    Button { edit(s, among: spans) } label: {
                    HStack(spacing: 12) {
                        RoughCircle().fill(color(s.modeID)).frame(width: 10, height: 10)
                        Text(name(s.modeID) + (projects.first { $0.id == s.projectID }.map { " · \($0.name)" } ?? "")).lineLimit(1)
                        Spacer()
                        Text("\(s.start.formatted(date: .omitted, time: .shortened))–\(s.live && s.id == spans.last?.id ? "now" : s.end.formatted(date: .omitted, time: .shortened)) · \(fmt(s.duration))")
                            .font(.subheadline).foregroundStyle(Color.mute).monospacedDigit()
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
                    }
                    .frame(minHeight: 48)
                    .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.ink)
                    .accessibilityHint("Change its times or mode")
                    .contextMenu { if !s.live { Button("Delete session", role: .destructive) { delete(s.id) } } }
                }
            }
            .tint(Color.mute)
        }
    }

    /// Open a session to move its ends, between its neighbours. The running one only moves its start.
    private func edit(_ s: Span, among spans: [Span]) {
        let sorted = spans.sorted { $0.start < $1.start }
        guard let i = sorted.firstIndex(where: { $0.id == s.id }) else { return }
        let lower = i > 0 ? sorted[i - 1].end : Calendar.current.startOfDay(for: s.start)
        // The running stretch moves as one, even when it has changed project partway.
        if s.live, let first = sorted.firstIndex(where: \.live) {
            let day = Calendar.current.startOfDay(for: s.start)
            // Started before midnight: today's list only shows the part since, so use the real start.
            if let since = Clock.runningSince, since < day {
                let before = sessions.map(\.end).filter { $0 <= since }.max() ?? .distantPast
                editing = .live(since: since, lower: max(before, Calendar.current.startOfDay(for: since)))
            } else {
                editing = .live(since: sorted[first].start, lower: first > 0 ? sorted[first - 1].end : day)
            }
            return
        }
        let upper = i + 1 < sorted.count ? sorted[i + 1].start : min(.now, Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: s.start))!)
        guard let saved = sessions.first(where: { $0.id == s.id }) else { return }
        editing = .session(saved, lower: lower, upper: upper)
    }

    // MARK: Let go

    @ViewBuilder
    private var letGoList: some View {
        let gone = tasks.filter(\.isLetGo).sorted { ($0.letGoAt ?? .now) > ($1.letGoAt ?? .now) }
        if !gone.isEmpty {
            DisclosureGroup("Let go (\(gone.count))") {
                ForEach(gone) { t in
                    HStack(spacing: 12) {
                        RoughCircle().fill(color(t.modeID)).frame(width: 10, height: 10)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(t.title)
                            let left = 30 - (Calendar.current.dateComponents([.day], from: t.letGoAt ?? .now, to: .now).day ?? 0)
                            Text("\(name(t.modeID)) · gone in \(max(left, 1)) day\(left == 1 ? "" : "s")").font(.footnote).foregroundStyle(Color.mute)
                        }
                        Spacer()
                        Button("Bring back") { t.restore(); try? ctx.save() }
                            .font(.subheadline.weight(.semibold))
                            .buttonStyle(.borderless)
                    }
                    .frame(minHeight: 48)
                }
            }
            .tint(Color.mute)
            .padding(.top, 24)
        }
    }

    private func delete(_ id: UUID) {
        if let s = sessions.first(where: { $0.id == id }) { ctx.delete(s); try? ctx.save(); Clock.changed(ctx); tick += 1 }
    }

    // MARK: Week

    private var week: some View {
        let cal = Calendar.current
        let days = (0..<7).map { cal.date(byAdding: .day, value: $0 - 6, to: .now)! }
        let tots = days.map { Clock.totals(on: $0, ctx) }
        let recap = Recap.make(ctx, modes: modes)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("This week").font(.title2.weight(.heavy))
                Spacer()
                Button { showYear = true } label: {
                    Text("\(Calendar.current.component(.year, from: .now).formatted(.number.grouping(.never))) in dots →").font(.subheadline.weight(.semibold))
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.ink)
            }
            .padding(.top, 30)
            Text(recap.top.map { "Most of your on-time went to \(name($0)): \(fmt(recap.topTime)) across 7 days." } ?? "Your week fills in as you switch modes.")
                .foregroundStyle(Color.mute).padding(.top, 4)

            let routines = tasks.filter(\.repeats).sorted { $0.createdAt < $1.createdAt }
            if recap.on + recap.off >= 60 || !routines.isEmpty {
                WeekDots(modes: modes, days: days, totals: tots, recap: recap, routines: routines)
                    .padding(.top, 14)
                Text(([recap.top.map { "Most time: \(name($0)) \(fmt(recap.topTime))" },
                       "\(recap.cleared) task\(recap.cleared == 1 ? "" : "s") cleared",
                       recap.change.map { "\($0 >= 0 ? "+" : "")\($0)% vs last week" }] as [String?])
                        .compactMap { $0 }.joined(separator: " · "))
                    .font(.footnote).foregroundStyle(Color.mute)
                    .padding(.top, 10)
            }
        }
    }

    // MARK: History

    private var history: some View {
        let cal = Calendar.current
        var dayStarts = Set(sessions.map { cal.startOfDay(for: $0.start) })
        if var day = app.runningSince.map({ cal.startOfDay(for: $0) }) {
            while day <= .now { dayStarts.insert(day); day = cal.date(byAdding: .day, value: 1, to: day)! }
        }
        let done = tasks.filter { $0.done && $0.doneAt != nil }
        done.forEach { dayStarts.insert(cal.startOfDay(for: $0.doneAt!)) }
        let list = dayStarts.sorted(by: >).prefix(90)
        let cut = cal.date(byAdding: .day, value: -29, to: cal.startOfDay(for: .now))!
        let rows: [(Date, [Span], [TaskItem])] = list.map { d in
            let sp = Clock.spans(on: d, ctx).filter { filter == nil || $0.modeID == filter }
            let dn = done.filter { cal.isDate($0.doneAt!, inSameDayAs: d) && (filter == nil || $0.modeID == filter) }
            return (d, sp, dn)
        }.filter { !$0.1.isEmpty || !$0.2.isEmpty }
        let recent = rows.filter { $0.0 >= cut }
        let tracked = recent.map { $0.1.reduce(0) { $0 + $1.duration } }.reduce(0, +)
        let active = recent.filter { !$0.1.isEmpty }.count
        let cleared = recent.map { $0.2.count }.reduce(0, +)

        return VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("History").font(.title2.weight(.heavy))
                Spacer()
                if !sessions.isEmpty {
                    Button { showExport = true } label: {
                        Label("Export", systemImage: "square.and.arrow.up").font(.subheadline.weight(.semibold)).frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color.ink)
                    .accessibilityLabel("Export time")
                }
            }
            .padding(.top, 20)
            Text(rows.isEmpty ? "Your days land here once you run the clock or clear tasks." : "Last 30 days" + (filter.map { " in \(name($0))" } ?? "") + ".")
                .foregroundStyle(Color.mute).padding(.top, 4)

            Beside {
                stat(fmt(tracked), "tracked")
                stat(active > 0 ? fmt(tracked / Double(active)) : "0m", "per active day")
                stat("\(cleared)", "tasks cleared")
            }
            .padding(.vertical, 12)

            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    filterChip("All", nil)
                    ForEach(modes) { filterChip($0.name, $0.id) }
                }
            }
            .scrollIndicators(.hidden)

            ForEach(rows, id: \.0) { d, sp, dn in
                let total = sp.reduce(0) { $0 + $1.duration }
                let byMode = sp.reduce(into: [UUID: TimeInterval]()) { $0[$1.modeID, default: 0] += $1.duration }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(label(d)).font(.headline)
                        Spacer()
                        Text([total >= 60 ? fmt(total) : nil, dn.isEmpty ? nil : "\(dn.count) cleared"].compactMap { $0 }.joined(separator: " · "))
                            .foregroundStyle(Color.mute).monospacedDigit()
                    }
                    if !sp.isEmpty {
                        DayStrip(spans: sp, day: d, color: { shade($0, among: sp) }, height: 18, showNow: false)
                        FlowRow(items: byMode.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }) { k, v in
                            HStack(spacing: 6) { RoughCircle().fill(color(k)).frame(width: 9, height: 9); Text("\(name(k)) \(fmt(v))") }
                                .font(.subheadline).foregroundStyle(Color.mute)
                        }
                    }
                    if !dn.isEmpty {
                        DisclosureGroup("\(dn.count) task\(dn.count == 1 ? "" : "s") cleared") {
                            VStack(alignment: .leading, spacing: 4) {
                                ForEach(dn.sorted { $0.doneAt! < $1.doneAt! }) { t in
                                    Text("\(t.title)  ·  \(name(t.modeID))").font(.subheadline).frame(maxWidth: .infinity, alignment: .leading)
                                }
                            }
                            .padding(.top, 4)
                        }
                        .font(.subheadline).tint(Color.mute)
                    }
                }
                .padding(.vertical, 16)
                .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
            }
        }
    }

    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(.title3.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.6)
            Text(small).font(.footnote).foregroundStyle(Color.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func filterChip(_ title: String, _ id: UUID?) -> some View {
        let on = filter == id
        return Button { filter = id } label: {
            Text(title).font(.subheadline).padding(.horizontal, 14).frame(minHeight: 40)
                .foregroundStyle(on ? Color.paper : Color.mute)
                .background(on ? Color.ink : .clear, in: Capsule())
                .overlay(Capsule().stroke(on ? .clear : Color.line))
        }
        .buttonStyle(.plain)
    }

    private func label(_ d: Date) -> String {
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated))
    }
}

// MARK: - Pieces

struct DayStrip: View {
    let spans: [Span]
    let day: Date
    let color: (Span) -> Color
    let height: CGFloat
    let showNow: Bool
    var gaps: [FixTime.Gap] = []

    var body: some View {
        GeometryReader { g in
            let d0 = Calendar.current.startOfDay(for: day)
            ZStack(alignment: .leading) {
                Color.card
                ForEach(gaps) { gap in
                    Stripes()
                        .frame(width: max(g.size.width * gap.duration / 86400, 2))
                        .offset(x: g.size.width * gap.start.timeIntervalSince(d0) / 86400)
                }
                ForEach(spans) { s in
                    color(s)
                        .frame(width: max(g.size.width * s.duration / 86400, 2))
                        .offset(x: g.size.width * s.start.timeIntervalSince(d0) / 86400)
                }
                if showNow {
                    Color.ink.opacity(0.5).frame(width: 2)
                        .offset(x: g.size.width * Date.now.timeIntervalSince(d0) / 86400)
                }
            }
        }
        .frame(height: height)
        .clipShape(RoundedRectangle(cornerRadius: height > 30 ? 14 : 6))
    }
}

struct Bar: View {
    let value: Double
    let color: Color
    /// The filled part in slices, for a mode split into projects.
    var parts: [(Color, TimeInterval)] = []
    var body: some View {
        GeometryReader { g in
            let filled = g.size.width * min(max(value, 0), 1)
            let sum = max(parts.reduce(0) { $0 + $1.1 }, 1)
            ZStack(alignment: .leading) {
                Capsule().fill(Color.card)
                if parts.isEmpty {
                    Capsule().fill(color).frame(width: filled)
                } else {
                    HStack(spacing: 0) {
                        ForEach(parts.indices, id: \.self) { i in parts[i].0.frame(width: filled * parts[i].1 / sum) }
                    }
                    .clipShape(Capsule())
                }
            }
        }
        .frame(height: 10)
    }
}

/// Lays items out left to right, wrapping onto new lines.
struct FlowRow<Item, Content: View>: View {
    let items: [Item]
    let content: (Item) -> Content
    init(items: [Item], @ViewBuilder content: @escaping (Item) -> Content) { self.items = items; self.content = content }
    var body: some View {
        FlowLayout(spacing: 14) { ForEach(Array(items.enumerated()), id: \.offset) { content($0.element) } }
    }
}

/// Side by side, or one under the other at the accessibility text sizes, where side by side breaks words.
struct Beside<Content: View>: View {
    var alignment: VerticalAlignment = .center
    var spacing: CGFloat = 10
    @ViewBuilder let content: () -> Content
    @Environment(\.dynamicTypeSize) private var type

    var body: some View {
        let layout = type.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: spacing))
                                              : AnyLayout(HStackLayout(alignment: alignment, spacing: spacing))
        layout(content)
    }
}

struct FlowLayout: Layout {
    var spacing: CGFloat = 8
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, row: CGFloat = 0
        for s in subviews {
            let sz = size(s, w)
            if x + sz.width > w, x > 0 { x = 0; y += row + 6; row = 0 }
            x += sz.width + spacing; row = max(row, sz.height)
        }
        return CGSize(width: w == .infinity ? x : w, height: y + row)
    }
    /// Its natural size, or wrapped inside the row when it's wider than that.
    private func size(_ s: LayoutSubview, _ w: CGFloat) -> CGSize {
        let sz = s.sizeThatFits(.unspecified)
        return sz.width > w ? s.sizeThatFits(ProposedViewSize(width: w, height: nil)) : sz
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, row: CGFloat = 0
        for s in subviews {
            let sz = size(s, bounds.width)
            if x + sz.width > bounds.maxX, x > bounds.minX { x = bounds.minX; y += row + 6; row = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(sz))
            x += sz.width + spacing; row = max(row, sz.height)
        }
    }
}

// MARK: - Weekly recap

struct Recap {
    var on: TimeInterval = 0
    var off: TimeInterval = 0
    var previousOn: TimeInterval = 0
    var top: UUID?
    var topTime: TimeInterval = 0
    var bestDay: Date?
    var bestTime: TimeInterval = 0
    var cleared = 0

    var change: Int? { previousOn > 0 ? Int(((on - previousOn) / previousOn * 100).rounded()) : nil }

    @MainActor
    static func make(_ ctx: ModelContext, modes: [Mode]) -> Recap {
        let cal = Calendar.current
        let rest = Store.restIDs(modes)
        var r = Recap()
        var byMode: [UUID: TimeInterval] = [:]
        for i in 0..<14 {
            let day = cal.date(byAdding: .day, value: -i, to: .now)!
            let t = Clock.totals(on: day, ctx)
            let onTime = t.filter { !rest.contains($0.key) }.values.reduce(0, +)
            if i < 7 {
                r.on += onTime
                r.off += t.filter { rest.contains($0.key) }.values.reduce(0, +)
                t.filter { !rest.contains($0.key) }.forEach { byMode[$0.key, default: 0] += $0.value }
                if onTime > r.bestTime { r.bestTime = onTime; r.bestDay = day }
            } else {
                r.previousOn += onTime
            }
        }
        if let top = byMode.max(by: { $0.value < $1.value }) { r.top = top.key; r.topTime = top.value }
        let start = cal.startOfDay(for: cal.date(byAdding: .day, value: -6, to: .now)!)
        let done = (try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.done }))) ?? []
        r.cleared = done.filter { ($0.doneAt ?? .distantPast) >= start }.count
        return r
    }

    func text(name: (UUID) -> String) -> String {
        var lines = ["My week in Dot Points", "\(fmt(on)) on, \(fmt(off)) off"]
        if let top { lines.append("Most time: \(name(top)) (\(fmt(topTime)))") }
        if let bestDay { lines.append("Best day: \(bestDay.formatted(.dateTime.weekday(.wide))) (\(fmt(bestTime)))") }
        lines.append("\(cleared) tasks cleared")
        if let change { lines.append("\(change >= 0 ? "+" : "")\(change)% vs last week") }
        return lines.joined(separator: "\n")
    }
}

struct RecapCard: View {
    let recap: Recap
    let name: (UUID) -> String

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Week recap · last 7 days").font(.headline)
            Grid(alignment: .leading, horizontalSpacing: 16, verticalSpacing: 12) {
                GridRow {
                    cell(fmt(recap.on), "on" + (recap.change.map { " · \($0 >= 0 ? "+" : "")\($0)% vs last week" } ?? ""))
                    cell(fmt(recap.off), "off")
                }
                GridRow {
                    cell(recap.top.map(name) ?? "–", recap.top == nil ? "most time" : "\(fmt(recap.topTime)) · most time")
                    cell(recap.bestDay?.formatted(.dateTime.weekday(.wide)) ?? "–", recap.bestDay == nil ? "best day" : "\(fmt(recap.bestTime)) · best day")
                }
            }
            Text("\(recap.cleared) task\(recap.cleared == 1 ? "" : "s") cleared").font(.subheadline).foregroundStyle(Color.mute)
            ShareLink(item: recap.text(name: name)) {
                Label("Share recap", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 18).frame(minHeight: 44)
                    .overlay(Capsule().stroke(Color.line))
            }
            .tint(Color.ink)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 20))
        .padding(.top, 12)
    }

    private func cell(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(.title2.weight(.heavy)).lineLimit(1).minimumScaleFactor(0.6)
            Text(small).font(.footnote).foregroundStyle(Color.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
