import SwiftUI
import SwiftData

/// The phone on its side: only the time, big enough to read across a room. The mode's colour crosses the
/// screen as the block runs and reaches the far edge when it ends. Tap anywhere to start or pause.
struct SidewaysClock: View {
    @Environment(\.modelContext) private var ctx
    @Environment(AppModel.self) private var app
    @Query(sort: \Mode.order) private var modes: [Mode]

    /// Always the clock's own mode, even if another was being browsed upright.
    private var mode: Mode? { modes.first { $0.id == app.activeID } ?? modes.first }

    var body: some View {
        let hex = mode?.colorHex ?? "#2626D1"
        let on = Palette.on(hex)
        let rest = mode?.isRest == true
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let running = app.runningSince != nil
            let elapsed = app.runningSince.map { tl.date.timeIntervalSince($0) } ?? 0
            let block = TimeInterval(app.block * 60)
            let full = Color(hex: hex).mix(with: Color(hex: "#1D1C1A"), by: DayWrap.evening(tl.date, running: running))
            // Rest has no block, and a stopped clock has nothing to fill: the colour takes the whole screen.
            let fill = running && !rest ? min(max(elapsed / block, 0), 1) : 1

            GeometryReader { g in
                Button { toggle() } label: {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(mode?.name ?? "")
                            .font(.system(size: 30, weight: .heavy)).tracking(-1)
                            .lineLimit(1)
                        Spacer(minLength: 0)
                        Text(big(running: running, rest: rest, elapsed: elapsed, now: tl.date))
                            .font(.system(size: g.size.height * 0.62, weight: .heavy))
                            .monospacedDigit()
                            .tracking(-g.size.height * 0.03)
                            .lineLimit(1)
                            .minimumScaleFactor(0.3)
                            .opacity(running ? 1 : 0.62)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Spacer(minLength: 0)
                        Text(caption(running: running, rest: rest, left: block - elapsed))
                            .font(.footnote.weight(.semibold)).tracking(3).textCase(.uppercase)
                            .monospacedDigit()
                            .opacity(0.85)
                            .frame(maxWidth: .infinity, alignment: .trailing)
                    }
                    .padding(.vertical, 20)
                    .padding(.horizontal, 8)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(running ? "Pauses the clock" : "Starts the clock")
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
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        .sensoryFeedback(.impact(weight: .medium), trigger: app.runningSince)
        // A clock on the desk stays lit while it runs, and only then.
        .onAppear { UIApplication.shared.isIdleTimerDisabled = app.runningSince != nil }
        .onChange(of: app.runningSince) { _, since in UIApplication.shared.isIdleTimerDisabled = since != nil }
        .onDisappear { UIApplication.shared.isIdleTimerDisabled = false }
    }

    /// The part of the block still to come: deeper on dark colours, paler on light ones, so the digits read on both.
    private static func unfilled(_ hex: String) -> Color {
        Palette.isLight(hex) ? Color(hex: hex).mix(with: .white, by: 0.5) : Color(hex: hex).mix(with: .black, by: 0.42)
    }

    private func big(running: Bool, rest: Bool, elapsed: TimeInterval, now: Date) -> String {
        if running, rest, let since = app.runningSince { return since.formatted(date: .omitted, time: .shortened) }
        if running { return clockText(elapsed) }
        let today = mode.map { Clock.totals(on: now, ctx)[$0.id] ?? 0 } ?? 0
        return today < 60 ? "0m" : fmt(today)
    }

    private func caption(running: Bool, rest: Bool, left: TimeInterval) -> String {
        if !running { return "Today · tap to start" }
        if rest { return "Since" }
        return left >= 0 ? "\(fmt(max(left, 60))) left" : "\(fmt(-left)) over"
    }

    private func toggle() {
        app.viewID = nil
        Clock.toggle(ctx)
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
