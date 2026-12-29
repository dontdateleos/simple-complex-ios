import SwiftUI
import SwiftData

/// The phone on its side: a desk clock. The time, big enough to read across a room, one task, and the dots.
/// The mode's colour crosses the screen as the block runs and reaches the far edge when it ends.
struct SidewaysClock: View {
    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app
    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @Query(sort: \TaskItem.createdAt) private var tasks: [TaskItem]
    @Query private var projects: [Project]

    /// The mode on screen, which can be one you're only looking at, as on the upright screen.
    private var mode: Mode? { modes.first { $0.id == app.shownID } ?? modes.first }
    private var runningElsewhere: Mode? {
        guard app.runningSince != nil, let id = app.activeID, id != mode?.id else { return nil }
        return modes.first { $0.id == id }
    }

    /// The task at the top of this mode's list.
    private var next: TaskItem? {
        tasks.filter { $0.modeID == mode?.id && !$0.done && !$0.isHabit && $0.isDue() }
            .min { ($0.isFocus() ? 0 : 1, $0.sortKey) < ($1.isFocus() ? 0 : 1, $1.sortKey) }
    }

    var body: some View {
        let hex = mode?.colorHex ?? "#2626D1"
        let on = Palette.on(hex)
        let rest = mode?.isRest == true
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let totals = Clock.totals(on: tl.date, ctx)
            let running = app.runningSince != nil && runningElsewhere == nil
            let elapsed = app.runningSince.map { tl.date.timeIntervalSince($0) } ?? 0
            let block = TimeInterval(app.block * 60)
            let full = Color(hex: hex).mix(with: Color(hex: "#1D1C1A"), by: DayWrap.evening(tl.date, running: running))
            // Rest has no block, and a stopped clock has nothing to fill: the colour takes the whole screen.
            let fill = running && !rest ? min(max(elapsed / block, 0), 1) : 1

            GeometryReader { g in
                HStack(spacing: 20) {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(mode?.name ?? "")
                            .font(.system(size: 34, weight: .heavy)).tracking(-1.5)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        // The digits are a big target too, for a phone at arm's length.
                        Button { toggle() } label: {
                            tight(big(running: running, rest: rest, elapsed: elapsed, today: mode.map { totals[$0.id] ?? 0 } ?? 0),
                                  by: g.size.height * 0.03)
                                .font(.system(size: g.size.height * 0.58, weight: .heavy))
                                .monospacedDigit()
                                .lineLimit(1)
                                .minimumScaleFactor(0.3)
                                .opacity(running ? 1 : 0.62)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint(running ? "Pauses the clock" : "Starts the clock")
                        Spacer(minLength: 0)
                        HStack(spacing: 14) {
                            Button { toggle() } label: {
                                Image(systemName: running ? "pause.fill" : "play")
                                    .font(.system(size: 18, weight: .semibold))
                                    .frame(width: 48, height: 48)
                                    .background(on.opacity(0.18), in: RoughCircle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel(running ? "Pause the clock" : "Start the clock in \(mode?.name ?? "this mode")")
                            VStack(alignment: .leading, spacing: 4) {
                                if let next { Text(next.title).font(.headline).lineLimit(1) }
                                Text(caption(running: running, rest: rest, left: block - elapsed))
                                    .font(.caption2.weight(.semibold)).tracking(2.5).textCase(.uppercase)
                                    .monospacedDigit()
                                    .opacity(0.85)
                                    .lineLimit(1)
                            }
                        }
                    }
                    dots(totals: totals, on: on, height: g.size.height - 28)
                }
                .padding(.vertical, 14)
                .padding(.horizontal, 8)
            }
            .background {
                ZStack {
                    Self.unfilled(hex)
                    CutEdge(progress: fill).fill(full).animation(.linear(duration: 1), value: fill)
                }
                .ignoresSafeArea()
            }
        }
        .foregroundStyle(on)
        .animation(.easeInOut(duration: 0.4), value: hex)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sensoryFeedback(.impact(weight: .medium), trigger: app.runningSince)
        // A clock on the desk stays lit while it runs, and only then. It opens on the clock's own mode.
        .onAppear {
            #if DEBUG
            if Shots.screen == nil { app.viewID = nil }
            #else
            app.viewID = nil
            #endif
            UIApplication.shared.isIdleTimerDisabled = app.runningSince != nil
        }
        .onChange(of: app.runningSince) { _, since in UIApplication.shared.isIdleTimerDisabled = since != nil }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// The upright screen's dots, stacked down the right side, without names.
    private func dots(totals: [UUID: TimeInterval], on: Color, height: CGFloat) -> some View {
        let size = min(50, (height - CGFloat(max(modes.count - 1, 0)) * 8) / CGFloat(max(modes.count, 1)))
        return VStack(spacing: 8) {
            ForEach(Array(modes.enumerated()), id: \.element.id) { i, m in
                let active = m.id == mode?.id
                Button { select(m) } label: {
                    ZStack {
                        RoughCircle(seed: m.id.seed, line: 0).rotation(.degrees(-90)).stroke(on.opacity(0.25), lineWidth: 2.5)
                        RoughCircle(seed: m.id.seed, line: 0).trim(from: 0, to: min((totals[m.id] ?? 0) / Clock.goal(for: m), 1))
                            .stroke(on, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                            .rotationEffect(.degrees(-90))
                        RoughCircle(seed: m.id.seed &+ 1, line: 0).fill(active ? on : Color(hex: m.colorHex))
                            .overlay(RoughCircle(seed: m.id.seed &+ 1, line: 0).stroke(on.opacity(active ? 0 : 0.4), lineWidth: 2))
                            .padding(size * 0.16)
                    }
                    .frame(width: size, height: size)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(m.name)
                .accessibilityAddTraits(active ? .isSelected : [])
                if i < modes.count - 1 { Spacer(minLength: 0) }
            }
        }
        .frame(width: 50)
        .sensoryFeedback(.selection, trigger: mode?.id)
    }

    /// The part of the block still to come: deeper on dark colours, paler on light ones, so the digits read on both.
    private static func unfilled(_ hex: String) -> Color {
        Palette.isLight(hex) ? Color(hex: hex).mix(with: .white, by: 0.5) : Color(hex: hex).mix(with: .black, by: 0.42)
    }

    /// Digits set close together, with normal room around a colon and inside "PM", where they'd touch.
    /// The last character keeps its full width too, or its right edge gets cut off.
    private func tight(_ s: String, by amount: CGFloat) -> Text {
        let chars = Array(s)
        var out = AttributedString()
        for (i, c) in chars.enumerated() {
            var piece = AttributedString(String(c))
            let loose = i == chars.count - 1 || c == ":" || chars[i + 1] == ":" || (c.isLetter && chars[i + 1].isLetter)
            piece.swiftUI.tracking = loose ? 0 : -amount
            out += piece
        }
        return Text(out)
    }

    private func big(running: Bool, rest: Bool, elapsed: TimeInterval, today: TimeInterval) -> String {
        if running, rest, let since = app.runningSince { return since.formatted(date: .omitted, time: .shortened) }
        if running { return clockText(elapsed) }
        return today < 60 ? "0m" : fmt(today)
    }

    private func caption(running: Bool, rest: Bool, left: TimeInterval) -> String {
        if let other = runningElsewhere { return "Today · clock is in \(other.name)" }
        if !running { return "Today" }
        if rest { return "When you stopped" }
        let project = projects.first { $0.id == app.projectID }.map { "\($0.name) · " } ?? ""
        return String(format: "Block %02d · ", max(Clock.blockNumber(ctx), 1)) + project + (left >= 0 ? "\(fmt(max(left, 60))) left" : "\(fmt(-left)) over")
    }

    /// The same rule as upright: stopped, a dot picks the mode; running, it only looks.
    private func select(_ m: Mode) {
        if app.runningSince != nil {
            app.viewID = m.id == app.activeID ? nil : m.id
        } else {
            Clock.select(m.id, ctx)
            app.refresh()
        }
    }

    /// Starts here, moves the clock here if it's running in another mode, or pauses.
    private func toggle() {
        if runningElsewhere != nil, let m = mode {
            Clock.start(m.id, ctx)
        } else {
            if app.runningSince == nil, let m = mode { Clock.activeModeID = m.id; app.viewID = nil }
            Clock.toggle(ctx)
        }
        app.refresh()
    }
}

/// Everything left of `progress`, ending in a hand-cut edge like the circles have.
private struct CutEdge: Shape {
    var progress: Double

    var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func path(in rect: CGRect) -> Path {
        guard progress > 0 else { return Path() }
        guard progress < 1 else { return Path(rect) }
        let x = rect.width * progress
        var rng = SeededRandom(41)
        let steps = 26
        var p = Path()
        p.move(to: CGPoint(x: rect.minX, y: rect.minY))
        for i in 0...steps {
            let y = rect.minY + rect.height * Double(i) / Double(steps)
            let drift = 5 * sin(Double(i) * 0.55)
            p.addLine(to: CGPoint(x: max(rect.minX, rect.minX + x + drift + (rng.next() - 0.5) * 5), y: y))
        }
        p.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        p.closeSubpath()
        return p
    }
}
