import SwiftUI
import SwiftData

/// A task opened: its steps, a note, and the days it comes back on.
struct TaskDetailSheet: View {
    @Bindable var task: TaskItem
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(filter: Mode.live, sort: \Mode.order) private var modes: [Mode]
    @Query(sort: \Project.order) private var projects: [Project]

    @Environment(AppModel.self) private var app
    @State private var deleting = false
    @State private var newStep = ""
    @State private var customDays = false
    @State private var pickingDay = false
    @FocusState private var stepFocused: Bool

    private var mode: Mode? { modes.first { $0.id == task.modeID } }
    private var tint: Color { Color(hex: mode?.colorHex ?? "#2626D1") }

    var body: some View {
        let p = task.progress()
        let n = p.0, of = p.1
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack {
                    Spacer()
                    Button("Done") { keepStep(); save(); dismiss() }
                        .font(.body)
                        .padding(.horizontal, 16).frame(minHeight: 40)
                        .background(Color.card, in: Capsule())
                        .buttonStyle(.plain)
                }

                HStack(alignment: .center, spacing: 14) {
                    // A counted habit has its big ring below; one ring is enough.
                    if !task.counted {
                        TaskCircle(task: task, tint: tint, onTint: Palette.on(mode?.colorHex ?? "#2626D1"), size: 30)
                    }
                    TextField("Task", text: $task.title, axis: .vertical)
                        .font(.title.weight(.heavy))
                        .tracking(-0.8)
                }

                chips

                if customDays || (task.repeats && !preset(task.repeatSet)) {
                    dayPicker(selection: Binding(get: { task.repeatSet }, set: {
                        // The last day stays on; "Once" in the menu is the way to stop repeating.
                        guard !$0.isEmpty else { return }
                        task.setRepeat($0); save()
                    }))
                }

                if pickingDay && !task.repeats && !task.done {
                    DatePicker("Day", selection: Binding(get: { TaskItem.day(task.focusDay) ?? .now }, set: {
                        task.focusDay = TaskItem.dayKey($0); save()
                        withAnimation(.snappy) { pickingDay = false }
                    }), in: Calendar.current.startOfDay(for: .now)..., displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .tint(Palette.isLight(mode?.colorHex ?? "#2626D1") ? Color.ink : Palette.dot(mode?.colorHex ?? "#2626D1"))
                }

                if task.counted { counter }
                if task.repeats { stats }

                if !task.counted {
                VStack(alignment: .leading, spacing: 0) {
                    Text("\(Text("Steps").fontWeight(.bold))\(Text(of > 0 ? " · \(n) of \(of)" : "").foregroundStyle(Color.mute))")
                        .font(.footnote)
                        .padding(.bottom, 4)
                    ForEach(task.steps) { step in stepRow(step) }
                    HStack(spacing: 14) {
                        Image(systemName: "plus").foregroundStyle(Color.mute).frame(width: 24)
                        TextField("Add a step", text: $newStep)
                            .focused($stepFocused)
                            .submitLabel(.next)
                            .onSubmit { if keepStep() { stepFocused = true } }
                    }
                    .padding(.vertical, 12)
                }
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("Note").font(.footnote.weight(.bold))
                    TextField("Anything to remember", text: $task.note, axis: .vertical)
                        .lineLimit(2...8)
                        .padding(12)
                        .background(Color.card, in: RoundedRectangle(cornerRadius: 14))
                }

                if !task.origin.isEmpty {
                    Label("Added by \(task.origin) · \(task.createdAt.formatted(.dateTime.month(.abbreviated).day()))", systemImage: "sparkle")
                        .font(.footnote)
                        .foregroundStyle(Color.mute)
                }

                Button(role: .destructive) { deleting = true; dismiss() } label: {
                    Text(task.isHabit ? "Delete habit" : "Delete task").frame(maxWidth: .infinity, minHeight: 44)
                }
            }
            .padding(.horizontal, 22)
            .padding(.top, 16)
            .padding(.bottom, 40)
        }
        .scrollDismissesKeyboard(.interactively)
        .foregroundStyle(Color.ink)
        .background(Color.paper)
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .onDisappear {
            guard deleting else { keepStep(); save(); return }
            // Once the sheet has gone, as it can't show a task that isn't there. A beat later again: a delete made
            // while the screen is still updating can leave the list underneath showing it.
            let copy = TaskCopy(task), ctx = ctx, app = app, task = task
            Task { @MainActor in
                try? await Task.sleep(for: .milliseconds(50))
                withAnimation(.snappy) { ctx.delete(task) }
                try? ctx.save()
                app.show(copy.isHabit ? "Habit deleted" : "Task deleted") { copy.bringBack(ctx) }
            }
        }
    }

    // MARK: Chips: repeat and mode

    private var chips: some View {
        FlowLayout(spacing: 8) {
            Menu {
                Button("Once") { task.setRepeat([]); task.isHabit = false; task.target = 0; customDays = false; save() }
                Button("Every day") { task.setRepeat(Set(1...7)); customDays = false; save() }
                Button("Weekdays") { task.setRepeat([2, 3, 4, 5, 6]); customDays = false; save() }
                Button("Weekends") { task.setRepeat([1, 7]); customDays = false; save() }
                Button("Choose days…") { customDays = true; if !task.repeats { task.setRepeat([Weekday.of(.now)]); save() } }
            } label: {
                chip(task.repeats ? Weekday.label(task.repeatSet) : "Once", systemImage: "arrow.clockwise")
            }
            Menu {
                Button { makeHabit(true) } label: {
                    if task.isHabit { Label("Every mode", systemImage: "checkmark") } else { Text("Every mode (a habit)") }
                }
                Divider()
                ForEach(modes) { m in
                    Button {
                        // A project belongs to its mode, so it only goes when the mode changes.
                        if m.id != task.modeID { task.modeID = m.id; task.projectID = nil }
                        makeHabit(false)
                    } label: {
                        if !task.isHabit && m.id == task.modeID { Label(m.name, systemImage: "checkmark") } else { Text(m.name) }
                    }
                }
            } label: {
                HStack(spacing: 6) {
                    if task.isHabit {
                        Image(systemName: "circle.grid.2x2")
                        Text("Every mode")
                    } else {
                        RoughCircle().fill(Palette.dot(mode?.colorHex ?? "#2626D1")).frame(width: 10, height: 10)
                            .overlay(RoughCircle().stroke(Color.mute.opacity(0.5), lineWidth: 1))
                        // On something that repeats, "Off only" pairs with "Every mode", and can't be read as a switch that's off.
                        Text(mode.map { task.repeats ? "\($0.name) only" : $0.name } ?? "Mode")
                    }
                }
                .modifier(ChipStyle())
            }
            if !task.isHabit { project }
            if !task.repeats && !task.done { day }
            if task.repeats {
                Menu {
                    Button("Once a day") { task.setTarget(0); save() }
                    ForEach([2, 3, 4, 5, 6, 8, 10, 12], id: \.self) { n in
                        Button("\(n) a day") { task.setTarget(n); save() }
                    }
                } label: {
                    Text(task.counted ? "\(task.target) a day" : "Once a day").modifier(ChipStyle())
                }
            }
        }
        .font(.subheadline)
    }

    /// The project it's in. Nothing to pick from, no chip.
    @ViewBuilder
    private var project: some View {
        let mine = projects.filter { $0.modeID == task.modeID }
        if !mine.isEmpty {
            let now = mine.first { $0.id == task.projectID }
            Menu {
                ForEach(mine) { p in
                    Button { task.projectID = p.id; save() } label: {
                        if p.id == now?.id { Label(p.name, systemImage: "checkmark") } else { Text(p.name) }
                    }
                }
                Divider()
                Button("No project") { task.projectID = nil; save() }
            } label: {
                chip(now?.name ?? "No project", systemImage: "folder")
            }
            .accessibilityLabel("Project: \(now?.name ?? "none")")
        }
    }

    /// The day it's planned for. It stays in the list either way; on its day it goes to the top.
    private var day: some View {
        let cal = Calendar.current
        return Menu {
            ForEach(0..<7, id: \.self) { n in
                let d = cal.date(byAdding: .day, value: n, to: .now)!
                Button(n == 0 ? "Today" : n == 1 ? "Tomorrow" : d.formatted(.dateTime.weekday(.wide))) { task.focusDay = TaskItem.dayKey(d); pickingDay = false; save() }
            }
            Button("Choose a date…") { withAnimation(.snappy) { pickingDay = true } }
            Divider()
            Button("No day") { task.focusDay = ""; pickingDay = false; save() }
        } label: {
            chip(task.isFocus() ? "Today" : task.plannedLabel() ?? "No day", systemImage: "calendar")
        }
        .accessibilityLabel("Day: \(task.isFocus() ? "Today" : task.plannedLabel() ?? "none")")
    }

    private func makeHabit(_ on: Bool) {
        task.isHabit = on
        // A habit comes back: default to every day.
        if on && !task.repeats { task.setRepeat(Set(1...7)) }
        save()
    }

    // MARK: Habit: counter and record

    private var counter: some View {
        let c = task.count()
        return HStack(spacing: 22) {
            ZStack {
                RoughCircle(seed: 5, line: 0).rotation(.degrees(-90)).stroke(Color.line, lineWidth: 8)
                RoughCircle(seed: 5, line: 0).trim(from: 0, to: min(Double(c) / Double(max(task.target, 1)), 1))
                    .stroke(Color.ink, style: StrokeStyle(lineWidth: 8, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                VStack(spacing: 0) {
                    Text("\(c)").font(.system(size: 40, weight: .heavy)).tracking(-1.5).monospacedDigit()
                        .contentTransition(.numericText())
                    Text("of \(task.target)").font(.footnote).foregroundStyle(Color.mute)
                }
            }
            .frame(width: 124, height: 124)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(c) of \(task.target) today")
            VStack(spacing: 10) {
                Button {
                    withAnimation(.snappy) { task.addCount(1); save() }
                } label: {
                    Text("+1").font(.title3.weight(.bold))
                        .frame(maxWidth: .infinity, minHeight: 56)
                        .foregroundStyle(Color.paper)
                        .background(Color.ink, in: Capsule())
                }
                .buttonStyle(.plain)
                .sensoryFeedback(.impact(weight: .light), trigger: c)
                .accessibilityLabel("Add one")
                Button("Undo last") { withAnimation(.snappy) { task.addCount(-1); save() } }
                    .font(.footnote)
                    .foregroundStyle(Color.mute)
                    .disabled(c == 0)
            }
        }
    }

    private var stats: some View {
        let r = task.record()
        let streak = task.streak()
        let cal = Calendar.current
        let today = cal.startOfDay(for: .now)
        // Four weeks, Monday first, ending this week.
        let back = (Weekday.order.firstIndex(of: Weekday.of(today)) ?? 0)
        let first = cal.date(byAdding: .day, value: -(21 + back), to: today)!
        let days = (0..<28).compactMap { cal.date(byAdding: .day, value: $0, to: first) }
        return VStack(alignment: .leading, spacing: 12) {
            Beside {
                statCard(streak == 1 ? "1 day" : "\(streak) days", "in a row")
                statCard("\(r.0) of \(r.1)", "days, last 4 weeks")
            }
            LazyVGrid(columns: Array(repeating: GridItem(.flexible()), count: 7), spacing: 10) {
                ForEach(Weekday.order, id: \.self) { d in
                    Text(String(Weekday.short[d - 1].prefix(1))).font(.caption2).foregroundStyle(Color.mute)
                }
                ForEach(days, id: \.self) { d in dayDot(d, today: today) }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Done \(r.0) of \(r.1) days in the last four weeks")
        }
    }

    @ViewBuilder
    private func dayDot(_ d: Date, today: Date) -> some View {
        let started = d >= task.routineStart
        if d > today || !started || !task.isDue(on: d) {
            RoughCircle().fill(Color.line).frame(width: 5, height: 5).frame(height: 22)
        } else if task.wasDone(on: d) {
            RoughCircle().fill(Color.ink).frame(width: 22, height: 22)
        } else if d == today {
            let p = task.progress()
            RoughCircle(seed: 9, line: 0).trim(from: 0, to: p.1 > 0 ? Double(p.0) / Double(p.1) : 0)
                .stroke(Color.ink, style: StrokeStyle(lineWidth: 2.4, lineCap: .round))
                .rotationEffect(.degrees(-90))
                .background(RoughCircle(seed: 9, line: 0).rotation(.degrees(-90)).stroke(Color.line, lineWidth: 2.4))
                .frame(width: 20, height: 20)
        } else {
            RoughCircle().stroke(Color.mute.opacity(0.45), lineWidth: 1.5).frame(width: 21, height: 21)
        }
    }

    private func statCard(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(.system(size: 24, weight: .heavy)).tracking(-0.8)
            Text(small).font(.footnote).foregroundStyle(Color.mute)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func chip(_ title: String, systemImage: String) -> some View {
        Label(title, systemImage: systemImage).modifier(ChipStyle())
    }

    private func preset(_ s: Set<Int>) -> Bool { s.count == 7 || s == [2, 3, 4, 5, 6] || s == [1, 7] }

    private func dayPicker(selection: Binding<Set<Int>>) -> some View {
        HStack(spacing: 6) {
            ForEach(Weekday.order, id: \.self) { d in
                let on = selection.wrappedValue.contains(d)
                Button {
                    var s = selection.wrappedValue
                    if on { s.remove(d) } else { s.insert(d) }
                    selection.wrappedValue = s
                } label: {
                    Text(String(Weekday.short[d - 1].prefix(2)))
                        .font(.footnote.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .foregroundStyle(on ? Color.paper : Color.ink)
                        .background(on ? Color.ink : Color.clear, in: Capsule())
                        .overlay(Capsule().stroke(on ? Color.clear : Color.line))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Weekday.short[d - 1] + (on ? ", on" : ", off"))
            }
        }
    }

    // MARK: Steps

    private func stepRow(_ step: TaskStep) -> some View {
        let today = step.days.isEmpty || step.days.contains(Weekday.of(.now))
        let ticked = task.isTicked(step)
        return HStack(spacing: 14) {
            Button {
                withAnimation(.easeOut(duration: 0.2)) { task.toggle(step); save() }
            } label: {
                ZStack {
                    RoughCircle().fill(ticked ? Color.ink : .clear)
                    RoughCircle().strokeBorder(ticked ? Color.ink : Color.mute, lineWidth: 2)
                    if ticked { Image(systemName: "checkmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Color.paper) }
                }
                .frame(width: 22, height: 22)
                .contentShape(Rectangle().inset(by: -9))
            }
            .buttonStyle(.plain)
            .disabled(!today)
            .accessibilityLabel(ticked ? "Untick \(step.title)" : "Tick \(step.title)")
            .sensoryFeedback(.selection, trigger: ticked)

            VStack(alignment: .leading, spacing: 2) {
                TextField("Step", text: stepTitle(step))
                    .strikethrough(ticked)
                    .foregroundStyle(ticked || !today ? Color.mute : Color.ink)
                if !step.days.isEmpty {
                    Text(Weekday.label(Set(step.days)) + (today ? " · today" : " · not today"))
                        .font(.caption)
                        .foregroundStyle(Color.mute)
                }
            }
            Spacer(minLength: 0)
            Menu {
                Button("Every time") { setDays(step, []) }
                Divider()
                ForEach(Weekday.order, id: \.self) { d in
                    Button {
                        var s = Set(step.days)
                        if s.contains(d) { s.remove(d) } else { s.insert(d) }
                        setDays(step, s.count == 7 ? [] : s.sorted())
                    } label: {
                        if step.days.contains(d) { Label(Weekday.short[d - 1], systemImage: "checkmark") } else { Text(Weekday.short[d - 1]) }
                    }
                }
                Divider()
                Button(role: .destructive) { removeStep(step) } label: { Label("Delete step", systemImage: "trash") }
            } label: {
                Image(systemName: "calendar")
                    .font(.footnote)
                    .foregroundStyle(Color.mute)
                    .frame(width: 36, height: 36)
            }
            .accessibilityLabel("Days for \(step.title)")
        }
        .padding(.vertical, 8)
        .overlay(alignment: .bottom) { Rectangle().fill(Color.line).frame(height: 1) }
    }

    private func stepTitle(_ step: TaskStep) -> Binding<String> {
        Binding(get: { step.title }, set: { v in
            var s = task.steps
            if let i = s.firstIndex(where: { $0.id == step.id }) { s[i].title = v; task.steps = s }
        })
    }

    private func setDays(_ step: TaskStep, _ days: [Int]) {
        var s = task.steps
        if let i = s.firstIndex(where: { $0.id == step.id }) { s[i].days = days; task.steps = s; save() }
    }

    private func removeStep(_ step: TaskStep) {
        task.steps = task.steps.filter { $0.id != step.id }
        save()
    }

    /// Adds what's typed in the step field, if anything. Closing the sheet does it too, so a step typed without Return isn't lost.
    @discardableResult
    private func keepStep() -> Bool {
        let t = newStep.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return false }
        task.steps = task.steps + [TaskStep(title: t)]
        // A finished task with a new step isn't finished any more.
        if task.done { task.setDone(false, steps: false) }
        newStep = ""
        save()
        return true
    }

    private func save() { try? ctx.save() }
}

struct ChipStyle: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(.horizontal, 12)
            .frame(minHeight: 36)
            .foregroundStyle(Color.ink)
            .overlay(Capsule().stroke(Color.line))
    }
}

/// A task's tick circle. With steps it fills as a ring until every step is done.
struct TaskCircle: View {
    @Bindable var task: TaskItem
    let tint: Color
    let onTint: Color
    var size: CGFloat = 26
    /// Called after a tick (not an untick) with the task as it was.
    var ticked: ((TaskCopy) -> Void)? = nil
    @Environment(\.modelContext) private var ctx

    var body: some View {
        let p = task.progress()
        let n = p.0, of = p.1
        Button {
            let before = TaskCopy(task)
            withAnimation(.easeOut(duration: 0.2)) {
                task.setDone(!task.done)
                try? ctx.save()
            }
            if task.done { ticked?(before) }
        } label: {
            ZStack {
                RoughCircle().fill(task.done ? tint : .clear)
                // Part-way through its steps: a pale track with the ticked share drawn in ink.
                RoughCircle().strokeBorder(task.done ? tint : Color.mute.opacity(!task.done && n > 0 ? 0.3 : 1), lineWidth: 2)
                if !task.done && of > 0 && n > 0 {
                    RoughCircle()
                        .trim(from: 0, to: Double(n) / Double(of))
                        .stroke(Color.ink, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                        .padding(1)
                }
                if task.done {
                    Image(systemName: "checkmark").font(.system(size: size * 0.46, weight: .bold)).foregroundStyle(onTint)
                }
            }
            .frame(width: size, height: size)
            // A finger needs more room than the circle takes.
            .contentShape(Rectangle().inset(by: min((size - 44) / 2, 0)))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(task.done ? "Mark \(task.title) not done" : "Mark \(task.title) done")
        .accessibilityValue(of > 0 ? "\(n) of \(of) steps" : "")
        .sensoryFeedback(.success, trigger: task.done) { _, new in new }
    }
}
