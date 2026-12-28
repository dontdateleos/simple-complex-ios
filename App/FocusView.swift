import SwiftUI
import Combine
import SwiftData
import WidgetKit

/// The main screen: the current mode's colour floods the top half, tasks sit on a sheet below.
struct FocusView: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.scenePhase) private var scenePhase
    @Environment(AppModel.self) private var app

    @Query(sort: \Mode.order) private var modes: [Mode]
    @Query(sort: \Project.order) private var projects: [Project]
    @Query(sort: \TaskItem.createdAt) private var tasks: [TaskItem]

    @State private var projectFilter: UUID?
    @State private var newTask = ""
    @State private var showTime = false
    @State private var showCapture = false
    @State private var showModes = false
    @State private var confirmDelete: Mode?
    @State private var showWrap = false
    @State private var showYear = false
    /// Held here rather than in its row, so the sheet stays open when a change moves the task off this list.
    @State private var openTask: TaskItem?
    @State private var shotGap: TimeEditTarget?
    @FocusState private var addFocused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.verticalSizeClass) private var height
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

            if let t = app.toast {
                Text(t)
                    .font(.subheadline)
                    .padding(.horizontal, 18).padding(.vertical, 12)
                    .background(Color.ink, in: Capsule())
                    .foregroundStyle(Color.paper)
                    .padding(.bottom, 24)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.spring(duration: 0.3), value: app.toast)
        .sheet(isPresented: $showTime) { TimeSheet() }
        .sheet(isPresented: $showCapture) {
            CaptureSheet(defaultMode: current?.id, defaultProject: projectFilter)
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showModes, onDismiss: { app.refresh() }) { ModesSheet() }
        .sheet(isPresented: $showWrap) { WrapSheet().presentationDetents([.large]) }
        .sheet(isPresented: $showYear) { YearSheet() }
        .sheet(item: $openTask) { TaskDetailSheet(task: $0) }
        .sheet(item: $shotGap) { TimeEditSheet(target: $0) }
        .confirmationDialog("Delete \(confirmDelete?.name ?? "mode")?",
                            isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete mode and its tasks", role: .destructive) {
                if let m = confirmDelete { Store.deleteMode(m, ctx); app.refresh() }
            }
        } message: {
            let open = confirmDelete.map { m in tasks.filter { $0.modeID == m.id && !$0.done && !$0.isHabit }.count } ?? 0
            Text((open == 0 ? "" : "Its \(open) open task\(open == 1 ? "" : "s") go too. ") + "Past time stays in your history.")
        }
        .onAppear {
            #if DEBUG
            if let screen = Shots.screen {
                Shots.seed(ctx)
                app.refresh()
                if let v = Shots.view { app.viewID = Store.modes(ctx).first { $0.name.lowercased() == v }?.id }
                showTime = screen == "time"
                showCapture = screen == "capture"
                showModes = screen == "modes" || screen == "grok" || screen == "fold"
                showWrap = screen == "wrap"
                showYear = screen == "year"
                // After the mode settles, as changing mode clears the picked project.
                if let f = Shots.filter { Task { try? await Task.sleep(for: .seconds(1)); projectFilter = projects.first { $0.name.lowercased() == f }?.id } }
                if screen == "gap", let g = FixTime.gaps(Clock.spans(on: .now, ctx)).first { shotGap = .gap(g) }
                return
            }
            #endif
            Store.seedIfNeeded(ctx)
            GrokLink.settleCalendarChoice()
            Store.migratePalette(ctx)
            Store.migrateOrange(ctx)
            Store.resetRoutines(ctx)
            catchUp()
            app.refresh()
            Nudges.reschedule(ctx)
            openWrapIfAsked()
            Task { await GrokLink.shared.refresh() }
        }
        .onChange(of: scenePhase) { old, phase in
            // Back from the background: show the mode the clock is in again.
            if phase == .active && old == .background { app.viewID = nil }
            if phase == .active { app.refresh(); catchUp(); Clock.changed(ctx); openWrapIfAsked(); Task { await GrokLink.shared.refresh() } }
            if phase == .background { Task { await GrokLink.shared.push() }; Nudges.reschedule(ctx) }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in
            GrokLink.shared.changed()
            WidgetCenter.shared.reloadTimelines(ofKind: "Habits")
            // The end-of-block line says how many tasks you did.
            Nudges.scheduleBlock(ctx)
        }
        // iCloud has brought modes in.
        .onChange(of: modes.count) { _, _ in Store.tidySeeds(ctx); app.refresh() }
        .onReceive(autoTimer) { _ in runAuto() }
        // Paused or switched from the watch, a notification, a place: show it straight away.
        .onReceive(NotificationCenter.default.publisher(for: WatchLink.clockChanged)) { _ in app.refresh() }
        .onChange(of: projects.map(\.id)) { _, ids in
            if let f = projectFilter, !ids.contains(f) { projectFilter = nil }
        }
        .onReceive(NotificationCenter.default.publisher(for: DayWrap.openNotice)) { _ in openWrapIfAsked() }
        .onChange(of: hex) { old, new in pour(from: old, to: new) }
        .onOpenURL { handle($0) }
        .onChange(of: app.activeID) { _, _ in Nudges.scheduleBlock(ctx) }
        .onChange(of: app.shownID) { _, _ in projectFilter = nil }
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
                BlobView(color: Palette.tint(hex).mix(with: Color(hex: "#1D1C1A"), by: DayWrap.evening(tl.date, running: running)),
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

                    timerRow(running: running, elapsed: elapsed, block: block, today: todayHere, rest: rest, on: on)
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
                .opacity(0.85)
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

    private func timerRow(running: Bool, elapsed: TimeInterval, block: TimeInterval, today: TimeInterval, rest: Bool, on: Color) -> some View {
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
                .opacity(0.62)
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
                        Text(since, style: .timer).monospacedDigit().opacity(0.85)
                    }
                    .font(.subheadline)
                    .lineLimit(1)
                    .padding(.horizontal, 14)
                    .frame(height: 40)
                    .background(on.opacity(0.15), in: Capsule())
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
                        Text(running ? "+\(fmt(elapsed - block)) over" : "of").opacity(0.85)
                    }
                    Text(app.block == 120 ? "2h" : "\(app.block)m").fontWeight(.semibold)
                    if !running { Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)) }
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(on.opacity(0.15), in: Capsule())
            }
            .accessibilityLabel(running && elapsed <= block ? "Block length, \(fmt(block)). \(fmt(max(block - elapsed, 0))) left" : "Focus block length")
            }
            Button { toggle() } label: {
                Image(systemName: running ? "pause.fill" : "play")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(on.opacity(0.15), in: RoughCircle())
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
        .opacity(0.8)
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

    private func dots(totals: [UUID: TimeInterval], on: Color) -> some View {
        HStack(alignment: .top) {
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
                        .frame(width: 50, height: 50)
                        .onGeometryChange(for: CGPoint.self) { g in
                            let r = g.frame(in: .named("top"))
                            return CGPoint(x: r.midX, y: r.midY)
                        } action: { dotCenters[m.id] = $0 }
                        Text(m.name)
                            .font(.caption)
                            .fontWeight(active ? .bold : .regular)
                            .opacity(active ? 1 : 0.78)
                            .lineLimit(1)
                    }
                    .frame(minWidth: 52)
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
                if i < modes.count - 1 { Spacer(minLength: 6) }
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
        let visible = inView.filter { !$0.done || ($0.doneAt ?? .distantPast) >= today }
            .sorted { ($0.done ? 2 : $0.isFocus() ? 0 : 1, $0.createdAt) < ($1.done ? 2 : $1.isFocus() ? 0 : 1, $1.createdAt) }
        let cleared = inView.filter { $0.done && ($0.doneAt ?? .distantPast) >= today }.count
        let open = inView.filter { !$0.done }.count
        let picked = modeProjects.first { $0.id == projectFilter }
        let tint = Color(hex: m?.colorHex ?? "#2626D1")
        let onTint = Palette.on(m?.colorHex ?? "#2626D1")

        return VStack(alignment: .leading, spacing: 0) {
            Button { showTime = true } label: {
                Capsule().fill(Color.line).frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            .accessibilityLabel("Open time and history")

            Deck(mode: m?.id, openWrap: { showWrap = true }, openTime: { showTime = true }).id(m?.id)

            HabitStrip()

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
                    if open + cleared > 0 {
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
                        TaskRow(task: t, tint: tint, onTint: onTint) { openTask = t }
                    }
                    ForEach(modeProjects) { p in
                        let mine = visible.filter { $0.projectID == p.id }
                        if !mine.isEmpty {
                            projectHeading(p, done: mine.filter(\.done).count, of: mine.count)
                            ForEach(mine) { t in TaskRow(task: t, tint: tint, onTint: onTint) { openTask = t } }
                        }
                    }
                } else {
                    ForEach(visible) { t in TaskRow(task: t, tint: tint, onTint: onTint) { openTask = t } }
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

            HStack(spacing: 14) {
                Image(systemName: "plus").foregroundStyle(Color.mute).frame(width: 26)
                TextField(projectFilter.flatMap { id in modeProjects.first { $0.id == id }?.name }.map { "Task for \($0)" } ?? "Task for \(m?.name ?? "this mode")",
                          text: $newTask)
                    .focused($addFocused)
                    .submitLabel(.done)
                    .onSubmit(addTask)
            }
            .padding(.vertical, 16)

            Button { showTime = true } label: {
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

    private func addTask() {
        let t = CaptureParser.clean(newTask)
        guard !t.isEmpty, let m = current else { return }
        ctx.insert(TaskItem(modeID: m.id, projectID: projectFilter, title: t))
        try? ctx.save()
        newTask = ""
        addFocused = true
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
        showWrap = true
    }

    /// Coming back to the app: if the Still working? question went unanswered, stop at the last tap. Then count this as a tap.
    private func checkStill() {
        if let at = Clock.autoStopIfIgnored(ctx) {
            app.refresh()
            app.show("Stopped at \(at.formatted(date: .omitted, time: .shortened)), your last tap")
        }
        Clock.touch()
    }

    /// Opening the app, in the order things happened: an event that ended, a clock left running, then anything due now.
    private func catchUp() {
        if let msg = CalendarSwitch.settle(ctx) { app.refresh(); app.show(msg) }
        checkStill()
        runAuto()
    }

    private func runAuto() {
        Store.tidySeeds(ctx)
        Store.resetRoutines(ctx)
        if let msg = CalendarSwitch.check(ctx) { app.refresh(); app.show(msg) }
        if let m = Clock.autoCheck(ctx) { app.refresh(); app.show("Auto-switched to \(m.name)") }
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

/// One task: tap the circle to tick it, tap the text to edit, the chevron (or a long-press) to open it.
struct TaskRow: View {
    @Bindable var task: TaskItem
    let tint: Color
    let onTint: Color
    let open: () -> Void
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Environment(AppModel.self) private var app
    /// How far the row is pulled to the right, and whether letting go would start the clock.
    @State private var pull: CGFloat = 0
    private var armed: Bool { pull >= 72 }

    /// Doing this now: the clock starts (or moves) here, counting toward the task's project.
    private func startHere() {
        Clock.count(task.projectID, in: task.modeID, ctx)
        app.viewID = nil
        app.refresh()
        let project = task.projectID.flatMap { id in Store.projects(ctx).first { $0.id == id }?.name }
        app.show("Clock on \(project ?? modes.first { $0.id == task.modeID }?.name ?? "it")")
    }

    var body: some View {
        row
            .background(Color.paper)
            .offset(x: pull)
            .background(alignment: .leading) {
                if pull > 0 {
                    Image(systemName: "play.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(armed ? onTint : Color.mute)
                        .frame(width: 40, height: 40)
                        .background(armed ? tint : Color.card, in: RoughCircle())
                        .scaleEffect(armed ? 1 : 0.8)
                        .opacity(min(pull / 40, 1))
                        .animation(.spring(response: 0.25, dampingFraction: 0.6), value: armed)
                        .accessibilityHidden(true)
                }
            }
            // Pull a task to the right to start the clock on it.
            .simultaneousGesture(task.done ? nil : DragGesture(minimumDistance: 24)
                .onChanged { v in
                    guard v.translation.width > 0, v.translation.width > abs(v.translation.height) * 1.5 || pull > 0 else { return }
                    let x = v.translation.width - 24
                    pull = max(0, x < 90 ? x : 90 + (x - 90) * 0.2)
                }
                .onEnded { _ in
                    if armed { startHere() }
                    withAnimation(.snappy) { pull = 0 }
                })
            .sensoryFeedback(.impact(weight: .medium), trigger: armed) { _, now in now }
            .accessibilityAction(named: "Start the clock on this") { startHere() }
    }

    private var row: some View {
        HStack(spacing: 14) {
            TaskCircle(task: task, tint: tint, onTint: onTint)

            VStack(alignment: .leading, spacing: 3) {
                TextField("Task", text: $task.title, axis: .vertical)
                    .strikethrough(task.done)
                    .foregroundStyle(task.done ? Color.mute : Color.ink)
                    .onSubmit { try? ctx.save() }
                if let sub = subline {
                    HStack(spacing: 4) {
                        if task.isFocus() { Image(systemName: "sun.max.fill").font(.system(size: 10, weight: .semibold)) }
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
            if Shots.pull && task.title == "Send the invoice to Rooms" { pull = 84 }
        }
        #endif
        .contextMenu {
            if !task.done {
                Button { startHere() } label: { Label("Start the clock on this", systemImage: "play") }
            }
            Button(action: open) {
                Label(task.hasDetail ? "Open" : "Add steps or a note", systemImage: "list.bullet")
            }
            Menu("Move to") {
                ForEach(modes.filter { $0.id != task.modeID }) { m in
                    Button(m.name) { task.modeID = m.id; task.projectID = nil; try? ctx.save() }
                }
            }
            Button(role: .destructive) { ctx.delete(task); try? ctx.save() } label: { Label("Delete", systemImage: "trash") }
        }
    }

    /// "Every day · 3 of 4 steps", "from yesterday", "open 4 days", or nothing.
    private var subline: String? {
        var parts: [String] = []
        if task.isFocus() { parts.append("Today") }
        if task.repeats { parts.append(Weekday.label(task.repeatSet)) }
        let p = task.progress()
        if p.1 > 0 { parts.append(task.done ? "\(p.1) steps" : "\(p.0) of \(p.1) steps") }
        switch task.daysOpen() {
        case 0: break
        case 1: parts.append("from yesterday")
        case let d: parts.append("open \(d) days")
        }
        if parts.isEmpty && !task.note.isEmpty { parts.append("Note") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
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
