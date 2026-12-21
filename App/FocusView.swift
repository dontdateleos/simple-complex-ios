import SwiftUI
import Combine
import SwiftData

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
    @FocusState private var addFocused: Bool

    private let autoTimer = Timer.publish(every: 30, on: .main, in: .common).autoconnect()

    private var current: Mode? { modes.first { $0.id == app.activeID } ?? modes.first }

    var body: some View {
        let hex = current?.colorHex ?? "#2626D1"
        ZStack(alignment: .bottom) {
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
                    Color(hex: hex)
                    Color.paper
                }
                .ignoresSafeArea()
            }
            .animation(.easeInOut(duration: 0.4), value: hex)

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
        .onAppear {
            #if DEBUG
            if let screen = Shots.screen {
                Shots.seed(ctx)
                app.refresh()
                showTime = screen == "time"
                showCapture = screen == "capture"
                showModes = screen == "modes"
                return
            }
            #endif
            Store.seedIfNeeded(ctx)
            runAuto()
            app.refresh()
            Task { await GrokLink.shared.refresh() }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { app.refresh(); runAuto(); Task { await GrokLink.shared.refresh() } }
            if phase == .background { Task { await GrokLink.shared.push() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: ModelContext.didSave)) { _ in GrokLink.shared.changed() }
        .onReceive(autoTimer) { _ in runAuto() }
        .onOpenURL { handle($0) }
        .onChange(of: app.activeID) { _, _ in projectFilter = nil }
    }

    // MARK: Top

    @ViewBuilder
    private func top(hex: String) -> some View {
        let on = Palette.on(hex)
        TimelineView(.periodic(from: .now, by: 1)) { tl in
            let totals = Clock.totals(on: tl.date, ctx)
            let running = app.runningSince != nil
            let elapsed = app.runningSince.map { tl.date.timeIntervalSince($0) } ?? 0
            let block = TimeInterval(app.block * 60)

            ZStack(alignment: .topLeading) {
                BlobView(color: Palette.tint(hex), fast: running)
                    .frame(width: 440, height: 440)
                    .offset(x: 170, y: -70)
                    .allowsHitTesting(false)

                VStack(alignment: .leading, spacing: 0) {
                    header(totals: totals, now: tl.date)

                    Spacer(minLength: 36)

                    Text(current?.name ?? "")
                        .font(.system(size: 92, weight: .heavy))
                        .tracking(-4.5)
                        .lineLimit(1)
                        .minimumScaleFactor(0.45)
                        .contentTransition(.opacity)

                    timerRow(running: running, elapsed: elapsed, block: block, on: on)
                        .padding(.top, 10)

                    progressBar(value: running ? elapsed / block : (current.map { (totals[$0.id] ?? 0) / Clock.goal(for: $0) } ?? 0), on: on)
                        .padding(.top, 12)

                    dots(totals: totals, on: on)
                        .padding(.top, 22)
                }
                .padding(.horizontal, 24)
                .padding(.top, 6)
                .padding(.bottom, 54)
            }
            .frame(minHeight: 440, alignment: .top)
        }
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
        let all = totals.values.reduce(0, +)
        return HStack {
            Text(now.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated)) + (all >= 60 ? " · \(fmt(all)) tracked" : ""))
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

    private func timerRow(running: Bool, elapsed: TimeInterval, block: TimeInterval, on: Color) -> some View {
        HStack(spacing: 8) {
            Text(clockText(elapsed))
                .font(.system(size: 46, weight: .semibold))
                .monospacedDigit()
                .tracking(-1.2)
            Spacer()
            Menu {
                ForEach([25, 45, 60, 90, 120], id: \.self) { m in
                    Button(m == 120 ? "2h" : "\(m)m") { Clock.blockMinutes = m; app.refresh() }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(running && elapsed > block ? "+\(fmt(elapsed - block)) over" : "of").opacity(0.85)
                    Text(app.block == 120 ? "2h" : "\(app.block)m").fontWeight(.semibold)
                    Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold))
                }
                .font(.subheadline)
                .padding(.horizontal, 14)
                .frame(height: 40)
                .background(on.opacity(0.15), in: Capsule())
            }
            .accessibilityLabel("Focus block length")
            Button { toggle() } label: {
                Image(systemName: running ? "pause.fill" : "play")
                    .font(.system(size: 16, weight: .semibold))
                    .frame(width: 40, height: 40)
                    .background(on.opacity(0.15), in: Circle())
            }
            .accessibilityLabel(running ? "Pause the clock" : "Start the clock")
            .sensoryFeedback(.impact(weight: .medium), trigger: running)
        }
    }

    private func progressBar(value: Double, on: Color) -> some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(on.opacity(0.22))
                Capsule().fill(on).frame(width: g.size.width * min(max(value, 0), 1))
            }
        }
        .frame(height: 6)
        .animation(.easeOut(duration: 0.6), value: value)
    }

    private func dots(totals: [UUID: TimeInterval], on: Color) -> some View {
        HStack(alignment: .top) {
            ForEach(Array(modes.enumerated()), id: \.element.id) { i, m in
                let active = m.id == current?.id
                let p = min((totals[m.id] ?? 0) / Clock.goal(for: m), 1)
                Button { select(m) } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            Circle().stroke(on.opacity(0.25), lineWidth: 2.5)
                            Circle().trim(from: 0, to: p)
                                .stroke(on, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                            Circle().fill(Color(hex: m.colorHex))
                                .overlay(Circle().stroke(on.opacity(active ? 1 : 0.4), lineWidth: active ? 2.5 : 2))
                                .padding(8)
                                .scaleEffect(active ? 1.08 : 1)
                        }
                        .frame(width: 50, height: 50)
                        Text(m.name)
                            .font(.caption)
                            .fontWeight(active ? .semibold : .regular)
                            .opacity(active ? 1 : 0.78)
                            .lineLimit(1)
                    }
                    .frame(minWidth: 52)
                }
                .buttonStyle(.plain)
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
        let inView = tasks.filter { $0.modeID == m?.id && (projectFilter == nil || $0.projectID == projectFilter) }
        let visible = inView.filter { !$0.done || ($0.doneAt ?? .distantPast) >= today }
            .sorted { ($0.done ? 1 : 0, $0.createdAt) < ($1.done ? 1 : 0, $1.createdAt) }
        let cleared = inView.filter { $0.done && ($0.doneAt ?? .distantPast) >= today }.count
        let open = inView.filter { !$0.done }.count
        let goal = modeProjects.first { $0.id == projectFilter }?.goal ?? ""
        let tint = Color(hex: m?.colorHex ?? "#2626D1")
        let onTint = Palette.on(m?.colorHex ?? "#2626D1")

        return VStack(alignment: .leading, spacing: 0) {
            Button { showTime = true } label: {
                Capsule().fill(Color.line).frame(width: 40, height: 5)
                    .frame(maxWidth: .infinity).padding(.vertical, 10)
            }
            .accessibilityLabel("Open time and history")

            RecapBanner { showTime = true }

            SuggestionCards()

            HStack(spacing: 8) {
                if !modeProjects.isEmpty {
                    ScrollView(.horizontal) {
                        HStack(spacing: 8) {
                            chip("All", selected: projectFilter == nil) { projectFilter = nil }
                            ForEach(modeProjects) { p in chip(p.name, selected: projectFilter == p.id) { projectFilter = p.id } }
                        }
                    }
                    .scrollIndicators(.hidden)
                } else {
                    Spacer()
                }
                if open + cleared > 0 {
                    Text("\(cleared) of \(open + cleared)").font(.subheadline).foregroundStyle(Color.mute).fixedSize()
                }
            }
            .padding(.top, 4)

            if !goal.isEmpty {
                Text(goal).font(.footnote).foregroundStyle(Color.mute).padding(.top, 12)
            }

            LazyVStack(spacing: 0) {
                ForEach(visible) { t in
                    TaskRow(task: t, tint: tint, onTint: onTint,
                            tag: projectFilter == nil ? modeProjects.first { $0.id == t.projectID }?.name : nil)
                }
                if visible.isEmpty {
                    Text(m?.isRest == true ? "Nothing to do. That is the point." : "All clear.")
                        .foregroundStyle(Color.mute)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 22)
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

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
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

    private func select(_ m: Mode) { Clock.select(m.id, ctx); app.refresh() }
    private func toggle() { if app.activeID == nil, let m = current { Clock.activeModeID = m.id }; Clock.toggle(ctx); app.refresh() }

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

    private func runAuto() {
        if let m = Clock.autoCheck(ctx) { app.refresh(); app.show("Auto-switched to \(m.name)") }
    }

    /// simplecomplex://mode/build switches to that mode and starts the clock.
    private func handle(_ url: URL) {
        guard url.host == "mode", let name = url.pathComponents.dropFirst().first?.lowercased(),
              let m = modes.first(where: { $0.name.lowercased() == name }) else { return }
        Clock.start(m.id, ctx)
        app.refresh()
    }
}

/// One task: tap the circle to tick it, tap the text to edit, long-press for more.
struct TaskRow: View {
    @Bindable var task: TaskItem
    let tint: Color
    let onTint: Color
    let tag: String?
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Mode.order) private var modes: [Mode]

    var body: some View {
        HStack(spacing: 14) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) {
                    task.done.toggle()
                    task.doneAt = task.done ? .now : nil
                    try? ctx.save()
                }
            } label: {
                ZStack {
                    Circle().fill(task.done ? tint : .clear)
                    Circle().strokeBorder(task.done ? tint : Color.mute, lineWidth: 2)
                    if task.done {
                        Image(systemName: "checkmark").font(.system(size: 12, weight: .bold)).foregroundStyle(onTint)
                    }
                }
                .frame(width: 26, height: 26)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(task.done ? "Mark not done" : "Mark done")
            .sensoryFeedback(.success, trigger: task.done) { _, new in new }

            TextField("Task", text: $task.title, axis: .vertical)
                .strikethrough(task.done)
                .foregroundStyle(task.done ? Color.mute : Color.ink)
                .onSubmit { try? ctx.save() }

            if let tag {
                Text(tag).font(.caption).foregroundStyle(Color.mute)
                    .padding(.horizontal, 8).padding(.vertical, 2)
                    .overlay(Capsule().stroke(Color.line))
            }
        }
        .padding(.vertical, 14)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
        .contentShape(Rectangle())
        .contextMenu {
            Menu("Move to") {
                ForEach(modes.filter { $0.id != task.modeID }) { m in
                    Button(m.name) { task.modeID = m.id; task.projectID = nil; try? ctx.save() }
                }
            }
            Button(role: .destructive) { ctx.delete(task); try? ctx.save() } label: { Label("Delete", systemImage: "trash") }
        }
    }
}
