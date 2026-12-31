import SwiftUI
import SwiftData
import UserNotifications

/// The end of the day: one notification at a time you choose ("4h 50m on · 3 done · 2 left to sort"),
/// a one-screen review to lock in tomorrow's three and sort what's left, and a calmer colour after that time.
@MainActor
enum DayWrap {
    private static var d: UserDefaults { Store.defaults }

    static var enabled: Bool {
        get { d.object(forKey: "wrap.on") as? Bool ?? true }
        set { d.set(newValue, forKey: "wrap.on") }
    }

    /// When the day ends, in minutes after midnight. 6pm unless changed.
    static var minutes: Int {
        get { d.object(forKey: "wrap.min") as? Int ?? 18 * 60 }
        set { d.set(newValue, forKey: "wrap.min") }
    }

    static func time(on day: Date = .now) -> Date {
        Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day) ?? day
    }

    /// Past the end of the day (or in the small hours before the next one).
    static func isEvening(_ now: Date = .now) -> Bool {
        #if DEBUG
        if Shots.screen != nil { return Shots.evening }
        #endif
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        // A day that ends after midnight is over from then until 4.
        if minutes < 4 * 60 { return m >= minutes && m < 4 * 60 }
        return m >= minutes || m < 4 * 60
    }

    /// How far the flood colour sinks toward ink: nothing while the clock runs or before the day ends,
    /// then easing in over two hours to a fifth.
    static func evening(_ now: Date = .now, running: Bool) -> Double {
        guard !running else { return 0 }
        #if DEBUG
        if Shots.screen != nil { return Shots.evening ? 0.2 : 0 }
        #endif
        let c = Calendar.current.dateComponents([.hour, .minute], from: now)
        let m = (c.hour ?? 0) * 60 + (c.minute ?? 0)
        if minutes < 4 * 60 { return m >= minutes && m < 4 * 60 ? min(Double(m - minutes) / 120, 1) * 0.2 : 0 }
        if m < 4 * 60 { return 0.2 }
        guard m >= minutes else { return 0 }
        return min(Double(m - minutes) / 120, 1) * 0.2
    }

    /// The day being wrapped up. Until 4am that's still yesterday, and "tomorrow" is the day that's begun.
    static func day(_ now: Date = .now) -> Date {
        #if DEBUG
        if Shots.screen != nil { return now }
        #endif
        let cal = Calendar.current
        guard cal.component(.hour, from: now) < 4 else { return now }
        return cal.date(byAdding: .day, value: -1, to: now) ?? now
    }

    static func tomorrowKey(_ now: Date = .now) -> String {
        let d = day(now)
        return TaskItem.dayKey(Calendar.current.date(byAdding: .day, value: 1, to: d) ?? d)
    }

    /// "Thursday", the day after the one being wrapped up.
    static func tomorrowName(_ now: Date = .now) -> String {
        let d = day(now)
        return (Calendar.current.date(byAdding: .day, value: 1, to: d) ?? d).formatted(.dateTime.weekday(.wide))
    }

    /// The day you last wrapped up, so its card doesn't keep asking. A look earlier in the day isn't wrapping up.
    static let wrappedKey = "wrap.day"
    static func markWrapped() { if isEvening() { d.set(TaskItem.dayKey(day()), forKey: wrappedKey) } }

    // MARK: Numbers for the day

    struct Day {
        var on: TimeInterval = 0
        var done = 0
        var leftovers: [TaskItem] = []
        /// How many of the day's three got done. None locked in: 0 of 0.
        var three = (done: 0, of: 0)
        var habitsDone = 0
        var habits = 0
    }

    static func today(_ ctx: ModelContext, now: Date = .now) -> Day {
        let date = Self.day(now)
        let start = Calendar.current.startOfDay(for: date)
        let modes = Store.everyMode(ctx)
        let rest = Store.restIDs(modes)
        let tasks = (try? ctx.fetch(FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        var day = Day()
        day.on = Clock.totals(on: date, ctx).filter { !rest.contains($0.key) }.values.reduce(0, +)
        // From the start of the day being wrapped up: after midnight, what you've finished since still belongs to it.
        day.done = Set(TaskItem.cleared(tasks, since: start).values.joined().map(\.id)).count
        let tomorrow = tomorrowKey(now)
        // Leftovers: open one-off tasks, apart from ones already planned for tomorrow or later.
        day.leftovers = tasks.filter { !$0.done && !$0.repeats && !$0.isHabit && $0.focusDay < tomorrow }
        day.three = LockIn.result(tasks, on: TaskItem.dayKey(date))
        let habits = tasks.filter { $0.isHabit && $0.isDue(on: date) }
        day.habits = habits.count
        day.habitsDone = habits.filter { $0.wasDone(on: date) }.count
        return day
    }

    // MARK: Notification

    static func schedule(_ ctx: ModelContext) {
        Nudges.center.removePendingNotificationRequests(withIdentifiers: ["wrap", "wrap.1", "wrap.2"])
        guard enabled else { return }
        let now = Date.now
        var fire = time(on: now)
        let isToday = fire > now.addingTimeInterval(60)
        if !isToday { fire = Calendar.current.date(byAdding: .day, value: 1, to: fire) ?? fire }
        // The next two as well, in case the app isn't opened in between.
        for n in 1...2 {
            guard let later = Calendar.current.date(byAdding: .day, value: n, to: fire) else { continue }
            let c = UNMutableNotificationContent()
            c.title = "Day wrap"
            c.body = "See how today went and pick tomorrow's three."
            send(c, "wrap.\(n)", at: later)
        }
        let c = UNMutableNotificationContent()
        c.title = "Day wrap"
        if isToday {
            // Counted now; the app re-plans it each time it goes to the background, so it stays close.
            let day = today(ctx, now: now)
            var parts: [String] = []
            if !Clock.isRunning && day.on >= 60 { parts.append("\(fmt(day.on)) on") }
            parts.append("\(day.done) done")
            if !day.leftovers.isEmpty { parts.append("\(day.leftovers.count) left to sort") }
            else { parts.append("pick tomorrow's three") }
            c.body = parts.joined(separator: " · ")
        } else {
            c.body = "See how today went and pick tomorrow's three."
        }
        send(c, "wrap", at: fire)
    }

    private static func send(_ c: UNMutableNotificationContent, _ id: String, at: Date) {
        c.userInfo = ["kind": "wrap"]
        let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: at)
        Nudges.center.add(UNNotificationRequest(identifier: id, content: c,
                                                trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
    }

    /// Set by a tap on the notification, read by the main screen when it comes up.
    static var pending: Bool {
        get { d.bool(forKey: "wrap.pending") }
        set { d.set(newValue, forKey: "wrap.pending") }
    }

    static let openNotice = Notification.Name("sc.openWrap")
}

/// The one-screen review: today's numbers, tomorrow's three, then each leftover task. Tap one to lock it in,
/// swipe right for tomorrow, left to drop.
struct WrapSheet: View {
    @Environment(\.modelContext) private var ctx
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Mode.order) private var modes: [Mode]
    @Environment(AppModel.self) private var app
    @Query(filter: #Predicate<TaskItem> { !$0.done }, sort: \TaskItem.createdAt) private var tasks: [TaskItem]
    @State private var day = DayWrap.Day()
    @State private var showStale = false
    @State private var typed = ""
    @FocusState private var typing: Bool

    var body: some View {
        let tomorrow = DayWrap.tomorrowKey(), name = DayWrap.tomorrowName()
        let once = tasks.filter { !$0.repeats && !$0.isHabit }
        let picks = LockIn.picks(once, on: tomorrow)
        let planned = once.filter { t in t.focusDay == tomorrow && !picks.contains { $0.id == t.id } }
        let open = once.filter { $0.focusDay < tomorrow }
        // Open a week or more: one line to let them all go, instead of a row each.
        let stale = open.filter { $0.daysOpen() >= 7 }
        let left = open.filter { $0.daysOpen() < 7 }
        NavigationStack {
            List {
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(DayWrap.day().formatted(.dateTime.weekday(.wide).day().month(.wide)))
                            .font(.subheadline).foregroundStyle(Color.mute)
                        if day.three.of > 0 {
                            Text("\(day.three.done) of your \(day.three.of) done").font(.headline).foregroundStyle(Color.ink)
                        }
                        Beside(alignment: .top, spacing: 12) {
                            stat(day.on < 60 ? "0m" : fmt(day.on), "on")
                            stat("\(day.done)", day.done == 1 ? "task done" : "tasks done")
                            if day.habits > 0 { stat("\(day.habitsDone) of \(day.habits)", "habits") }
                        }
                    }
                    // The row's rounded corner would clip the date's first letter; it's clear of it from 14pt down.
                    .padding(.top, 14)
                    .padding(.bottom, 6)
                    .listRowBackground(Color.clear)
                    // No inset of its own: the date lines up with "Today", the tiles with the cards below.
                    .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))
                }

                threeSection(picks, any: !once.isEmpty)

                if !stale.isEmpty { staleSection(stale, picks) }

                if left.isEmpty && stale.isEmpty {
                    Section {
                        Text(day.leftovers.isEmpty ? "Nothing left over. Good day." : "All sorted. See you tomorrow.")
                            .foregroundStyle(Color.mute)
                    }
                } else if !left.isEmpty {
                    Section {
                        ForEach(left) { t in row(t, picks) }
                    } header: {
                        Text("Left to sort · \(left.count)")
                    } footer: {
                        Text((picks.count < LockIn.most ? "Tap one to lock it in. " : "") + "Swipe right to plan it for tomorrow, left to let it go. Anything you leave stays where it is.")
                    }
                    Section {
                        Button("Plan \(left.count == 1 ? "it" : "all \(left.count)") for tomorrow") {
                            plan(left)
                        }
                        .foregroundStyle(Color.ink)
                    }
                }

                if !planned.isEmpty {
                    Section("Also planned for \(name)") {
                        ForEach(planned) { t in row(t, picks) }
                    }
                }
            }
            .scrollContentBackground(.hidden)
            .background(Color.paper)
            .navigationTitle("Today")
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Done") { addTyped(picks); DayWrap.markWrapped(); dismiss() } } }
            .tint(Color.ink)
            .sensoryFeedback(.selection, trigger: picks.count)
            .sensoryFeedback(.success, trigger: picks.count == LockIn.most) { _, all in all }
        }
        // The main screen's bar is behind this sheet.
        .overlay(alignment: .bottom) { ToastBar() }
        .onAppear { day = DayWrap.today(ctx) }
        // Closed with something still typed: keep it.
        .onDisappear { addTyped(LockIn.picks(tasks, on: DayWrap.tomorrowKey())) }
    }

    private func threeSection(_ picks: [TaskItem], any: Bool) -> some View {
        let name = DayWrap.tomorrowName()
        return Section {
            ForEach(Array(picks.enumerated()), id: \.element.id) { i, t in picked(t, i + 1, picks) }
                .onMove { from, to in
                    var list = picks
                    list.move(fromOffsets: from, toOffset: to)
                    LockIn.order(list, on: DayWrap.tomorrowKey())
                    try? ctx.save()
                }
            if picks.count < LockIn.most {
                HStack(spacing: 12) {
                    badge(picks.count + 1, filled: false)
                    TextField(any ? "Tap one below, or type it" : "Type one", text: $typed)
                        .focused($typing)
                        .submitLabel(.done)
                        .onSubmit { addTyped(picks) }
                }
                .padding(.vertical, 2)
            }
        } header: {
            Text("\(name)'s three")
        } footer: {
            if picks.count == LockIn.most {
                Label("Locked in for \(name). The first is waiting in the morning.", systemImage: "lock.fill")
            } else {
                Text("The ones that matter most. They lead your lists on \(name).")
            }
        }
    }

    private func staleSection(_ stale: [TaskItem], _ picks: [TaskItem]) -> some View {
        Section {
            Beside(spacing: 12) {
                Button { withAnimation(.snappy) { showStale.toggle() } } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            Text("\(stale.count) task\(stale.count == 1 ? "" : "s") open over a week").font(.headline).foregroundStyle(Color.ink)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(Color.mute)
                                .rotationEffect(.degrees(showStale ? 90 : 0))
                        }
                        Text(staleNames(stale)).font(.footnote).foregroundStyle(Color.mute).lineLimit(2).multilineTextAlignment(.leading)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityHint(showStale ? "Folds them away" : "Shows each one")
                Spacer(minLength: 8)
                Button("Let go") { letGo(stale) }
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16).frame(minHeight: 38)
                    .background(Color.ink, in: Capsule())
                    .foregroundStyle(Color.paper)
                    .buttonStyle(.plain)
                    .fixedSize()
            }
            .padding(.vertical, 4)
            .listRowBackground(Color.card)
            if showStale { ForEach(stale) { t in row(t, picks) } }
        } footer: {
            Text("Let-go tasks wait in Time › Let go for 30 days, in case you want one back.")
        }
    }

    /// 1, 2 or 3 in a rough circle.
    private func badge(_ n: Int, filled: Bool) -> some View {
        Text("\(n)").font(.footnote.weight(.bold)).monospacedDigit()
            .foregroundStyle(filled ? Color.paper : Color.mute)
            .frame(width: 28, height: 28)
            .background { if filled { RoughCircle(seed: n).fill(Color.ink) } else { RoughCircle(seed: n).stroke(Color.mute.opacity(0.5), lineWidth: 1.5) } }
            .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
            .accessibilityHidden(true)
    }

    /// One of the three. Its mode can be changed here, as one typed in goes to the mode you were last working in.
    private func picked(_ t: TaskItem, _ n: Int, _ picks: [TaskItem]) -> some View {
        let m = modes.first { $0.id == t.modeID }
        return HStack(spacing: 12) {
            badge(n, filled: true)
            VStack(alignment: .leading, spacing: 2) {
                Text(t.title).foregroundStyle(Color.ink)
                Menu {
                    ForEach(modes.filter { !$0.isGone }) { x in
                        Button { if x.id != t.modeID { t.modeID = x.id; t.projectID = nil; try? ctx.save() } } label: {
                            if x.id == t.modeID { Label(x.name, systemImage: "checkmark") } else { Text(x.name) }
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        RoughCircle().fill(Palette.dot(m?.colorHex ?? "#4A4744")).frame(width: 9, height: 9).overlay(RoughCircle().stroke(Color.line))
                        Text(m?.name ?? "Mode")
                        Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
                    }
                    .font(.footnote).foregroundStyle(Color.mute)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel("Mode: \(m?.name ?? "none")")
            }
            Spacer(minLength: 0)
            Button {
                withAnimation(.snappy) { LockIn.remove(t, on: DayWrap.tomorrowKey(), from: picks) }
                try? ctx.save()
            } label: {
                Image(systemName: "xmark").font(.footnote.weight(.semibold)).foregroundStyle(Color.mute)
                    .frame(width: 44, height: 44).contentShape(Rectangle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Take \(t.title) out")
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pick-\(n)")
    }

    private func pick(_ t: TaskItem, _ picks: [TaskItem]) {
        var ok = false
        withAnimation(.snappy) { ok = LockIn.add(t, on: DayWrap.tomorrowKey(), to: picks) }
        guard ok else { app.show("That's three. Take one out first."); return }
        try? ctx.save()
    }

    /// One typed straight in. A mode or a project can be named ("#website"); any other day is left in the words, as this is for tomorrow.
    private func addTyped(_ picks: [TaskItem]) {
        let line = CaptureParser.clean(typed)
        guard !line.isEmpty, picks.count < LockIn.most else { return }
        // In the evening you're often in Off, and tomorrow's work isn't time off.
        let live = modes.filter { !$0.isGone }
        guard let mode = live.first(where: { $0.id == app.shownID && !$0.isRest }) ?? live.first(where: { !$0.isRest }) ?? live.first else { return }
        let t = QuickAdd.add(line, mode: mode.id, project: nil, ctx).task
        if t.repeats || (!t.focusDay.isEmpty && t.focusDay != DayWrap.tomorrowKey()) { QuickAdd.asTyped(t, line, mode: mode.id, project: nil) }
        // Taken out again, it goes with the other leftovers.
        t.focusDay = ""
        typed = ""
        pick(t, picks)
        typing = picks.count + 1 < LockIn.most
    }

    private func row(_ t: TaskItem, _ picks: [TaskItem]) -> some View {
        let m = modes.first { $0.id == t.modeID }
        return Button { pick(t, picks) } label: {
            HStack(spacing: 12) {
                RoughCircle().fill(Palette.dot(m?.colorHex ?? "#4A4744")).frame(width: 12, height: 12)
                    .overlay(RoughCircle().stroke(Color.line))
                VStack(alignment: .leading, spacing: 2) {
                    Text(t.title).foregroundStyle(Color.ink).multilineTextAlignment(.leading)
                    let d = t.daysOpen()
                    Text([m?.name, t.missedLabel() ?? (d == 0 ? nil : d == 1 ? "from yesterday" : "open \(d) days")].compactMap { $0 }.joined(separator: " · "))
                        .font(.footnote).foregroundStyle(Color.mute)
                }
                Spacer(minLength: 0)
                if picks.count < LockIn.most {
                    Image(systemName: "plus").font(.footnote.weight(.semibold)).foregroundStyle(Color.mute).accessibilityHidden(true)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint("Locks it in for tomorrow")
        .accessibilityIdentifier("left-\(t.title)")
        .padding(.vertical, 2)
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if t.focusDay != DayWrap.tomorrowKey() {
                Button { plan([t]) } label: { Label("Tomorrow", systemImage: "sunrise") }
                    .tint(Color(hex: "#2E6B4F"))
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) { letGo([t]) } label: { Label("Let go", systemImage: "wind") }
        }
        .accessibilityAction(named: "Plan for tomorrow") { plan([t]) }
        .accessibilityAction(named: "Let go") { letGo([t]) }
    }

    private func stat(_ big: String, _ small: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(big).font(.title.weight(.heavy)).foregroundStyle(Color.ink).lineLimit(1).minimumScaleFactor(0.6)
            Text(small).font(.footnote).foregroundStyle(Color.mute)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16))
    }

    private func plan(_ ts: [TaskItem]) {
        let before = ts.map(TaskCopy.init), ctx = ctx
        withAnimation { ts.forEach { $0.focusDay = DayWrap.tomorrowKey() } }
        try? ctx.save()
        app.show(ts.count == 1 ? "Planned for tomorrow" : "\(ts.count) tasks planned for tomorrow") {
            before.forEach { $0.putBack(ctx) }
        }
    }

    /// Let it go: hidden for 30 days, then removed. Time › Let go brings it back.
    private func letGo(_ ts: [TaskItem]) {
        let before = ts.map(TaskCopy.init), ctx = ctx
        withAnimation { ts.forEach { $0.letGo() } }
        try? ctx.save()
        app.show(ts.count == 1 ? "Let go" : "Let go of \(ts.count) tasks") {
            before.forEach { $0.putBack(ctx) }
        }
    }

    private func staleNames(_ ts: [TaskItem]) -> String {
        let names = ts.prefix(3).map(\.title)
        return names.joined(separator: ", ") + (ts.count > 3 ? ", +\(ts.count - 3)" : "")
    }
}

/// Settings › Day wrap.
struct DayWrapSection: View {
    @Environment(\.modelContext) private var ctx
    @State private var on = DayWrap.enabled
    @State private var time = DayWrap.time()

    var body: some View {
        Section {
            Toggle("Day wrap", isOn: $on)
                .onChange(of: on) { _, v in
                    DayWrap.enabled = v
                    Task { if v { await Nudges.requestPermission() }; Nudges.reschedule(ctx) }
                }
            DatePicker("Day ends at", selection: $time, displayedComponents: .hourAndMinute)
                .onChange(of: time) { _, t in
                    let c = Calendar.current.dateComponents([.hour, .minute], from: t)
                    DayWrap.minutes = (c.hour ?? 18) * 60 + (c.minute ?? 0)
                    Nudges.reschedule(ctx)
                }
            Button("Wrap up now") {
                DayWrap.pending = true
                NotificationCenter.default.post(name: DayWrap.openNotice, object: nil)
            }
            .foregroundStyle(Color.ink)
        } footer: {
            Text("At this time a notification sums up your day and opens a quick review: lock in the three that matter most tomorrow, and sort what's left. After it, the colour up top turns a little calmer until you start the clock again.")
        }
    }
}
