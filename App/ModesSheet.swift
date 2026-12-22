import SwiftUI
import SwiftData

/// Edit modes: name, colour, projects, daily target, auto-switch times, and how to link a Focus.
struct ModesSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Mode.order) private var modes: [Mode]
    @State private var confirmDelete: Mode?

    var body: some View {
        NavigationStack {
            ScrollViewReader { scroll in
            List {
                Section {
                    Text("Each mode gets its own colour, task list and projects. Switching mode moves the clock with you.")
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
                CalendarSection()
                BlockNudgeSection()
                DayWrapSection()
                Section {
                    Label(FileManager.default.ubiquityIdentityToken == nil ? "Sign in to iCloud to back up" : "Backed up to iCloud",
                          systemImage: FileManager.default.ubiquityIdentityToken == nil ? "icloud.slash" : "checkmark.icloud")
                } footer: {
                    Text("Modes, tasks, habits and your time history are kept in your private iCloud, so a new phone picks them up.")
                }
                Section("Follow your iPhone Focus") {
                    Text("Settings → Focus → pick a Focus (e.g. Work) → Focus Filters → Add Filter → simple complex → choose the mode. When that Focus turns on, by schedule, location or by hand, the app switches and starts the clock.")
                        .font(.subheadline)
                    Text("To do it the other way round, make a shortcut that runs Set Focus and then this app's Start Mode action. Ask Siri for it, or put it on your Action button.")
                        .font(.subheadline).foregroundStyle(Color.mute)
                }
                StudioSignOff()
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                    .id("signoff")
            }
            .onAppear {
                // Screenshots only: open at the bottom.
                if ProcessInfo.processInfo.arguments.contains("-shotSignOff") {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { scroll.scrollTo("signoff", anchor: .bottom) }
                }
            }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Modes")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { try? ctx.save(); dismiss() } } }
            .confirmationDialog("Delete \(confirmDelete?.name ?? "mode")?", isPresented: Binding(get: { confirmDelete != nil }, set: { if !$0 { confirmDelete = nil } }), titleVisibility: .visible) {
                Button("Delete mode and its tasks", role: .destructive) { if let m = confirmDelete { delete(m) } }
            } message: {
                Text("Past time stays in your history.")
            }
        }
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

    private func delete(_ m: Mode) { Store.deleteMode(m, ctx) }
}

private struct ModeEditor: View {
    @Bindable var mode: Mode
    let isFirst: Bool
    let isLast: Bool
    let move: (Int) -> Void
    let delete: () -> Void
    @State private var showColours = false
    @State private var showSymbols = false
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Project.order) private var allProjects: [Project]

    private var projects: [Project] { allProjects.filter { $0.modeID == mode.id } }

    /// A symbol on the mode's colour (a small blob for none), ringed when picked.
    private func symbolTile(_ name: String?, selected: Bool, size: CGFloat) -> some View {
        let fg = Palette.on(mode.colorHex)
        return ZStack {
            RoundedRectangle(cornerRadius: size * 0.28).fill(Color(hex: mode.colorHex))
            if let name { SymbolShape(name: name).fill(fg).padding(size * 0.2) }
            else { RoughCircle().fill(fg.opacity(0.85)).padding(size * 0.3) }
        }
        .frame(width: size, height: size)
        .overlay(RoundedRectangle(cornerRadius: size * 0.28 + 3).stroke(Color.ink, lineWidth: selected ? 2.5 : 0).padding(-3))
    }

    var body: some View {
        Section {
            HStack(spacing: 10) {
                // One dot; tap it for the swatches.
                Button { withAnimation(.snappy) { showColours.toggle(); showSymbols = false } } label: {
                    RoughCircle().fill(Color(hex: mode.colorHex)).frame(width: 26, height: 26)
                        .overlay(RoughCircle().stroke(Color.ink.opacity(showColours ? 1 : 0.15), lineWidth: showColours ? 2.5 : 1).padding(-3))
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Colour")
                .accessibilityHint(showColours ? "Hides the colours" : "Shows the colours")
                // One symbol; tap it for the rest.
                Button { withAnimation(.snappy) { showSymbols.toggle(); showColours = false } } label: {
                    symbolTile(mode.shownSymbol, selected: showSymbols, size: 34)
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Symbol: \(mode.shownSymbol.map(Symbols.label) ?? "none")")
                .accessibilityHint(showSymbols ? "Hides the symbols" : "Shows the symbols")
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
                        .accessibilityLabel("Colour \(hex)")
                    }
            }
            .padding(.vertical, 6)
            }

            if showSymbols {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 0), count: 6), spacing: 10) {
                    ForEach(Symbols.names + ["none"], id: \.self) { name in
                        let on = (mode.shownSymbol ?? "none") == name
                        Button {
                            mode.symbol = name
                            try? ctx.save()
                            Clock.changed(ctx)
                            withAnimation(.snappy) { showSymbols = false }
                        } label: { symbolTile(name == "none" ? nil : name, selected: on, size: 44) }
                        .buttonStyle(.plain)
                        .accessibilityLabel(name == "none" ? "No symbol, just the blob" : Symbols.label(name))
                        .accessibilityAddTraits(on ? .isSelected : [])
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

            ForEach(Array(mode.rules.enumerated()), id: \.element.id) { i, rule in
                HStack {
                    DatePicker("Switch at", selection: timeBinding(i), displayedComponents: .hourAndMinute)
                    Picker("", selection: daysBinding(i)) {
                        ForEach(AutoRule.Days.allCases) { Text($0.label).tag($0) }
                    }
                    .labelsHidden()
                    Button(role: .destructive) { var r = mode.rules; r.remove(at: i); mode.rules = r } label: { Image(systemName: "minus.circle") }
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
            } label: { Label("Auto-switch time", systemImage: "clock").foregroundStyle(accent) }

            Button("Delete mode", role: .destructive, action: delete)
        } header: {
            Text(mode.name)
        } footer: {
            if mode.targetMinutes == 0 { Text("With no target, the ring fills to your focus block.") }
        }
        // The mode's own colour for its buttons (ink for pale ones), never system blue.
        .tint(accent)
    }

    // Form rows ignore the Section tint for plain buttons, so labels use this directly.
    private var accent: Color { Palette.isLight(mode.colorHex) ? Color.ink : Color(hex: mode.colorHex) }

    private func timeBinding(_ i: Int) -> Binding<Date> {
        Binding {
            let r = mode.rules[i]
            return Calendar.current.date(bySettingHour: r.hour, minute: r.minute, second: 0, of: .now) ?? .now
        } set: { d in
            var rules = mode.rules
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            rules[i].hour = c.hour ?? 9; rules[i].minute = c.minute ?? 0
            mode.rules = rules
            try? ctx.save()
            Clock.markPastFired(ctx)
        }
    }

    private func daysBinding(_ i: Int) -> Binding<AutoRule.Days> {
        Binding { mode.rules[i].days } set: { v in
            var rules = mode.rules; rules[i].days = v; mode.rules = rules
            try? ctx.save()
            Clock.markPastFired(ctx)
        }
    }
}

private struct ProjectRow: View {
    @Bindable var project: Project
    @Environment(\.modelContext) private var ctx

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Project", text: $project.name)
            TextField("Goal (optional)", text: $project.goal).font(.subheadline).foregroundStyle(Color.mute)
        }
        .swipeActions {
            Button("Delete", role: .destructive) {
                let id = project.id
                // Tasks in this project stay in the mode, just without a project.
                if let ts = try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.projectID == id })) {
                    ts.forEach { $0.projectID = nil }
                }
                ctx.delete(project)
                try? ctx.save()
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
