import Foundation
import SwiftData
import EventKit

// Grok link: the phone uploads a summary (modes, projects, tasks, time) after changes and when
// the app opens; Grok reads it with a key and sends suggestions, which wait for Add or Let go.

/// A key you made. The key itself is shown once and never kept.
struct AIKey: Decodable, Identifiable, Hashable {
    let id: String
    let label: String
    let can_read: Bool
    let created_at: String?
    let last_used_at: String?
}

/// A waiting suggestion as the server sends it. One with an odd shape is kept, unnamed, so it can be let go
/// and doesn't hold up the rest.
private struct WaitingRow: Decodable {
    let s: Suggestion
    enum Keys: String, CodingKey { case id }
    init(from decoder: Decoder) throws {
        if let ok = try? Suggestion(from: decoder) { s = ok; return }
        let id = try decoder.container(keyedBy: Keys.self).decode(String.self, forKey: .id)
        s = Suggestion(id: id, type: "unreadable", payload: .init(), note: nil, from_label: nil, created_at: nil)
    }
}

/// Something Grok sent.
struct Suggestion: Decodable, Identifiable, Hashable {
    let id: String
    let type: String
    let payload: Payload
    let note: String?
    let from_label: String?
    let created_at: String?

    struct Time: Decodable, Hashable { let time: String; let days: String? }

    struct Payload: Decodable, Hashable {
        var mode: String?
        var project: String?
        var tasks: [NewTask]?
        var task_id: String?
        /// add_tasks only: the task these replace (a split). It is removed when they're added.
        var replaces: String?
        var minutes: Int?
        var times: [Time]?
        var name: String?
        var color: String?
        var goal: String?
        var daily_target_minutes: Int?
        var projects: [NewProject]?
        /// plan_day: up to three open tasks to do first today.
        var task_ids: [String]?
        /// week_review: the Sunday review's words, and one change to try.
        var headline: String?
        var slipped: String?
        var change_text: String?
        var change: Change?
    }

    /// week_review's change: another suggestion inside it. Kept in an array, as a struct can't hold itself.
    struct Change: Decodable, Hashable {
        let type: String
        private let boxed: [Payload]
        var payload: Payload { boxed[0] }
        enum Keys: String, CodingKey { case type, payload }
        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: Keys.self)
            type = try c.decode(String.self, forKey: .type)
            boxed = [try c.decode(Payload.self, forKey: .payload)]
        }
    }

    /// The review's change as a suggestion of its own, so it describes and applies like any other.
    var inner: Suggestion? {
        guard type == "week_review", let c = payload.change, c.type != "week_review" else { return nil }
        return Suggestion(id: id, type: c.type, payload: c.payload, note: nil, from_label: from_label, created_at: created_at)
    }

    struct NewProject: Decodable, Hashable { let name: String; let goal: String? }

    /// A task to add: a plain string, or {"title","steps","note","repeat"}.
    struct NewTask: Decodable, Hashable, ExpressibleByStringLiteral {
        var title: String

        init(stringLiteral value: String) { title = value }
        var steps: [NewStep] = []
        var note: String?
        var repeatDays: [String] = []
        var habit = false
        var timesADay = 0

        enum Keys: String, CodingKey { case title, steps, note, `repeat`, habit, times_a_day }

        init(from decoder: Decoder) throws {
            if let s = try? decoder.singleValueContainer().decode(String.self) { title = s; return }
            let c = try decoder.container(keyedBy: Keys.self)
            title = try c.decode(String.self, forKey: .title)
            steps = (try? c.decode([NewStep].self, forKey: .steps)) ?? []
            note = try? c.decode(String.self, forKey: .note)
            if let one = try? c.decode(String.self, forKey: .repeat) { repeatDays = [one] }
            else { repeatDays = (try? c.decode([String].self, forKey: .repeat)) ?? [] }
            habit = (try? c.decode(Bool.self, forKey: .habit)) ?? false
            timesADay = (try? c.decode(Int.self, forKey: .times_a_day)) ?? 0
        }

        /// "Morning skincare — 4 steps · Every day"
        var summary: String {
            var extra: [String] = []
            if habit { extra.append("habit") }
            if timesADay > 1 { extra.append("\(timesADay) a day") }
            if !steps.isEmpty { extra.append(steps.count == 1 ? "1 step" : "\(steps.count) steps") }
            let days = Weekday.parse(repeatDays)
            if !days.isEmpty { extra.append(Weekday.label(days)) }
            return title + (extra.isEmpty ? "" : " — " + extra.joined(separator: " · "))
        }
    }

    /// A step: a plain string, or {"title","days":["mon","wed","fri"]}.
    struct NewStep: Decodable, Hashable {
        var title: String
        var days: [String] = []
        enum Keys: String, CodingKey { case title, days }
        init(from decoder: Decoder) throws {
            if let s = try? decoder.singleValueContainer().decode(String.self) { title = s; return }
            let c = try decoder.container(keyedBy: Keys.self)
            title = try c.decode(String.self, forKey: .title)
            days = (try? c.decode([String].self, forKey: .days)) ?? []
        }
    }

    /// A valid "#RRGGBB" colour from the payload, for the card's swatch.
    var color: String? {
        guard let c = payload.color, c.range(of: #"^#[0-9A-Fa-f]{6}$"#, options: .regularExpression) != nil else { return nil }
        return c.uppercased()
    }

    /// Suggestions that remove something get a warning-coloured button.
    var isDestructive: Bool { type == "remove_mode" || type == "drop_task" }
    /// Folded, its button shows what it would do first: it removes something, or puts new tasks in place of one.
    var opensFirst: Bool { isDestructive || payload.replaces != nil }
    /// Deletes a mode, itself or as a review's change: that asks first, as it does by hand.
    var removesMode: Bool { type == "remove_mode" || inner?.type == "remove_mode" }

    /// The yes button's word.
    var actionLabel: String {
        switch type {
        case "add_tasks" where payload.replaces != nil: "Split"
        case "add_tasks", "add_mode", "add_project": "Add"
        case "start_mode", "plan_day": "Start"
        case "remove_mode": "Delete"
        case "move_task": "Move"
        case "drop_task": "Drop"
        case "week_review": payload.change == nil ? "Thanks" : "Try it"
        default: "Apply"
        }
    }

    var sender: String { (from_label?.isEmpty == false ? from_label : nil) ?? "Your AI" }
}

@MainActor
@Observable
final class GrokLink {
    static let shared = GrokLink()

    var suggestions: [Suggestion] = []
    var keys: [AIKey] = []
    var pushedAt: Date?
    var lastReadAt: Date?
    var error: String?

    private var pending: Task<Void, Never>?

    /// Whether the link is on. Off until a key has been made, so nothing is uploaded before you ask.
    var enabled: Bool {
        get { Store.defaults.bool(forKey: "grok.enabled") }
        set { Store.defaults.set(newValue, forKey: "grok.enabled") }
    }

    /// Suggestions you've answered that the server may not know about yet: id → added or let go.
    private var decided: [String: Bool] {
        get { Store.defaults.dictionary(forKey: "grok.decided") as? [String: Bool] ?? [:] }
        set { Store.defaults.set(newValue, forKey: "grok.decided") }
    }

    /// Whether any key can read. With none, no summary is sent.
    private var someoneReads: Bool {
        get { Store.defaults.object(forKey: "grok.reads") as? Bool ?? true }
        set { Store.defaults.set(newValue, forKey: "grok.reads") }
    }

    /// Today's calendar goes in the summary only if you turn it on. It used to be on from the start,
    /// so a link made back then keeps what it had.
    static func settleCalendarChoice() {
        guard Store.defaults.object(forKey: "grok.calendar") == nil else { return }
        Store.defaults.set(Store.defaults.bool(forKey: "grok.enabled"), forKey: "grok.calendar")
    }

    /// The last key that could read has gone, so the summary on the server is to be emptied.
    private var mustClear: Bool {
        get { Store.defaults.bool(forKey: "grok.clear") }
        set { Store.defaults.set(newValue, forKey: "grok.clear") }
    }

    /// Empty the summary. If that fails (no signal), it's tried again on the next opening.
    private func clearIfNeeded() async {
        guard mustClear, !someoneReads, Backend.hasDevice else { return }
        if let sending { await sending.value }
        guard (try? await Backend.rpc("sc_push", ["p_data": [String: Any]()])) != nil else { return }
        mustClear = false
    }

    // MARK: Upload

    /// An upload on its way. Deleting waits for it, or it could land after the delete.
    private var sending: Task<Void, Never>?

    /// Upload about ten seconds after the last change, so a burst of edits sends once.
    func changed() {
        guard enabled, someoneReads, Backend.isConfigured else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            await push()
        }
    }

    func push() async {
        guard enabled, someoneReads, Backend.isConfigured else { return }
        if let sending { await sending.value }
        guard enabled, someoneReads else { return }
        let t = Task { await self.send() }
        sending = t
        await t.value
        if sending == t { sending = nil }
    }

    private func send() async {
        guard enabled, someoneReads else { return }
        do {
            let data = try await Backend.rpc("sc_push", ["p_data": Self.summary(ModelContext(Store.container))])
            pushedAt = Backend.date(try? JSONDecoder().decode(String.self, from: data)) ?? .now
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// On opening: upload, then fetch what's waiting.
    func refresh() async {
        await clearIfNeeded()
        // Reinstalled: the keys outlived the app, so ask the server whether the link was on.
        if Store.defaults.object(forKey: "grok.enabled") == nil && Keychain.get("sc.device") != nil {
            await loadKeys()
            return
        }
        guard enabled, Backend.isConfigured else { return }
        await push()
        await loadSuggestions()
    }

    // MARK: Suggestions

    func loadSuggestions() async {
        guard enabled, Backend.isConfigured else { return }
        do {
            let answered = decided
            let data = try await Backend.rpc("sc_waiting")
            let waiting = try JSONDecoder().decode([WaitingRow].self, from: data).map(\.s)
            suggestions = waiting.filter { decided[$0.id] == nil }
            // Answered with no signal: tell the server again until it stops offering them.
            for (id, add) in answered {
                if waiting.contains(where: { $0.id == id }) { _ = try? await Backend.rpc("sc_decide", ["p_id": id, "p_add": add]) }
                else { decided[id] = nil }
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Takes back the suggestion `apply` has just added, when it can be.
    private(set) var undo: (() -> Void)?

    /// Add: apply it on the phone, then mark it added. Let go: just mark it. The server hears of it afterwards, so what
    /// comes back, with this suggestion's own undo, is there before the next one can be tapped.
    func decide(_ s: Suggestion, add: Bool, _ ctx: ModelContext) -> (message: String?, undo: (() -> Void)?) {
        guard decided[s.id] == nil else { return (nil, nil) }
        undo = nil
        var message: String?
        if add {
            do { message = try apply(s, ctx) } catch { return (error.localizedDescription, nil) }
        }
        let back = undo
        undo = nil
        decided[s.id] = add
        suggestions.removeAll { $0.id == s.id }
        // With no signal, `loadSuggestions` tells the server later.
        Task { _ = try? await Backend.rpc("sc_decide", ["p_id": s.id, "p_add": add]) }
        changed()
        return (message, back)
    }

    /// Plain words for a suggestion's card.
    func describe(_ s: Suggestion, _ ctx: ModelContext) -> String {
        let p = s.payload
        let mode = p.mode ?? "your current mode"
        switch s.type {
        case "add_tasks":
            let n = p.tasks?.count ?? 0
            let into = p.project.map { "\(mode) › \($0)" } ?? mode
            if let old = task(p.replaces, ctx) { return "Split “\(old.title)” into \(n) task\(n == 1 ? "" : "s")" }
            return n == 1 ? "Add “\(p.tasks![0].title)” to \(into)" : "Add \(n) tasks to \(into)"
        case "move_task":
            let title = task(p.task_id, ctx)?.title ?? "a task"
            return "Move “\(title)” to \(mode)"
        case "drop_task":
            guard let t = task(p.task_id, ctx) else { return "Drop a task that's already gone" }
            let d = t.daysOpen()
            return "Drop “\(t.title)”" + (d >= 2 ? ", open \(d) days" : "")
        case "daily_target":
            let m = p.minutes ?? 0
            return m == 0 ? "Clear \(mode)'s daily target" : "Set \(mode)'s daily target to \(fmt(TimeInterval(m * 60)))"
        case "auto_switch":
            let times = (p.times ?? []).map { "\($0.time) \(AutoRule.Days(rawValue: $0.days ?? "weekdays")?.label.lowercased() ?? "weekdays")" }
            return times.isEmpty ? "Stop auto-switching to \(mode)" : "Switch to \(mode) at " + times.joined(separator: ", ")
        case "add_mode":
            let name = p.name ?? "a new mode"
            let n = p.projects?.count ?? 0
            return "New mode: \(name)" + (n == 0 ? "" : n == 1 ? " with 1 project" : " with \(n) projects")
        case "edit_mode":
            switch (p.name, s.color) {
            case let (n?, _?): return "Rename \(mode) to \(n) and change its colour"
            case let (n?, nil): return "Rename \(mode) to \(n)"
            case (nil, _?): return "Change \(mode)'s colour"
            default: return "Leave \(mode) as it is"
            }
        case "remove_mode":
            let open = Store.mode(byName: p.mode, ctx).map { m in openTasks(in: m, ctx) } ?? 0
            return "Delete \(mode)" + (open == 0 ? "" : open == 1 ? " and its 1 open task" : " and its \(open) open tasks")
        case "start_mode":
            return "Switch to \(mode) and start the clock"
        case "plan_day":
            let n = planned(s, ctx).count
            return "Start the day in \(mode)" + (n == 0 ? "" : n == 1 ? " with 1 task" : " with \(n) tasks")
        case "add_project":
            return "New project in \(mode): \(p.name ?? "untitled")"
        case "week_review":
            return p.headline ?? "Your week"
        case "edit_project":
            let proj = p.project ?? "a project"
            if let n = p.name, n.caseInsensitiveCompare(proj) != .orderedSame {
                return "Rename \(proj) to \(n)" + (p.goal == nil ? "" : " and update its goal")
            }
            return "Update \(proj)'s goal"
        default:
            return "Something this version doesn't know yet"
        }
    }

    /// Extra lines under a card: the tasks to add, a project's goal, a new mode's projects.
    func lines(_ s: Suggestion, _ ctx: ModelContext) -> [String] {
        let p = s.payload
        switch s.type {
        case "plan_day": return planned(s, ctx).map(\.title)
        case "add_tasks": return (p.tasks ?? []).map(\.summary)
        case "add_mode":
            var l = (p.projects ?? []).map { $0.name + ($0.goal.map { " — " + $0 } ?? "") }
            if let t = p.daily_target_minutes, t > 0 { l.insert("Daily target \(fmt(TimeInterval(t * 60)))", at: 0) }
            return l
        case "add_project", "edit_project": return p.goal.map { ["Goal: " + $0] } ?? []
        default: return []
        }
    }

    /// A plan's tasks that still exist and are open, at most three.
    private func planned(_ s: Suggestion, _ ctx: ModelContext) -> [TaskItem] {
        Array((s.payload.task_ids ?? []).compactMap { task($0, ctx) }.filter { !$0.done }.prefix(3))
    }

    private func openTasks(in m: Mode, _ ctx: ModelContext) -> Int {
        let id = m.id
        return (try? ctx.fetchCount(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.modeID == id && !$0.done && !$0.isHabit }))) ?? 0
    }

    /// Not private only so the tests can check it, without the server.
    func apply(_ s: Suggestion, _ ctx: ModelContext) throws -> String {
        let p = s.payload
        let modes = Store.modes(ctx)
        let named = Store.mode(byName: p.mode, ctx)
        let gone = Backend.Failure(message: "Couldn't find that mode or task any more.")
        func clean(_ t: String?) -> String? {
            let v = t?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return v.isEmpty ? nil : String(v.prefix(40))
        }
        func taken(_ name: String, except: UUID? = nil) -> Bool {
            modes.contains { $0.id != except && $0.name.caseInsensitiveCompare(name) == .orderedSame }
        }
        switch s.type {
        case "week_review":
            guard let inner = s.inner else { return "Review read" }
            return try apply(inner, ctx)
        case "add_tasks":
            // A mode that's been renamed or deleted since: say so, rather than put them somewhere else.
            if clean(p.mode) != nil && named == nil && task(p.replaces, ctx) == nil { throw gone }
            guard let m = named ?? Store.mode(Clock.activeModeID, ctx) ?? modes.first else { throw gone }
            let proj = project(p.project, in: m, ctx)
            let items = (p.tasks ?? []).filter { !CaptureParser.clean($0.title).isEmpty }
            guard !items.isEmpty else { throw Backend.Failure(message: "There were no tasks in that suggestion.") }
            let old = task(p.replaces, ctx)
            // A split keeps the old task's place in the list.
            let now = old?.createdAt ?? Date.now
            var new: [UUID] = []
            for (i, item) in items.enumerated() {
                let t = TaskItem(modeID: old?.modeID ?? m.id, projectID: old.map { $0.projectID } ?? proj?.id,
                                 title: CaptureParser.clean(item.title), createdAt: now.addingTimeInterval(Double(i) / 1000))
                t.steps = item.steps.compactMap { st in
                    let title = st.title.trimmingCharacters(in: .whitespacesAndNewlines)
                    return title.isEmpty ? nil : TaskStep(title: String(title.prefix(80)), days: Weekday.parse(st.days).sorted())
                }
                t.note = String((item.note ?? "").prefix(1000))
                t.repeatSet = Weekday.parse(item.repeatDays)
                if item.habit {
                    t.isHabit = true
                    if t.repeatSet.isEmpty { t.repeatSet = Set(1...7) }
                }
                if t.repeats && old != nil { let days = t.repeatSet; t.repeatSet = []; t.setRepeat(days) }
                if item.timesADay > 1 && t.repeats { t.target = min(item.timesADay, 50) }
                t.origin = s.sender
                if let old { t.sortKey = old.sortKey + Double(i) / 1000 }
                ctx.insert(t)
                new.append(t.id)
            }
            let copy = old.map(TaskCopy.init)
            undo = {
                ((try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? []).filter { new.contains($0.id) }.forEach(ctx.delete)
                copy?.bringBack(ctx)
                try? ctx.save()
            }
            if let old { ctx.delete(old) }
            try? ctx.save()
            if old != nil { return "Split into \(items.count) tasks" }
            return items.count == 1 ? "Added to \(m.name)" : "Added \(items.count) tasks to \(m.name)"
        case "drop_task":
            guard let t = task(p.task_id, ctx) else { throw gone }
            let copy = TaskCopy(t)
            undo = { copy.bringBack(ctx) }
            ctx.delete(t)
            try? ctx.save()
            return "Dropped"
        case "move_task":
            guard let m = named, let t = task(p.task_id, ctx) else { throw gone }
            let copy = TaskCopy(t)
            undo = { copy.putBack(ctx) }
            t.modeID = m.id
            t.projectID = project(p.project, in: m, ctx)?.id
            try? ctx.save()
            return "Moved to \(m.name)"
        case "daily_target":
            guard let m = named else { throw gone }
            m.targetMinutes = max(0, min(24 * 60, p.minutes ?? 0))
            try? ctx.save()
            Clock.changed(ctx)
            return "\(m.name) target set"
        case "auto_switch":
            guard let m = named else { throw gone }
            let rules: [AutoRule] = (p.times ?? []).compactMap { t in
                let hm = t.time.split(separator: ":").compactMap { Int($0) }
                guard hm.count == 2, (0..<24).contains(hm[0]), (0..<60).contains(hm[1]) else { return nil }
                return AutoRule(hour: hm[0], minute: hm[1], days: AutoRule.Days(rawValue: t.days ?? "weekdays") ?? .weekdays)
            }
            guard rules.count == (p.times ?? []).count else { throw Backend.Failure(message: "Couldn't read those times.") }
            m.rules = rules
            try? ctx.save()
            Clock.markPastFired(ctx)
            return "\(m.name) auto-switch updated"
        case "add_mode":
            guard let name = clean(p.name) else { throw gone }
            guard !taken(name) else { throw Backend.Failure(message: "You already have a mode called \(name).") }
            let used = Set(modes.map { $0.colorHex.uppercased() })
            let hex = s.color ?? Palette.swatches.first { !used.contains($0.uppercased()) } ?? Palette.swatches[4]
            let m = Mode(name: name, colorHex: hex, order: (modes.map(\.order).max() ?? -1) + 1)
            m.targetMinutes = max(0, min(24 * 60, p.daily_target_minutes ?? 0))
            ctx.insert(m)
            for (i, np) in (p.projects ?? []).enumerated() {
                guard let pn = clean(np.name) else { continue }
                ctx.insert(Project(modeID: m.id, name: pn, goal: np.goal ?? "", order: i))
            }
            try? ctx.save()
            Clock.changed(ctx)
            return "Added \(name)"
        case "edit_mode":
            guard let m = named else { throw gone }
            if let n = clean(p.name) {
                guard !taken(n, except: m.id) else { throw Backend.Failure(message: "You already have a mode called \(n).") }
                m.name = n
            }
            if let c = s.color { m.colorHex = c }
            try? ctx.save()
            Clock.changed(ctx)
            return "\(m.name) updated"
        case "remove_mode":
            guard let m = named else { throw gone }
            guard modes.count > 1 else { throw Backend.Failure(message: "That's your only mode, so it stays.") }
            let name = m.name
            undo = Store.removable(m, ctx)
            Store.deleteMode(m, ctx)
            return "Deleted \(name)"
        case "start_mode":
            guard let m = named else { throw gone }
            Clock.start(m.id, ctx)
            return "\(m.name) started"
        case "plan_day":
            guard let m = named else { throw gone }
            let today = TaskItem.dayKey(.now)
            let picks = planned(s, ctx)
            picks.forEach { $0.focusDay = today }
            try? ctx.save()
            Clock.start(m.id, ctx)
            return picks.isEmpty ? "\(m.name) started" : "\(m.name) started · \(picks.count) for today"
        case "add_project":
            guard let m = named, let name = clean(p.name) else { throw gone }
            let existing = Store.projects(ctx).filter { $0.modeID == m.id }
            guard !existing.contains(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) else {
                throw Backend.Failure(message: "\(m.name) already has \(name).")
            }
            ctx.insert(Project(modeID: m.id, name: name, goal: p.goal ?? "", order: (existing.map(\.order).max() ?? -1) + 1))
            try? ctx.save()
            return "Added \(name) to \(m.name)"
        case "edit_project":
            guard let m = named, let proj = project(p.project, in: m, ctx) else { throw gone }
            if let n = clean(p.name) { proj.name = n }
            if let g = p.goal { proj.goal = g }
            try? ctx.save()
            return "\(proj.name) updated"
        default:
            throw Backend.Failure(message: "This version doesn't know how to do that yet. Update the app.")
        }
    }

    private func task(_ id: String?, _ ctx: ModelContext) -> TaskItem? {
        guard let id, let uuid = UUID(uuidString: id) else { return nil }
        var d = FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == uuid })
        d.fetchLimit = 1
        return try? ctx.fetch(d).first
    }

    private func project(_ name: String?, in m: Mode, _ ctx: ModelContext) -> Project? {
        guard let name, !name.isEmpty else { return nil }
        return Store.projects(ctx).first { $0.modeID == m.id && $0.name.caseInsensitiveCompare(name) == .orderedSame }
    }

    // MARK: Keys

    func loadKeys() async {
        // Asking would make a record for this phone, so don't until there's something to ask about.
        guard Backend.isConfigured, Backend.hasDevice else { return }
        do {
            struct Status: Decodable { let keys: [AIKey]; let pushed_at: String?; let last_read_at: String? }
            let st = try JSONDecoder().decode(Status.self, from: try await Backend.rpc("sc_status"))
            keys = st.keys
            let reads = st.keys.contains(where: \.can_read)
            // Nobody can read it any more: stop sending, and empty what's there.
            if someoneReads && !reads { mustClear = true; pending?.cancel() }
            someoneReads = reads
            await clearIfNeeded()
            pushedAt = reads ? Backend.date(st.pushed_at) : nil
            lastReadAt = Backend.date(st.last_read_at)
            error = nil
            let wasOn = enabled
            enabled = wasOn || !st.keys.isEmpty
            if enabled && !wasOn { await refresh() }
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Make a key, turn the link on and upload straight away, so the key works the moment it's pasted.
    func makeKey(label: String, canRead: Bool) async throws -> String {
        let data = try await Backend.rpc("sc_create_key", ["p_label": label, "p_read": canRead])
        let key = try JSONDecoder().decode(String.self, from: data)
        enabled = true
        if canRead { someoneReads = true; mustClear = false } else if keys.isEmpty { someoneReads = false }
        await loadKeys()
        await push()
        return key
    }

    func revoke(_ k: AIKey) async {
        do {
            _ = try await Backend.rpc("sc_revoke_key", ["p_id": k.id])
            await loadKeys()
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Turn the link off and delete everything the server holds for this phone: the summary, the keys
    /// and the suggestions. Tasks and time on the phone aren't touched. If the server can't be reached,
    /// nothing is uploaded from here on and the page still offers the delete.
    func forget() async -> Bool {
        pending?.cancel()
        enabled = false
        if let sending { await sending.value }
        do {
            _ = try await Backend.rpc("sc_forget")
        } catch {
            self.error = "That didn't delete. Check your connection and try again."
            return false
        }
        Backend.forgetDevice()
        keys = []; suggestions = []
        pushedAt = nil; lastReadAt = nil; error = nil
        Store.defaults.removeObject(forKey: "grok.reads")
        decided = [:]
        mustClear = false
        return true
    }

    // MARK: What Grok reads

    static func summary(_ ctx: ModelContext) -> [String: Any] {
        let cal = Calendar.current
        let now = Date.now
        let today = cal.startOfDay(for: now)
        let weekStart = cal.dateInterval(of: .weekOfYear, for: now)?.start ?? today
        let modes = Store.modes(ctx)
        let projects = Store.projects(ctx)
        let tasks = (try? ctx.fetch(FetchDescriptor<TaskItem>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let iso = ISO8601DateFormatter()
        iso.timeZone = .current
        let mins = { (t: TimeInterval) in Int((t / 60).rounded()) }

        // Minutes per mode for each of the last 14 days (today included).
        var days: [[String: Any]] = []
        var week: [UUID: TimeInterval] = [:]
        for back in 0..<14 {
            guard let day = cal.date(byAdding: .day, value: -back, to: today) else { continue }
            let totals = Clock.totals(on: day, ctx)
            if day >= weekStart { totals.forEach { week[$0.key, default: 0] += $0.value } }
            let named = modes.reduce(into: [String: Int]()) { $0[$1.name] = mins(totals[$1.id] ?? 0) }
            days.append(["date": TaskItem.dayKey(day), "minutes": named])
        }
        let todayTotals = Clock.totals(on: today, ctx)

        let modeList: [[String: Any]] = modes.map { m in
            let mine = tasks.filter { $0.modeID == m.id }
            let projName = { (id: UUID?) in projects.first { $0.id == id }?.name as Any }
            return [
                "id": m.id.uuidString,
                "name": m.name,
                "color": m.colorHex,
                "daily_target_minutes": m.targetMinutes,
                "auto_switch": m.rules.map { ["time": String(format: "%02d:%02d", $0.hour, $0.minute), "days": $0.days.rawValue] },
                "projects": projects.filter { $0.modeID == m.id }.map { ["name": $0.name, "goal": $0.goal] },
                "open_tasks": mine.filter { !$0.done && !$0.repeats }.map { t -> [String: Any] in
                    var d: [String: Any] = ["id": t.id.uuidString, "title": t.title, "project": projName(t.projectID),
                                            "added": iso.string(from: t.createdAt), "open_days": t.daysOpen(now: now)]
                    if !t.steps.isEmpty { d["steps"] = t.steps.map { ["title": $0.title, "done": t.isTicked($0)] } }
                    if !t.note.isEmpty { d["note"] = t.note }
                    if t.isFocus(on: now) { d["planned_for_today"] = true }
                    if let n = t.lock(on: TaskItem.dayKey(now)), t.isFocus(on: now) { d["locked_in_today"] = n }
                    return d
                },
                "routines": mine.filter(\.repeats).map { t -> [String: Any] in
                    let last7 = (0..<7).compactMap { cal.date(byAdding: .day, value: -$0, to: today) }
                    return ["id": t.id.uuidString, "title": t.title, "project": projName(t.projectID),
                            "repeat": Weekday.label(t.repeatSet), "done_today": t.done, "note": t.note,
                            "habit": t.isHabit, "times_a_day": t.target, "count_today": t.count(), "streak_days": t.streak(),
                            "steps": t.steps.map { ["title": $0.title, "days": $0.days.map { Weekday.short[$0 - 1] }] },
                            "done_last_7_days": last7.filter { t.wasDone(on: $0) }.count,
                            "due_last_7_days": last7.filter { t.isDue(on: $0) && $0 >= t.routineStart }.count]
                },
                "done_last_7_days": mine.filter { $0.done && ($0.doneAt ?? .distantPast) > now.addingTimeInterval(-7 * 86400) }
                    .map { ["title": $0.title, "project": projName($0.projectID), "done": iso.string(from: $0.doneAt ?? now)] },
                "minutes_today": mins(todayTotals[m.id] ?? 0),
                "minutes_this_week": mins(week[m.id] ?? 0),
            ]
        }

        return [
            "app": "Dot Points",
            "color_swatches": Palette.swatches,
            "schema_version": 3,
            "generated_at": iso.string(from: now),
            "timezone": TimeZone.current.identifier,
            "clock": [
                "active_mode": Store.mode(Clock.activeModeID, ctx)?.name as Any,
                "running_since": Clock.runningSince.map { iso.string(from: $0) } as Any,
                "block_minutes": Clock.blockMinutes,
            ],
            "modes": modeList,
            "last_14_days": days,
            "day_ends_at": String(format: "%02d:%02d", DayWrap.minutes / 60, DayWrap.minutes % 60),
            "today_calendar": calendarToday(now) as Any,
        ]
    }

    /// Today's timed events, if calendar access is on and Grok is allowed to see them. Titles and times only.
    private static func calendarToday(_ now: Date) -> [[String: Any]]? {
        guard Store.defaults.bool(forKey: "grok.calendar"), CalendarSwitch.authorized else { return nil }
        let cal = Calendar.current
        let start = cal.startOfDay(for: now)
        guard let end = cal.date(byAdding: .day, value: 1, to: start) else { return nil }
        let store = CalendarSwitch.store
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "HH:mm"
        let hm = { (d: Date) in f.string(from: d) }
        return store.events(matching: store.predicateForEvents(withStart: start, end: end, calendars: nil))
            .filter { !$0.isAllDay && !CalendarSwitch.isOff($0) }
            .sorted { $0.startDate < $1.startDate }
            .prefix(20)
            .map { e in
                let mode = CalendarSwitch.rule(for: e, in: CalendarSwitch.rules).flatMap { r in Store.mode(r.modeID, ModelContext(Store.container))?.name }
                return ["title": e.title ?? "", "start": hm(e.startDate), "end": hm(e.endDate), "switches_to": mode as Any]
            }
    }

    // MARK: The briefing copied with a key

    static func briefing(key: String, canRead: Bool) -> String {
        let base = Backend.url.absoluteString + "/rest/v1/rpc"
        let headers = "Headers: apikey: \(Backend.anonKey) and Content-Type: application/json"
        var s = """
        # Briefing: you can see and suggest changes to my Dot Points app

        Dot Points is my iPhone app for switching between modes (like Work, Build, Admin, Off). Each mode has its own task list and projects, and a clock logs my time in each. You help me plan: what to work on, in which mode, and how my time is going. You only ever suggest. Every suggestion waits in the app until I tap Add or Let go.

        My key: \(key)
        Keep it to yourself. Every call below is a POST with these headers:
        \(headers)

        """
        if canRead {
            s += """

            ## Read my app
            POST \(base)/sc_read
            Body: {"p_token":"\(key)"}
            Returns my modes (each with its projects, open tasks with ids, tasks done in the last 7 days, daily target, auto-switch times, minutes today and this week), the clock (active mode, running since, block length), minutes per mode for the last 14 days, and `uploaded_at`. Read it before suggesting anything, and mention `uploaded_at` if it's more than a day old.

            """
        }
        s += """

        ## Suggest a change
        POST \(base)/sc_send
        Body: {"p_token":"\(key)","p_type":"<type>","p_payload":{...},"p_note":"one plain sentence on why"}
        Types:
        - add_tasks: {"mode":"Build","project":"Website","tasks":["Draft the pricing page","Fix the sign-up form"]}  (project is optional; use names exactly as I have them)
          A task can also be an object with steps, a note and a repeat, for routines:
          {"mode":"Off","tasks":[{"title":"Evening skincare","repeat":"everyDay","steps":["Cleanser",{"title":"Retinol","days":["mon","wed","fri"]},"Moisturiser"],"note":"Pea-sized retinol."}]}
          repeat: everyDay, weekdays, weekends, or a list of days like ["mon","thu"]. Leave it out for a one-off task.
          A habit shows on every mode, not in one list: add "habit":true, and "times_a_day":8 for a counted one (like water).
          To split a big task, add the smaller ones with "replaces":"<task id>"; the old one goes when I tap Split.
        - drop_task: {"task_id":"<id from sc_read>"}  (removes a task I'm clearly not going to do)
        - move_task: {"task_id":"<id from sc_read>","mode":"Admin","project":null}
        - daily_target: {"mode":"Build","minutes":180}  (0 clears it)
        - auto_switch: {"mode":"Work","times":[{"time":"09:00","days":"weekdays"}]}  (days: weekdays, everyDay or weekends; this replaces that mode's times; an empty list stops it)
        - add_mode: {"name":"Study","color":"#9CC3E6","daily_target_minutes":60,"projects":[{"name":"Thesis","goal":"Draft by March"}]}  (color, target and projects optional)
        - edit_mode: {"mode":"Admin","name":"Life admin","color":"#DDAA3A"}  (rename, recolour, or both)
        - remove_mode: {"mode":"Off"}  (deletes the mode with its tasks and projects; past time stays in my history; only suggest this if I ask)
        - start_mode: {"mode":"Build"}  (switches to that mode and starts the clock when I tap Add)
        - plan_day: {"mode":"Build","task_ids":["<id>","<id>","<id>"]}  (my morning plan: the mode to start in and up to three open tasks to do first; one tap starts the clock and puts those tasks at the top marked Today)
        - add_project: {"mode":"Build","name":"Newsletter","goal":"First issue in February"}  (goal optional)
        - edit_project: {"mode":"Build","project":"Website","name":"New website","goal":"Live by Friday"}  (name and goal optional)
        - week_review: {"headline":"Build got 14h, mostly mornings","slipped":"Admin slipped Wed–Fri; the invoice is 9 days old.","change_text":"Start Admin at 9 on weekdays","change":{"type":"auto_switch","payload":{"mode":"Admin","times":[{"time":"09:00","days":"weekdays"}]}}}  (the Sunday review; the app draws the week's bars itself; change is one other suggestion, any type above except remove_mode and plan_day, applied when I tap Try it)
        For colours, prefer one of `color_swatches` from sc_read, and pick one no other mode uses.
        Keep tasks short and doable, one action each. Send related tasks together in one add_tasks.
        Tasks with `open_days` of 3 or more are stuck: offer to split them into smaller steps or drop them, one suggestion each, never both for the same task.
        `routines` shows how my repeating tasks and habits are going (done vs due over the last 7 days, streaks). When one slips, coach: suggest making it smaller (split it, fewer times a day) or dropping a step, never piling on more.

        ## Every morning
        If you can run scheduled tasks, each morning before \(DayWrap.minutes >= 12 * 60 ? "work" : "the day") starts: read my app, then send one plan_day. Tasks with `locked_in_today` (1 to 3) are the ones I picked last night as most important: plan around those first, in that order. Look at `today_calendar` (my timed events today, if I've shared them), tasks with `planned_for_today`, stuck tasks (high `open_days`) and how my modes went yesterday. Pick the mode that fits the first free stretch, and three small tasks from it. Put the reasoning in p_note in one sentence. Don't plan anything after `day_ends_at`.

        ## Every Sunday
        If you can run scheduled tasks, on Sunday evening read my app and send one week_review: a short headline (where the time went), one plain sentence on what slipped (modes behind their target, routines missed, stuck tasks), and the one change most likely to help next week. Small, kind and specific; never more than one change.

        ## See what I did with your suggestions
        POST \(base)/sc_suggestions
        Body: {"p_token":"\(key)"}
        Each has a status: waiting, added or let_go.

        If you can't make web requests, write the tasks as a list with mode headings (like "Admin:") and I'll paste them into the app's quick capture.
        """
        return s
    }
}
