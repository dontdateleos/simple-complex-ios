import SwiftUI
import SwiftData

/// Edit modes: name, colour, projects, daily target, auto-switch times, and how to link a Focus.
struct ModesSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @Environment(AppModel.self) private var app
    @State private var confirmDelete: Mode?
    @State private var cloud = CloudStatus.shared
    @State private var path = NavigationPath()

    var body: some View {
        NavigationStack(path: $path) {
            ScrollViewReader { scroll in
            List {
                Section {
                    Text("Each mode gets its own colour, task list and projects. Tap a dot to look at one. Press play to move the clock there.")
                        .font(.subheadline).foregroundStyle(Color.mute)
                }
                ForEach(modes) { m in
                    ModeEditor(mode: m, isFirst: m.id == modes.first?.id, isLast: m.id == modes.last?.id,
                               move: { move(m, by: $0) }, delete: { confirmDelete = m })
                }
                Section {
                    Button { addMode() } label: { Label("Add mode", systemImage: "plus") }
                }
                Section {
                    NavigationLink { GrokPage() } label: { Label("Grok", systemImage: "sparkles") }
                } footer: {
                    Text("Let Grok read your tasks and time and suggest what's next.")
                }
                Section {
                    NavigationLink { PlacesPage() } label: { Label("Places", systemImage: "mappin.and.ellipse") }
                } footer: {
                    Text("Arrive somewhere, switch mode. Leave, and the clock stops.")
                }
                NoticesOff()
                CalendarSection()
                BlockNudgeSection()
                DayWrapSection()
                Section {
                    Label(cloud.label, systemImage: cloud.symbol)
                } footer: {
                    Text((cloud.signedIn ? cloud.problem.map { $0 + " " } ?? "" : "") + "Modes, tasks, habits and your time history are kept in your private iCloud, so a new phone picks them up.")
                }
                Section("Follow your iPhone Focus") {
                    Text("Settings → Focus → pick a Focus (e.g. Work) → Focus Filters → Add Filter → Dot Points → choose the mode. When that Focus turns on, by schedule, location or by hand, the app switches and starts the clock.")
                        .font(.subheadline)
                    Text("To do it the other way round, make a shortcut that runs Set Focus and then this app's Start Mode action. Ask Siri for it, or put it on your Action button.")
                        .font(.subheadline).foregroundStyle(Color.mute)
                }
                Section {
                    Link(destination: URL(string: "https://thinkswim.com.au/dotpoints-support.html")!) { Label("Support", systemImage: "questionmark.circle") }
                    Link(destination: URL(string: "https://thinkswim.com.au/dotpoints-privacy.html")!) { Label("Privacy", systemImage: "hand.raised") }
                }
                .tint(Color.ink)
                StudioSignOff()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .id("signoff")
            }
            .onAppear {
                #if DEBUG
                if Shots.screen == "grok" { path.append("grok") }
                #endif
                // Screenshots only: open at the bottom.
                if ProcessInfo.processInfo.arguments.contains("-shotSignOff") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { scroll.scrollTo("signoff", anchor: .bottom) }
                }
            }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Modes")
            #if DEBUG
            .navigationDestination(for: String.self) { _ in GrokPage() }
            #endif
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { try? ctx.save(); dismiss() } } }
            .confirmationDialog("Delete \(confirmDelete?.name ?? "mode")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
                Button("Delete mode and its tasks", role: .destructive) { if let m = confirmDelete { delete(m) } }
            } message: {
                Text("Its open tasks go too. Past time keeps its name and colour in your history.")
            }
        }
        .overlay(alignment: .bottom) { ToastBar() }
    }

    private func move(_ m: Mode, by d: Int) {
        var list = modes
        guard let i = list.firstIndex(where: { $0.id == m.id }), (0..<list.count).contains(i + d) else { return }
        list.swapAt(i, i + d)
        for (n, x) in list.enumerated() { x.order = n }
        try? ctx.save()
    }

    private func addMode() {
        let used = Set(modes.map { $0.colorHex.uppercased() })
        let hex = Palette.swatches.first { !used.contains($0.uppercased()) } ?? Palette.swatches[4]
        ctx.insert(Mode(name: "New mode", colorHex: hex, order: (modes.map(\.order).max() ?? -1) + 1))
        try? ctx.save()
    }

    private func delete(_ m: Mode) { Store.removeMode(m, ctx, app) }
}

private struct ModeEditor: View {
    @Bindable var mode: Mode
    let isFirst: Bool
    let isLast: Bool
    let move: (Int) -> Void
    let delete: () -> Void
    @State private var showColours = false
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Project.order) private var allProjects: [Project]

    private var projects: [Project] { allProjects.filter { $0.modeID == mode.id } }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                // One dot; tap it for the swatches.
                Button { withAnimation(.snappy) { showColours.toggle() } } label: {
                    RoughCircle().fill(Color(hex: mode.colorHex)).frame(width: 26, height: 26)
                        .overlay(RoughCircle().stroke(Color.ink.opacity(showColours ? 1 : 0.15), lineWidth: showColours ? 2.5 : 1).padding(-3))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Colour")
                .accessibilityValue(Palette.name(mode.colorHex))
                .accessibilityHint(showColours ? "Hides the colours" : "Shows the colours")
                TextField("Name", text: $mode.name).font(.title3.weight(.bold))
                Button { move(-1) } label: { Image(systemName: "arrow.up") }.disabled(isFirst).buttonStyle(.borderless)
                Button { move(1) } label: { Image(systemName: "arrow.down") }.disabled(isLast).buttonStyle(.borderless)
            }

            if showColours {
            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 12) {
                    ForEach(Palette.swatches, id: \.self) { hex in
                        Button { mode.colorHex = hex; Clock.changed(ctx); withAnimation(.snappy) { showColours = false } } label: {
                            RoughCircle().fill(Color(hex: hex)).frame(width: 30, height: 30)
                                .overlay(RoughCircle().stroke(Color.ink, lineWidth: hex.uppercased() == mode.colorHex.uppercased() ? 3 : 0).padding(-3))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(Palette.name(hex))
                        .accessibilityAddTraits(hex.uppercased() == mode.colorHex.uppercased() ? .isSelected : [])
                    }
            }
            .padding(.vertical, 6)
            }

            ForEach(projects) { p in ProjectRow(project: p) }
            Button {
                ctx.insert(Project(modeID: mode.id, name: "New project", order: (projects.map(\.order).max() ?? -1) + 1))
                try? ctx.save()
            } label: { Label("Project", systemImage: "plus").foregroundStyle(accent) }

            Picker("Daily target", selection: $mode.targetMinutes) {
                Text("None").tag(0)
                ForEach([30, 60, 90, 120, 180, 240, 360, 480], id: \.self) { Text("\(fmt(TimeInterval($0 * 60))) a day").tag($0) }
            }

            ForEach(mode.rules) { rule in
                HStack {
                    DatePicker("Switch at", selection: timeBinding(rule), displayedComponents: .hourAndMinute)
                    Picker("", selection: daysBinding(rule)) {
                        ForEach(AutoRule.Days.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    Button(role: .destructive) { mode.rules = mode.rules.filter { $0.id != rule.id } } label: { Image(systemName: "minus.circle") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Remove time")
                }
            }
            Button {
                var r = mode.rules
                r.append(AutoRule(hour: 9, minute: 0, days: .weekdays))
                mode.rules = r
                try? ctx.save()
                Clock.markPastFired(ctx)
                Task { await Nudges.requestPermission() }
            } label: { Label("Auto-switch time", systemImage: "clock").foregroundStyle(accent) }

            Toggle("Counts as time off", isOn: Binding(get: { mode.isRest }, set: { mode.isRest = $0; try? ctx.save(); Clock.changed(ctx) }))

            #if QUIET_APPS
            QuietAppsRow(mode: mode.id)
            #endif

            Button("Delete mode", role: .destructive, action: delete)
                .disabled(isFirst && isLast)
        } header: {
            Text(mode.name)
        } footer: {
            let lines = [mode.targetMinutes == 0 ? "With no target, the ring fills to your focus block." : nil,
                         mode.rules.isEmpty ? nil : "At its time, a notification offers the switch. With the app open, it switches by itself."].compactMap { $0 }
            if !lines.isEmpty { Text(lines.joined(separator: " ")) }
        }
        // Off by its name: say so for good, so a new name doesn't turn it into work.
        .onAppear { if mode.isRest && !mode.symbol.contains("mode.rest") { mode.isRest = true } }
        // The mode's own colour for its buttons (ink for pale ones), never system blue.
        .tint(accent)
    }

    // Form rows ignore the Section tint for plain buttons, so labels use this directly.
    // In dark mode a dark colour (Work's grey, Build's blue) is lifted toward white, or it disappears on the dark rows.
    private var accent: Color {
        Palette.isLight(mode.colorHex) ? Color.ink : Palette.dot(mode.colorHex)
    }

    /// Found by its id each time: another phone, or Grok, can change the list while this is open.
    private func timeBinding(_ rule: AutoRule) -> Binding<Date> {
        Binding {
            let r = mode.rules.first { $0.id == rule.id } ?? rule
            return Calendar.current.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: .now) ?? .now
        } set: { d in
            var rules = mode.rules
            guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            rules[i].hour = c.hour ?? 9; rules[i].minute = c.minute ?? 0
            mode.rules = rules
            try? ctx.save()
            Clock.markPastFired(ctx)
        }
    }

    private func daysBinding(_ rule: AutoRule) -> Binding<AutoRule.Days> {
        Binding { (mode.rules.first { $0.id == rule.id } ?? rule).days } set: { v in
            var rules = mode.rules
            guard let i = rules.firstIndex(where: { $0.id == rule.id }) else { return }
            rules[i].days = v
            mode.rules = rules
            try? ctx.save()
            Clock.markPastFired(ctx)
        }
    }
}

private struct ProjectRow: View {
    @Bindable var project: Project
    @Environment(\.modelContext) private var ctx
    @State private var confirm = false

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Project", text: $project.name)
            TextField("Goal (optional)", text: $project.goal).font(.subheadline).foregroundStyle(Color.mute)
        }
        // It can't be taken back, so it asks, and a long swipe alone doesn't do it.
        .swipeActions(allowsFullSwipe: false) {
            Button("Delete") { confirm = true }.tint(.red)
        }
        .confirmationDialog("Delete \(project.name)?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Delete project", role: .destructive) {
                let id = project.id
                // Tasks in this project stay in the mode, just without a project.
                if let ts = try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.projectID == id })) {
                    ts.forEach { $0.projectID = nil }
                }
                Clock.forget(project: id, ctx)
                ctx.delete(project)
                try? ctx.save()
                Clock.changed(ctx)
            }
        } message: {
            let t = Clock.projectTotal(project.id, ever: true, ctx)
            Text((t >= 60 ? "Its \(fmt(t)) stays in the mode, but no longer counts as \(project.name). " : "") + "Its tasks stay in the mode.")
        }
    }
}

/// Notifications refused: say so once, where the things that need them are, with the way to turn them on.
private struct NoticesOff: View {
    @State private var off = false

    var body: some View {
        Group {
            if off {
                Section {
                    SettingsLine(text: "Notifications are off, so set times, events, blocks and the day wrap can't reach you.",
                                 url: UIApplication.openNotificationSettingsURLString)
                }
            }
        }
        .task { await check() }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in Task { await check() } }
    }

    private func check() async { off = await Nudges.center.notificationSettings().authorizationStatus == .denied }
}

/// Something the phone's settings have turned off, and a link to them.
struct SettingsLine: View {
    let text: String
    var url = UIApplication.openSettingsURLString

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(text).font(.subheadline).foregroundStyle(Color.mute)
            if let u = URL(string: url) {
                Link("Open Settings", destination: u).font(.subheadline.weight(.semibold)).foregroundStyle(Color.ink).frame(minHeight: 32)
            }
        }
    }
}

/// The end-of-block notification: keep going, or switch to what you usually do next.
private struct BlockNudgeSection: View {
    @Environment(\.modelContext) private var ctx
    @State private var on = Nudges.blockNudge
    @State private var still = Clock.askStill

    var body: some View {
        Section {
            Toggle("Nudge when a block ends", isOn: $on)
                .onChange(of: on) { _, v in
                    Nudges.blockNudge = v
                    if v { Task { await Nudges.requestPermission(); Nudges.reschedule(ctx) } }
                }
            Toggle("Ask if I'm still working", isOn: $still)
                .onChange(of: still) { _, v in
                    Clock.askStill = v
                    Clock.changed(ctx)
                    Nudges.reschedule(ctx)
                }
        } footer: {
            Text("When your focus block runs out, a notification offers Keep going, or a switch to the mode you usually do around then. If the clock runs three blocks without a tap, it asks if you're still there; no answer and it stops at your last tap.")
        }
    }
}
