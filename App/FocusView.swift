import SwiftUI
import Combine
import SwiftData
import WidgetKit
import UniformTypeIdentifiers

/// The main screen: the current mode's colour floods the top half, tasks sit on a sheet below.
struct FocusView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app

    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @Query(sort: \Project.order) private var projects: [Project]
    /// What's open, and what was finished today. Years of done tasks aren't read just to draw this.
    @Query private var tasks: [TaskItem]

    @State private var projectFilter: UUID?
    /// What's typed in the add line. Only that line reads it, so a letter doesn't redraw the whole screen.
    @State private var draft = AddLine.Draft()
    @State private var showTime: TimeSheet.Place?
    @State private var showCapture = false
    @State private var showModes = false
    @State private var confirmDelete: Mode?
    @State private var showWrap = false
    @State private var showYear = false
    @State private var showExport = false
    /// Held here rather than in its row, so the sheet stays open when a change moves the task off this list.
    @State private var openTask: TaskItem?
    @State private var shotGap: TimeEditTarget?
    /// Room for the row of dots.
    @State private var dotsWidth: CGFloat = 345
    @State private var showLater = false
    /// The app is tidying up by itself, so what it saves isn't you.
    @State private var tidying = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height
    @Environment(\.dynamicTypeSize) private var type
    /// The phone is on its side: the screen is just the clock.
    private var sideways: Bool { height == .compact }

    // The colour that fills the top, and the next one pouring out of its dot.
    @State private var shownHex: String?
    @State private var pourHex: String?
    @State private var pourOrigin: CGPoint = .zero
    @State private var pourScale: CGFloat = 0
    @State private var dotCenters: [UUID: CGPoint] = [:]
    // The goal moment.
    @State private var pulse = false
    @State private var cheers = 0

    private let autoTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    init() {
        let today = Calendar.current.startOfDay(for: .now)
        _tasks = Query(filter: #Predicate<TaskItem> { !$0.done || ($0.doneAt != nil && $0.doneAt! >= today) }, sort: \TaskItem.createdAt)
    }

    private var current: Mode? { modes.first { $0.id == app.shownID } ?? modes.first }
    /// The clock's mode, when it's running somewhere other than the mode on screen.
    private var runningElsewhere: Mode? {
        guard app.runningSince != nil, let id = app.activeID, id != current?.id else { return nil }
        return modes.first { $0.id == id }
    }

    var body: some View {
        let hex = current?.colorHex ?? "#2626D1"
        ZStack(alignment: .bottom) {
            if sideways {
                SidewaysClock()
            } else {
            ScrollView {
                VStack(spacing: 0) {
                    top(hex: hex)
                    sheet
                }
            }
            .scrollIndicators(.hidden)
            .background {
                // Colour above, paper below, so overscrolling never shows a gap.
                VStack(spacing: 0) {
                    flood(shownHex ?? hex)
                    Color.paper
                }
                .ignoresSafeArea()
            }
            .animation(.easeInOut(duration: 0.4), value: hex)
            }

            ToastBar()
        }
        .sheet(item: $showTime) { TimeSheet(opensAt: $0) }
        .sheet(isPresented: $showCapture) {
            CaptureSheet(defaultMode: current?.id, defaultProject: projectFilter)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showModes, onDismiss: { app.refresh(); Nudges.reschedule(ctx); SimpleComplexShortcuts.updateAppShortcutParameters() }) { ModesSheet() }
        .sheet(isPresented: $showWrap) { WrapSheet().presentationDetents([.large]) }
        .sheet(isPresented: $showYear) { YearSheet() }
        .sheet(isPresented: $showExport) { ExportSheet() }
        .sheet(item: $openTask) { TaskDetailSheet(task: $0) }
        .sheet(item: $shotGap) { TimeEditSheet(target: $0) }
        .confirmationDialog("Delete \(confirmDelete?.name ?? "mode")?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete mode and its tasks", role: .destructive) {
                if let m = confirmDelete { Store.removeMode(m, ctx, app) }
            }
        } message: {
            let open = confirmDelete.map { m in tasks.filter { $0.modeID == m.id && !$0.done && !$0.isHabit }.count } ?? 0
            Text((open == 0 ? "" : "Its \(open) open task\(open == 1 ? "" : "s") go too. ") + "Past time keeps its name and colour in your history.")
        }
        .onAppear {
            #if DEBUG
            if let screen = Shots.screen {
                Shots.seed(ctx)
                app.refresh()
                if let v = Shots.view { app.viewID = Store.modes(ctx).first { $0.name.lowercased() == v }?.id }
                showTime = screen == "time" || screen == "day" ? .today : TimeSheet.Place(rawValue: screen)
                showCapture = screen == "capture"
                showModes = screen == "modes" || screen == "grok" || screen == "fold"
                showWrap = screen == "wrap"
                showYear = screen == "year"
                showExport = screen == "export"
                // After the mode settles, as changing mode clears the picked project.
                if let f = Shots.filter { Task { try? await Task.sleep(for: .seconds(1)); projectFilter = projects.first { $0.name.lowercased() == f }?.id } }
                if screen == "gap", let g = FixTime.gaps(Clock.spans(on: .now, ctx)).first { shotGap = .gap(g) }
                if screen == "add", let g = FixTime.free(Clock.spans(on: .now, ctx), on: .now).first { shotGap = .gap(g) }
                return
            }
            #endif
            Store.seedIfNeeded(ctx)
            GrokLink.settleCalendarChoice()
            Store.migratePalette(ctx)
            Store.migrateOrange(ctx)
            // Siri learns the modes' names: "Start Study in Dot Points".
            SimpleComplexShortcuts.updateAppShortcutParameters()
            catchUp()
            app.refresh()
            Nudges.reschedule(ctx)
            openWrapIfAsked()
            openCaptureIfAsked()
            Task { await GrokLink.shared.refresh() }
        }
        .onChange(of: scenePhase) { old, phase in
            // Back from the background: show the mode the clock is in again.
            if phase == .active && old == .background { app.viewID = nil }
            if phase == .active { app.refresh(); catchUp(); Clock.changed(ctx); openWrapIfAsked(); openCaptureIfAsked(); Task { await GrokLink.shared.refresh() } }
            if phase == .background { Task { await GrokLink.shared.push() }; Nudges.reschedule(ctx) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            GrokLink.shared.changed()
            WidgetCenter.shared.reloadTimelines(ofKind: "Habits")
            // The end-of-block line says how many tasks you did.
            Nudges.scheduleBlock(ctx)
            // Ticking, adding or logging something is as good as a tap on the clock.
            if !tidying && UIApplication.shared.applicationState == .active { Clock.used(ctx) }
        }
        // iCloud has brought modes in.
        .onChange(of: modes.count) { _, _ in Store.tidySeeds(ctx); Store.leaveGoneModes(ctx); app.refresh(); SimpleComplexShortcuts.updateAppShortcutParameters() }
        .onReceive(autoTimer) { _ in runAuto() }
        // Paused or switched from the watch, a notification, a place: show it straight away.
        .onReceive(NotificationCenter.default.publisher(for: WatchLink.clockChanged)) { _ in app.refresh() }
        .onChange(of: projects.map(\.id)) { _, ids in
            if let f = projectFilter, !ids.contains(f) { projectFilter = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: DayWrap.openNotice)) { _ in openWrapIfAsked() }
        .onReceive(NotificationCenter.default.publisher(for: OpenCaptureIntent.notice)) { _ in openCaptureIfAsked() }
        .onChange(of: hex) { old, new in pour(from: old, to: new) }
        .onOpenURL { handle($0) }
        .onChange(of: app.activeID) { _, _ in Nudges.scheduleBlock(ctx) }
        .onChange(of: app.shownID) { _, _ in projectFilter = nil; app.openRow = nil }
        .onChange(of: app.runningSince) { _, since in
            if since != nil && Nudges.blockNudge && !Store.defaults.bool(forKey: "nudge.asked") {
                Store.defaults.set(true, forKey: "nudge.asked")
                Task { await Nudges.requestPermission(); Nudges.reschedule(ctx) }
            } else {
                Nudges.scheduleBlock(ctx)
            }
            Nudges.scheduleStill(ctx)
        }
    }

    // MARK: Top

    @ViewBuilder
    private func top(hex: String) -> some View {
        let on = Palette.on(hex)
        let rest = current?.isRest == true
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let totals = Clock.totals(on: tl.date, ctx)
            // "Running" here means running in the mode on screen; browsing another mode shows its day, stopped.
            let running = app.runningSince != nil && runningElsewhere == nil
            let elapsed = app.runningSince.map { tl.date.timeIntervalSince($0) } ?? 0
            let block = TimeInterval(app.block * 60)
            let todayHere = current.map { totals[$0.id] ?? 0 } ?? 0
            let goal = current.map { Clock.goal(for: $0) } ?? block
            let hit = !rest && goal > 0 && todayHere >= goal

            ZStack(alignment: .topLeading) {
                BlobView(color: Palette.tint(hex).mix(with: Color(hex: "#1D1C1A"), by: DayWrap.evening(tl.date, running: running) * (Palette.isLight(hex) ? 0.5 : 1)),
                         fast: running)
                    .frame(width: 440, height: 440)
                    .scaleEffect(pulse ? 1.22 : 1)
                    .animation(.spring(response: 0.45, dampingFraction: 0.45), value: pulse)
                    .offset(x: 170, y: -70)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    header(totals: totals, now: tl.date)

                    Spacer(minLength: 36)

                    // The old name slides off and blurs while the new one sharpens in, as the colour pours.
                    ZStack(alignment: .leading) {
                        Text(current?.name ?? "")
                            .font(.system(size: 92, weight: .heavy))
                            .tracking(-4.5)
                            .lineLimit(1)
                            .minimumScaleFactor(0.45)
                            .id(current?.id)
                            .transition(reduceMotion ? .opacity : .nameSwap)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .animation(.easeInOut(duration: 0.45), value: current?.id)

                    timerRow(running: running, elapsed: elapsed, block: block, today: todayHere, rest: rest, on: on, pill: Palette.pill(hex))
                        .padding(.top, 10)

                    // Running, the line says which block and what's left; the block's ticks are in the pill.
                    // Stopped, the bar alone shows today's goal: the time is just above it.
                    if running && !rest {
                        progressLabel(running: running, elapsed: elapsed, block: block, today: todayHere, goal: goal)
                            .padding(.top, 10)
                    } else {
                        progressBar(value: goal > 0 ? todayHere / goal : 0, done: hit, on: on, behind: flood(shownHex ?? hex, tl.date))
                            .padding(.top, 12)
                            // Rest has no target, so no bar; it keeps its space so the name doesn't jump when you swipe to it.
                            .opacity(rest ? 0 : 1)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Today's goal")
                            .accessibilityValue("\(todayHere < 60 ? "0m" : fmt(todayHere)) of \(fmt(goal))" + (hit ? ", done" : ""))
                            .accessibilityHidden(rest)
                    }

                    dots(totals: totals, on: on)
                        .padding(.top, 22)
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, 54)
            }
            .frame(minHeight: 440, alignment: .top)
            .background { pourLayer(base: shownHex ?? hex, now: tl.date) }
            .onChange(of: "\(current?.id.uuidString ?? "")|\(hit)") { old, new in
                // Only when this mode's time crosses its goal, not when switching to a mode that's already there.
                if new.hasSuffix("|true") && old.hasSuffix("|false") && old.dropLast(6) == new.dropLast(5) { cheer(goal) }
            }
        }
        .coordinateSpace(.named("top"))
        // Everything up here is large already, or a label that has to fit beside another. The sheet below grows all the way.
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .sensoryFeedback(.success, trigger: cheers)
        .foregroundStyle(on)
        .contentShape(Rectangle())
        .simultaneousGesture(
            DragGesture(minimumDistance: 30).onEnded { v in
                guard abs(v.translation.width) > abs(v.translation.height) * 1.5, abs(v.translation.width) > 60 else { return }
                step(v.translation.width < 0 ? 1 : -1)
            }
        )
    }

    private func header(totals: [UUID: TimeInterval], now: Date) -> some View {
        HStack {
            Text(now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)))
                .font(.subheadline)
            Spacer()
            Button { showCapture = true } label: {
                Image(systemName: "plus").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Quick capture")
            Button { showModes = true } label: {
                Image(systemName: "ellipsis").font(.system(size: 19, weight: .semibold)).frame(width: 44, height: 44)
            }
            .accessibilityLabel("Modes and settings")
            .padding(.trailing, -10)
        }
    }

    private func timerRow(running: Bool, elapsed: TimeInterval, block: TimeInterval, today: TimeInterval, rest: Bool, on: Color, pill: Color) -> some View {
        HStack(spacing: 8) {
            if rest, running, let since = app.runningSince {
                // Off has no clock to watch: just when it started.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text("since").font(.subheadline)
                    Text(since.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 40, weight: .semibold))
                        .tracking(-1)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityElement(children: .combine)
            } else if running {
                Text(clockText(elapsed))
                    .font(.system(size: 46, weight: .semibold))
                    .monospacedDigit()
                    .tracking(-1.2)
            } else {
                // Stopped: today's time in this mode, dimmed, instead of a row of zeros.
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Text(today < 60 ? "0m" : fmt(today))
                        .font(.system(size: 40, weight: .semibold))
                        .monospacedDigit()
                        .tracking(-1)
                    Text("today").font(.subheadline)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .accessibilityElement(children: .combine)
            }
            Spacer(minLength: 8)
            if let other = runningElsewhere, let since = app.runningSince {
                // Browsing: the clock keeps going in its own mode. Tap to go back to it.
                Button { app.viewID = nil } label: {
                    HStack(spacing: 6) {
                        RoughCircle().fill(Color(hex: other.colorHex)).frame(width: 10, height: 10)
                            .overlay(RoughCircle().stroke(on.opacity(0.5), lineWidth: 1.5))
                        Text(other.name).fontWeight(.semibold)
                        Text(since, style: .timer).monospacedDigit()
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(pill, in: Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clock running in \(other.name). Go back to it")
            } else if !rest {
            Menu {
                ForEach([25, 45, 60, 90, 120], id: \.self) { m in
                    Button(m == 120 ? "2h" : "\(m)m") { Clock.blockMinutes = m; app.refresh(); Nudges.scheduleBlock(ctx) }
                }
            } label: {
                HStack(spacing: 5) {
                    if running && elapsed <= block {
                        // The block in quarters, filling as it goes.
                        HStack(spacing: 3) {
                            ForEach(0..<4, id: \.self) { i in
                                // Each quarter fills from the bottom while it's the current one.
                                let f = min(max(elapsed / block * 4 - Double(i), 0), 1)
                                ZStack(alignment: .bottom) {
                                    RoundedRectangle(cornerRadius: 1.5).fill(on.opacity(0.28))
                                    RoundedRectangle(cornerRadius: 1.5).fill(on).frame(height: 15 * f)
                                }
                                .frame(width: 7, height: 15)
                            }
                        }
                        .padding(.trailing, 2)
                        .accessibilityHidden(true)
                    } else {
                        // Stopped, it's only the length you've picked: "of 60m" beside today's time read as a missed goal.
                        if running { Text("+\(fmt(elapsed - block)) over") }
                        else { Image(systemName: "timer").font(.system(size: 14, weight: .semibold)) }
                    }
                    Text(app.block == 120 ? "2h" : "\(app.block)m").fontWeight(.semibold)
                    if !running { Text("block") }
                }
                .font(.subheadline)
                .lineLimit(1)
                .fixedSize()
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(pill, in: Capsule())
            }
            .accessibilityLabel(running && elapsed <= block ? "Block length, \(fmt(block)). \(fmt(max(block - elapsed, 0))) left" : "Focus block, \(fmt(block))")
            }
            Button { toggle() } label: {
                Image(systemName: running ? "pause.fill" : "play")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(pill, in: RoughCircle())
            }
            .accessibilityLabel(running ? "Pause the clock" : runningElsewhere != nil ? "Switch the clock to \(current?.name ?? "this mode")" : "Start the clock")
            .sensoryFeedback(.impact(weight: .medium), trigger: running)
        }
    }

    /// Says what the bar measures: the running block, or today's goal while stopped.
    private func progressLabel(running: Bool, elapsed: TimeInterval, block: TimeInterval, today: TimeInterval, goal: TimeInterval) -> some View {
        let n = running ? Clock.blockNumber(ctx) : 0
        let left = block - elapsed
        let project = running ? projects.first { $0.id == app.projectID }?.name : nil
        return HStack {
            Text(running ? String(format: "Block %02d", max(n, 1)) + (project.map { " · \($0)" } ?? "") : "Today's goal")
                .lineLimit(1)
            Spacer()
            Text(running ? (left >= 0 ? "\(fmt(max(left, 60))) left" : "\(fmt(-left)) over") : "\(today < 60 ? "0m" : fmt(today)) of \(fmt(goal))" + (today >= goal ? " · done" : ""))
                .monospacedDigit()
                .fixedSize()
        }
        .font(.caption2.weight(.semibold))
        .tracking(2.5)
        .textCase(.uppercase)
    }

    /// The bar; once today's goal is met it ends in a tick.
    private func progressBar(value: Double, done: Bool, on: Color, behind: Color) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(on.opacity(0.22))
                Capsule().fill(on).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 6)
        .overlay(alignment: .trailing) {
            if done {
                Image(systemName: "checkmark")
                    .font(.system(size: 10, weight: .heavy))
                    .foregroundStyle(behind)
                    .frame(width: 20, height: 20)
                    .background(on, in: RoughCircle())
                    .transition(.scale.combined(with: .opacity))
                    .accessibilityLabel("Goal done")
            }
        }
        .animation(.easeOut(duration: 0.6), value: value)
        .animation(.spring(response: 0.35, dampingFraction: 0.55), value: done)
    }

    private func flood(_ hex: String, _ now: Date = .now) -> Color {
        app.flood(hex, now)
    }

    /// The colour behind the top, with the next mode's colour pouring out of its dot.
    private func pourLayer(base: String, now: Date) -> some View {
        GeometryReader { g in
            let f = g.frame(in: .named("top"))
            ZStack {
                flood(base, now)
                if let p = pourHex {
                    RoughCircle().fill(flood(p, now))
                        .frame(width: 1600, height: 1600)
                        .scaleEffect(pourScale)
                        .position(x: pourOrigin.x - f.minX, y: pourOrigin.y - f.minY)
                }
            }
            .frame(width: g.size.width, height: g.size.height)
            .clipped()
        }
        .ignoresSafeArea(edges: .top)
        .allowsHitTesting(false)
    }

    /// Seven or more get smaller to fit. Past what fits at all, the row scrolls.
    @ViewBuilder
    private func dots(totals: [UUID: TimeInterval], on: Color) -> some View {
        let slot = max(dotsWidth / CGFloat(max(modes.count, 1)), 40)
        Group {
            if dotsWidth / CGFloat(max(modes.count, 1)) < 40 {
                ScrollView(.horizontal) { dotRow(totals: totals, on: on, slot: 52).padding(.vertical, 4) }.scrollIndicators(.hidden)
            } else {
                dotRow(totals: totals, on: on, slot: slot)
            }
        }
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { dotsWidth = $0 }
    }

    private func dotRow(totals: [UUID: TimeInterval], on: Color, slot: CGFloat) -> some View {
        let dot = min(50, slot - 4)
        return HStack(alignment: .top, spacing: 0) {
            ForEach(Array(modes.enumerated()), id: \.element.id) { i, m in
                let active = m.id == current?.id
                let p = min((totals[m.id] ?? 0) / Clock.goal(for: m), 1)
                Button { select(m) } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            RoughCircle(seed: m.id.seed, line: 0).rotation(.degrees(-90)).stroke(on.opacity(0.25), lineWidth: 2.5)
                            RoughCircle(seed: m.id.seed, line: 0).trim(from: 0, to: p)
                                .stroke(on, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            // The current mode is a solid disc in the text colour, so it reads as "you're here".
                            RoughCircle(seed: m.id.seed &+ 1, line: 0).fill(active ? on : Color(hex: m.colorHex))
                                .overlay(RoughCircle(seed: m.id.seed &+ 1, line: 0).stroke(on.opacity(active ? 0 : 0.4), lineWidth: 2))
                                .padding(active ? 7 : 8)
                                .shadow(color: .black.opacity(active ? 0.18 : 0), radius: 6, y: 3)
                        }
                        .frame(width: dot, height: dot)
                        .frame(minHeight: 44)
                        .onGeometryChange(for: CGPoint.self) { g in
                            let r = g.frame(in: .named("top"))
                            return CGPoint(x: r.midX, y: r.midY)
                        } action: { dotCenters[m.id] = $0 }
                        Text(m.name)
                            .font(.caption)
                            .fontWeight(active ? .bold : .regular)
                            .lineLimit(1)
                            .minimumScaleFactor(0.7)
                    }
                    .frame(minWidth: min(52, slot - 2), maxWidth: modes.count > 5 ? slot : nil)
                }
                .buttonStyle(.plain)
                .contextMenu {
                    // Hold a dot to reorder or delete its mode.
                    Button { moveMode(m, by: -1) } label: { Label("Move left", systemImage: "arrow.left") }
                        .disabled(i == 0)
                    Button { moveMode(m, by: 1) } label: { Label("Move right", systemImage: "arrow.right") }
                        .disabled(i == modes.count - 1)
                    Button { showModes = true } label: { Label("Edit modes", systemImage: "slider.horizontal.3") }
                    if modes.count > 1 {
                        Button(role: .destructive) { confirmDelete = m } label: { Label("Delete \(m.name)", systemImage: "trash") }
                    }
                }
                .accessibilityLabel("\(m.name), \(fmt(totals[m.id] ?? 0)) today")
                .accessibilityAddTraits(active ? .isSelected : [])
                if i < modes.count - 1 { Spacer(minLength: modes.count > 5 ? 0 : 6) }
            }
        }
        .sensoryFeedback(.selection, trigger: current?.id)
    }

    // MARK: Sheet

    private var sheet: some View {
        let m = current
        let modeProjects = projects.filter { $0.modeID == m?.id }
        let today = Calendar.current.startOfDay(for: .now)
        let inView = tasks.filter { $0.modeID == m?.id && (projectFilter == nil || $0.projectID == projectFilter) && $0.isDue() && !$0.isHabit }
        let visible = TaskOrder.sorted(inView.filter { !$0.done || ($0.doneAt ?? .distantPast) >= today })
        let cleared = inView.filter { $0.done && ($0.doneAt ?? .distantPast) >= today }.count
        let open = inView.filter { !$0.done }.count
        let picked = modeProjects.first { $0.id == projectFilter }
        let tint = Color(hex: m?.colorHex ?? "#2626D1")
        let onTint = Palette.on(m?.colorHex ?? "#2626D1")

        return VStack(alignment: .leading, spacing: 0) {
            Button { showTime = .today } label: {
                Capsule().fill(Color.line).frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            .accessibilityLabel("Open time and history")

            Deck(mode: m?.id, openWrap: { showWrap = true }, openWeek: { showTime = .week }, openTask: { openTask = $0 }).id(m?.id)

            HabitStrip { openTask = $0 }

            // Project chips and the done count share a row. A mode with no projects has no row: the tasks start straight away.
            if !modeProjects.isEmpty {
                HStack(spacing: 8) {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            chip("All", selected: projectFilter == nil) { projectFilter = nil }
                            ForEach(modeProjects) { p in chip(p.name, selected: projectFilter == p.id, live: app.runningSince != nil && app.projectID == p.id ? tint : nil) { projectFilter = p.id } }
                        }
                    }
                    .scrollIndicators(.hidden)
                    // The project chips need the whole row at the largest text.
                    if open + cleared > 0 && !type.isAccessibilitySize {
                        Text("\(cleared) of \(open + cleared)").font(.subheadline).foregroundStyle(Color.mute).fixedSize()
                    }
                }
                .padding(.top, 4)
            }

            if let picked { ProjectHeader(project: picked).id(picked.id) }

            LazyVStack(spacing: 0) {
                if projectFilter == nil && !modeProjects.isEmpty {
                    // Under All: tasks with no project first, then one small heading per project.
                    let ids = Set(modeProjects.map(\.id))
                    ForEach(visible.filter { $0.projectID.map { !ids.contains($0) } ?? true }) { t in
                        row(t, visible, tint, onTint)
                    }
                    ForEach(modeProjects) { p in
                        let mine = visible.filter { $0.projectID == p.id }
                        if !mine.isEmpty {
                            projectHeading(p, done: mine.filter(\.done).count, of: mine.count)
                            ForEach(mine) { t in row(t, visible, tint, onTint) }
                        }
                    }
                } else {
                    ForEach(visible) { t in row(t, visible, tint, onTint) }
                }
                if visible.isEmpty {
                    // The blob, resting, in the mode's colour.
                    VStack(spacing: 14) {
                        BlobView(color: Color(hex: m?.colorHex ?? "#C5CDC5"), fast: false)
                        .frame(width: 100, height: 92)
                        .accessibilityHidden(true)
                        VStack(spacing: 3) {
                            Text(m?.isRest == true ? "Nothing to do." : "All clear.").font(.headline).foregroundStyle(Color.ink)
                            if m?.isRest == true { Text("That is the point.").font(.subheadline).foregroundStyle(Color.mute) }
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 34)
                    .padding(.bottom, 22)
                }
            }
            .padding(.top, 4)

            AddLine(prompt: "Task for \(picked?.name ?? m?.name ?? "this mode")", draft: draft, add: addTask)
                .padding(.vertical, 16)

            later

            Button { showTime = .today } label: {
                HStack(spacing: 8) {
                    Text("Time and history")
                    Image(systemName: "arrow.up")
                }
                .font(.subheadline)
                .foregroundStyle(Color.mute)
                .frame(maxWidth: .infinity, minHeight: 48)
            }
            .overlay(alignment: .top) { Rectangle().fill(Color.line).frame(height: 1) }
            .padding(.top, 18)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 40)
        .frame(maxWidth: .infinity, minHeight: 520, alignment: .top)
        .foregroundStyle(Color.ink)
        .background(Color.paper, in: UnevenRoundedRectangle(topLeadingRadius: 28, topTrailingRadius: 28))
        .padding(.top, -28)
    }

    /// Repeating tasks and habits whose day isn't today, folded into one line so they can still be found and changed.
    @ViewBuilder
    private var later: some View {
        let list = tasks.filter { ($0.isHabit || $0.modeID == current?.id) && $0.repeats && !$0.isDue() && (projectFilter == nil || $0.projectID == projectFilter) }
        if !list.isEmpty {
            VStack(alignment: .leading, spacing: 0) {
                Button { withAnimation(.snappy) { showLater.toggle() } } label: {
                    HStack(spacing: 6) {
                        Text("Not today · \(list.count)")
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).rotationEffect(.degrees(showLater ? 90 : 0))
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                    .foregroundStyle(Color.mute)
                    .frame(minHeight: 44)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showLater ? "Folds them away" : "Shows what comes back on other days")
                if showLater {
                    ForEach(list) { t in
                        Button { openTask = t } label: {
                            HStack(spacing: 10) {
                                Text(t.title).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                                Spacer(minLength: 8)
                                Text(Weekday.label(t.repeatSet)).font(.footnote).foregroundStyle(Color.mute)
                                Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
                            }
                            .frame(minHeight: 48)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
    }

    private func row(_ t: TaskItem, _ list: [TaskItem], _ tint: Color, _ onTint: Color) -> some View {
        TaskRow(task: t, tint: tint, onTint: onTint, open: { openTask = t },
                drop: { id, after in
                    guard let moved = tasks.first(where: { $0.id == id }), moved.modeID == t.modeID else { return }
                    place(moved, after: after, of: t, in: list)
                },
                nudge: { by in
                    // One place up or down, for VoiceOver.
                    let part = list.filter { $0.projectID == t.projectID && TaskOrder.rank($0) == TaskOrder.rank(t) }
                    guard let i = part.firstIndex(where: { $0.id == t.id }), part.indices.contains(i + by) else { return }
                    place(t, after: by > 0, of: part[i + by], in: list)
                })
    }

    /// Dropped under another project's heading, a task joins that project.
    private func place(_ t: TaskItem, after: Bool, of target: TaskItem, in list: [TaskItem]) {
        withAnimation(.snappy) {
            t.projectID = target.projectID
            TaskOrder.place(t, after: after, of: target, in: list.filter { $0.projectID == target.projectID })
        }
        try? ctx.save()
    }

    /// "Website · 7h 10m this week", or its goal until it has time. Tapping it filters to the project.
    /// The done count is only in the row above, not repeated here.
    private func projectHeading(_ p: Project, done: Int, of total: Int) -> some View {
        Button { projectFilter = p.id } label: {
            HStack(alignment: .firstTextBaseline) {
                Text(p.name).fontWeight(.bold).lineLimit(1)
                ProjectWeek(id: p.id, fallback: p.goal).foregroundStyle(Color.mute).monospacedDigit().lineLimit(1)
                Spacer()
            }
            .font(.footnote)
            .padding(.top, 20)
            .padding(.bottom, 2)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(p.name), \(done) of \(total) done. Show only this project.")
    }

    /// `live` is the mode's colour when the clock is counting toward this project: a small dot says so.
    private func chip(_ title: String, selected: Bool, live: Color? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 7) {
                if let live {
                    RoughCircle().fill(live).frame(width: 9, height: 9)
                        .overlay(RoughCircle().stroke(selected ? Color.paper : Color.clear, lineWidth: 1.5))
                        .accessibilityLabel("Counting time")
                }
                Text(title)
            }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .frame(minHeight: 40)
                .foregroundStyle(selected ? Color.paper : Color.mute)
                .background(selected ? Color.ink : Color.clear, in: Capsule())
                .overlay(Capsule().stroke(selected ? Color.clear : Color.line))
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Actions

    private func moveMode(_ m: Mode, by d: Int) {
        var list = modes
        guard let i = list.firstIndex(where: { $0.id == m.id }), list.indices.contains(i + d) else { return }
        list.swapAt(i, i + d)
        withAnimation(.snappy) { for (n, x) in list.enumerated() { x.order = n } }
        try? ctx.save()
        Clock.changed(ctx)
    }

    /// Tapping a dot: stopped, it picks the mode; running, it only looks, and the clock stays where it is.
    private func select(_ m: Mode) {
        if app.runningSince != nil {
            app.viewID = m.id == app.activeID ? nil : m.id
        } else {
            Clock.select(m.id, ctx)
            app.refresh()
        }
    }

    /// Play: start here, or, when the clock is running in another mode, move it here.
    private func toggle() {
        if runningElsewhere != nil, let m = current {
            Clock.start(m.id, ctx)
        } else {
            // Stopped: play starts the mode on screen.
            if app.runningSince == nil, let m = current { Clock.activeModeID = m.id; app.viewID = nil }
            Clock.toggle(ctx)
        }
        app.refresh()
    }

    private func step(_ d: Int) {
        guard let cur = current, let i = modes.firstIndex(where: { $0.id == cur.id }), !modes.isEmpty else { return }
        select(modes[(i + d + modes.count) % modes.count])
    }

    private func addTask(_ line: String) -> Bool {
        let t = CaptureParser.clean(line)
        guard !t.isEmpty, let m = current else { return false }
        let mode = m.id, project = projectFilter, ctx = ctx
        let added = QuickAdd.add(t, mode: mode, project: project, ctx)
        try? ctx.save()
        // Read a day or a project off it: say so, with a way back to what you typed.
        if let note = added.note {
            let task = added.task
            app.show("\(task.title): \(note)") {
                QuickAdd.asTyped(task, t, mode: mode, project: project)
                try? ctx.save()
            }
        }
        return true
    }

    /// The new mode's colour pours out of its dot; without a dot to pour from (or with Reduce Motion) it fades.
    private func pour(from old: String, to new: String) {
        guard !reduceMotion, !sideways, let id = current?.id, let o = dotCenters[id] else {
            withAnimation(.easeInOut(duration: 0.4)) { shownHex = new; pourHex = nil }
            return
        }
        shownHex = pourHex ?? old
        pourHex = new
        pourOrigin = o
        pourScale = 0.02
        withAnimation(.easeIn(duration: 0.5)) { pourScale = 1 } completion: {
            guard pourHex == new else { return }
            shownHex = new
            pourHex = nil
            pourScale = 0
        }
    }

    /// Today's goal just landed: the blob swells and settles, the phone taps, a toast says so.
    private func cheer(_ goal: TimeInterval) {
        cheers += 1
        pulse = true
        app.show("\(current?.name ?? "Goal") done for today · \(fmt(goal))")
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(450))
            pulse = false
        }
    }

    private func openWrapIfAsked() {
        guard DayWrap.pending else { return }
        DayWrap.pending = false
        if !showWrap { alone { showWrap = true } }
    }

    /// Only one sheet can be up, and a second one asked for from outside would do nothing. So close what's open
    /// (each keeps what you've typed), wait until it has gone, then open this one.
    private func alone(_ open: @escaping () -> Void) {
        guard showTime != nil || showCapture || showModes || showWrap || showYear || showExport || openTask != nil || confirmDelete != nil else { open(); return }
        showTime = nil; showCapture = false; showModes = false; showWrap = false; showYear = false; showExport = false
        openTask = nil; confirmDelete = nil
        Task { @MainActor in
            let window = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.keyWindow }.first
            for _ in 0..<30 {
                try? await Task.sleep(for: .milliseconds(100))
                if window?.rootViewController?.presentedViewController == nil { break }
            }
            open()
        }
    }

    /// The Add task control asked for Quick capture.
    private func openCaptureIfAsked() {
        guard OpenCaptureIntent.pending else { return }
        OpenCaptureIntent.pending = false
        if !showCapture { alone { showCapture = true } }
    }

    /// Coming back to the app: if the Still working? question went unanswered, stop at the last tap. Then count this as a tap.
    private func checkStill() {
        // A card asks about the time since, so nothing is lost.
        if Clock.autoStopIfIgnored(ctx) != nil { app.refresh() }
        Clock.touch()
    }

    /// Opening the app, in the order things happened: an event that ended, a clock left running, then anything due now.
    private func catchUp() {
        let since = Clock.runningSince
        if let msg = CalendarSwitch.settle(ctx) {
            // It stopped at the event's end. If that was a little while ago, a card asks about the time since.
            Clock.askAfterEvent(since: since, ctx)
            app.refresh()
            app.show(msg)
        }
        checkStill()
        runAuto()
    }

    private func runAuto() {
        tidying = true
        defer { tidying = false }
        Store.tidySeeds(ctx)
        Store.leaveGoneModes(ctx)
        Store.resetRoutines(ctx)
        if let msg = CalendarSwitch.check(ctx) { app.refresh(); app.show(msg) }
        if let m = Clock.autoCheck(ctx) {
            app.refresh()
            // Caught up late: it starts from now, and one tap takes it back to the time it was set for.
            if let due = Clock.autoDue, Date.now.timeIntervalSince(due) >= 120 {
                app.show("Auto-switched to \(m.name)", button: "Count from \(due.formatted(date: .omitted, time: .shortened))") { [ctx, app] in
                    Clock.countFrom(due, ctx)
                    app.refresh()
                }
            } else {
                app.show("Auto-switched to \(m.name)")
            }
        }
    }

    /// simplecomplex://mode/build switches to that mode and starts the clock.
    private func handle(_ url: URL) {
        guard url.host == "mode", let name = url.pathComponents.dropFirst().first?.lowercased(),
              let m = modes.first(where: { $0.name.lowercased() == name }) else { return }
        Clock.settle(ctx)
        Clock.start(m.id, ctx)
        app.refresh()
    }
}

/// The line at the end of the list for typing a task. It holds its own text, so typing stays quick on a long list.
private struct AddLine: View {
    /// Outlives the line, which goes while the phone is on its side.
    @Observable final class Draft { var text = "" }

    let prompt: String
    @Bindable var draft: Draft
    /// Whether there was something to add.
    let add: (String) -> Bool
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: "plus").foregroundStyle(Color.mute).frame(width: 26)
            TextField(prompt, text: $draft.text)
                .focused($focused)
                .submitLabel(.done)
                .onSubmit { if add(draft.text) { draft.text = ""; focused = true } }
        }
    }
}

/// One task: tap the circle to tick it, tap the text to edit, the chevron (or a long-press) to open it.
/// Pull it right to start the clock on it, left for Move and Delete. Hold and drag to put it somewhere else.
struct TaskRow: View {
    @Bindable var task: TaskItem
    let tint: Color
    let onTint: Color
    let open: () -> Void
    /// Another task (its id) was dropped on this one, on its lower half or not.
    let drop: (UUID, Bool) -> Void
    /// Move this one up (-1) or down (1).
    let nudge: (Int) -> Void
    @Environment(\.modelContext) private var ctx
    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @Environment(AppModel.self) private var app
    @ScaledMetric(relativeTo: .body) private var circle = 26.0
    /// How far the finger has pulled the row.
    @State private var pull: CGFloat = 0
    @State private var height: CGFloat = 0
    @State private var editing = false
    @FocusState private var typing: Bool
    /// Where a dragged task would land: above this one, below it, or not here.
    @State private var landing: VerticalEdge?

    private static let actions: CGFloat = 152
    /// Move and Delete are showing.
    private var opened: Bool { app.openRow == task.id }
    /// Where the row sits: right for the clock (open tasks only), left for its buttons, stiff past either.
    private var shift: CGFloat {
        let x = pull - (opened ? Self.actions : 0)
        if x > 0 { return opened || task.done ? 0 : x < 90 ? x : 90 + (x - 90) * 0.2 }
        return x > -Self.actions ? x : -Self.actions + (x + Self.actions) * 0.2
    }
    /// Letting go would start the clock.
    private var armed: Bool { shift >= 72 }

    private func close() { withAnimation(.snappy) { pull = 0; if opened { app.openRow = nil } } }

    private func delete() {
        let copy = TaskCopy(task), ctx = ctx
        withAnimation(.snappy) { if opened { app.openRow = nil }; ctx.delete(task) }
        try? ctx.save()
        app.show("Task deleted") { copy.bringBack(ctx) }
    }

    private func move(to m: Mode) {
        let copy = TaskCopy(task), ctx = ctx
        withAnimation(.snappy) { if opened { app.openRow = nil }; task.modeID = m.id; task.projectID = nil }
        try? ctx.save()
        app.show("Moved to \(m.name)") { copy.putBack(ctx) }
    }

    private func startHere() { app.start(task, ctx) }

    private func tomorrow() {
        let copy = TaskCopy(task), ctx = ctx
        withAnimation(.snappy) { task.focusDay = DayWrap.tomorrowKey() }
        try? ctx.save()
        app.show("Planned for tomorrow") { copy.putBack(ctx) }
    }

    var body: some View {
        row
            .background(Color.paper)
            .overlay {
                // Open, a tap anywhere on it closes it.
                if opened { Color.clear.contentShape(Rectangle()).onTapGesture(perform: close).accessibilityHidden(true) }
            }
            .offset(x: shift)
            .background(alignment: .trailing) { if shift < 0 { buttons } }
            .background(alignment: .leading) {
                if shift > 0 {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(armed ? onTint : Color.mute)
                        .frame(width: 40, height: 40)
                        .background(armed ? tint : Color.card, in: RoughCircle())
                        .scaleEffect(armed ? 1 : 0.8)
                        .opacity(min(shift / 40, 1))
                        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: armed)
                        .accessibilityHidden(true)
                }
            }
            .overlay(alignment: landing == .bottom ? .bottom : .top) {
                if landing != nil { Capsule().fill(Color.ink).frame(height: 3).offset(y: landing == .bottom ? 1.5 : -1.5) }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0 }
            .onDrop(of: [.dotTask], delegate: RowDrop(app: app, id: task.id, height: height, landing: $landing, drop: drop))
            // Right starts the clock on it; left shows Move and Delete.
            .simultaneousGesture(DragGesture(minimumDistance: 24)
                .onChanged { v in
                    let w = v.translation.width
                    guard pull != 0 || abs(w) > abs(v.translation.height) * 1.5 else { return }
                    if app.openRow != nil && !opened { withAnimation(.snappy) { app.openRow = nil } }
                    pull = abs(w) <= 24 ? 0 : w - (w > 0 ? 24 : -24)
                }
                .onEnded { _ in
                    if armed { startHere() }
                    let left = shift < -Self.actions / 2
                    withAnimation(.snappy) {
                        pull = 0
                        if left { app.openRow = task.id } else if opened { app.openRow = nil }
                    }
                })
            .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
            .accessibilityAction(named: "Start the clock on this") { startHere() }
            .accessibilityAction(named: "Move up") { nudge(-1) }
            .accessibilityAction(named: "Move down") { nudge(1) }
            .accessibilityAction(named: "Delete") { delete() }
    }

    /// Behind the row, once it's pulled left.
    private var buttons: some View {
        HStack(spacing: 0) {
            Menu {
                ForEach(modes.filter { $0.id != task.modeID }) { m in Button(m.name) { move(to: m) } }
            } label: {
                Text("Move").frame(width: Self.actions / 2).frame(maxHeight: .infinity).background(Color(hex: "#4A4744"))
            }
            Button(action: delete) {
                Text("Delete").frame(width: Self.actions / 2).frame(maxHeight: .infinity).background(Color(hex: "#B3261E"))
            }
            .buttonStyle(.plain)
        }
        .font(.subheadline.weight(.semibold))
        .lineLimit(1)
        .minimumScaleFactor(0.5)
        .foregroundStyle(.white)
    }

    private var row: some View {
        HStack(spacing: 14) {
            TaskCircle(task: task, tint: tint, onTint: onTint, size: min(circle, 44)) { before in
                app.show("Done") { [ctx] in before.putBack(ctx) }
            }

            VStack(alignment: .leading, spacing: 3) {
                // A text field only while you're editing it: one takes the long press that a drag or the menu needs.
                if editing {
                    TextField("Task", text: $task.title, axis: .vertical)
                        .focused($typing)
                        .foregroundStyle(task.done ? Color.mute : Color.ink)
                        // A field that wraps takes Return as a new line, so finish here instead.
                        .onChange(of: task.title) { _, t in
                            guard t.contains(where: \.isNewline) else { return }
                            task.title = t.split(whereSeparator: \.isNewline).joined(separator: " ")
                            typing = false
                        }
                        .onAppear { typing = true }
                        .onChange(of: typing) { _, on in if !on { editing = false; try? ctx.save() } }
                } else {
                    Text(task.title.isEmpty ? "Task" : task.title)
                        .strikethrough(task.done)
                        .foregroundStyle(task.done || task.title.isEmpty ? Color.mute : Color.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { editing = true }
                        .accessibilityHint("Edits it")
                        .accessibilityAddTraits(.isButton)
                        .accessibilityIdentifier("task-\(task.title)")
                }
                if let sub = subline {
                    HStack(spacing: 4) {
                        if locked { Image(systemName: "lock.fill").font(.system(size: 10, weight: .semibold)) }
                        else if task.isFocus() { Image(systemName: "sun.max.fill").font(.system(size: 10, weight: .semibold)) }
                        else if task.repeats { Image(systemName: "arrow.clockwise").font(.system(size: 10, weight: .semibold)) }
                        Text(sub)
                    }
                    .font(.footnote)
                    .foregroundStyle(Color.mute)
                }
            }

            if task.hasDetail {
                Button(action: open) {
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Color.mute)
                        .frame(width: 32, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Open \(task.title)")
            }
        }
        .padding(.vertical, task.hasDetail || subline != nil ? 10 : 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
        .contentShape(Rectangle())
        #if DEBUG
        .onAppear {
            if Shots.screen == "detail" && task.title == "Evening skincare" { open() }
            if Shots.screen == "project" && task.title == "Pick three photos for the header" { open() }
            if Shots.pull && task.title == "Pick three photos for the header" { pull = 84 }
            if Shots.screen == "swipe" && task.title == "Send the invoice" { app.openRow = task.id }
            if Shots.screen == "undo" && task.title == "Pick three photos for the header" { delete() }
        }
        #endif
        .onDrag {
            app.dragging = task.id
            return NSItemProvider(item: Data(task.id.uuidString.utf8) as NSData, typeIdentifier: UTType.dotTask.identifier)
        }
        .contextMenu {
            if !task.done {
                Button { startHere() } label: { Label("Start the clock on this", systemImage: "play") }
            }
            Button(action: open) {
                Label(task.hasDetail ? "Open" : "Day, project, steps…", systemImage: "list.bullet")
            }
            if !task.done && !task.repeats && task.focusDay != DayWrap.tomorrowKey() {
                Button { tomorrow() } label: { Label("Tomorrow", systemImage: "sunrise") }
            }
            Menu("Move to") {
                ForEach(modes.filter { $0.id != task.modeID }) { m in
                    Button(m.name) { move(to: m) }
                }
            }
            Button { makeHabit() } label: { Label("Make it a habit", systemImage: "circle.grid.2x2") }
            Button(role: .destructive) { delete() } label: { Label("Delete", systemImage: "trash") }
        }
    }

    /// Into the strip on every mode, every day unless it already has its days.
    private func makeHabit() {
        let t = task, ctx = ctx, days = task.repeatSet
        withAnimation(.snappy) {
            t.isHabit = true
            if days.isEmpty { t.setRepeat(Set(1...7)) }
        }
        try? ctx.save()
        app.show("Now a habit, on every mode") {
            t.isHabit = false
            if days.isEmpty { t.setRepeat([]) }
            try? ctx.save()
        }
    }

    /// One of the three locked in for today or a day to come.
    private var locked: Bool { !task.done && task.focusDay >= TaskItem.dayKey(.now) && task.lock(on: task.focusDay) != nil }

    /// "Every day · 3 of 4 steps", "from yesterday", "open 4 days", or nothing.
    private var subline: String? {
        var parts: [String] = []
        if task.isFocus() { parts.append(locked ? "Locked in" : "Today") }
        if let day = task.plannedLabel() { parts.append(locked ? "Locked in for \(day == "Tomorrow" ? "tomorrow" : day)" : day) }
        if task.repeats { parts.append(Weekday.label(task.repeatSet)) }
        let p = task.progress()
        if p.1 > 0 { parts.append(task.done ? "\(p.1) steps" : "\(p.0) of \(p.1) steps") }
        // Planned for a day that's gone: say which, rather than how long it has been open.
        let missed = task.missedLabel()
        if let missed { parts.append(missed) }
        switch missed == nil ? task.daysOpen() : 0 {
        case 0: break
        case 1: parts.append("from yesterday")
        case let d: parts.append("open \(d) days")
        }
        if parts.isEmpty && !task.note.isEmpty { parts.append("Note") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

extension UTType {
    /// A task being dragged inside the app. Its own type, so it can't be dropped into a task's text.
    static let dotTask = UTType(exportedAs: "com.jordandf.simplecomplex.task")
}

/// Shows where a dragged task would land, and puts it there.
private struct RowDrop: DropDelegate {
    let app: AppModel
    let id: UUID
    let height: CGFloat
    @Binding var landing: VerticalEdge?
    let drop: (UUID, Bool) -> Void

    func validateDrop(info: DropInfo) -> Bool { app.dragging != nil && info.hasItemsConforming(to: [.dotTask]) }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        landing = app.dragging == id ? nil : info.location.y > height / 2 ? .bottom : .top
        return DropProposal(operation: .move)
    }

    func dropExited(info: DropInfo) { landing = nil }

    func performDrop(info: DropInfo) -> Bool {
        let after = info.location.y > height / 2
        landing = nil
        guard let moved = app.dragging else { return false }
        app.dragging = nil
        if moved != id { drop(moved, after) }
        return true
    }
}

/// The mode name changing: in from the right, sharpening; out to the left, blurring.
private struct NameSwap: ViewModifier {
    let x: CGFloat
    let blur: CGFloat
    let opacity: Double
    func body(content: Content) -> some View { content.offset(x: x).blur(radius: blur).opacity(opacity) }
}

extension AnyTransition {
    static var nameSwap: AnyTransition {
        .asymmetric(
            insertion: .modifier(active: NameSwap(x: 48, blur: 10, opacity: 0), identity: NameSwap(x: 0, blur: 0, opacity: 1)),
            removal: .modifier(active: NameSwap(x: -48, blur: 10, opacity: 0), identity: NameSwap(x: 0, blur: 0, opacity: 1)))
    }
}
