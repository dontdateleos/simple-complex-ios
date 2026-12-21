import Foundation
import SwiftData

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
        var tasks: [String]?
        var task_id: String?
        var minutes: Int?
        var times: [Time]?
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

    // MARK: Upload

    /// Upload about ten seconds after the last change, so a burst of edits sends once.
    func changed() {
        guard enabled, Backend.isConfigured else { return }
        pending?.cancel()
        pending = Task { @MainActor in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled else { return }
            await push()
        }
    }

    func push() async {
        guard enabled, Backend.isConfigured else { return }
        do {
            let data = try await Backend.rpc("push_snapshot", ["p_data": Self.summary(ModelContext(Store.container))])
            pushedAt = Backend.date(try? JSONDecoder().decode(String.self, from: data)) ?? .now
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// On opening: upload, then fetch what's waiting.
    func refresh() async {
        guard enabled, Backend.isConfigured else { return }
        await push()
        await loadSuggestions()
    }

    // MARK: Suggestions

    func loadSuggestions() async {
        guard enabled, Backend.isConfigured else { return }
        do {
            let data = try await Backend.select("suggestions", query: "select=*&status=eq.waiting&order=created_at.asc&limit=40")
            suggestions = try JSONDecoder().decode([Suggestion].self, from: data)
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Add: apply it on the phone, then mark it added. Let go: just mark it.
    func decide(_ s: Suggestion, add: Bool, _ ctx: ModelContext) async -> String? {
        var message: String?
        if add {
            message = apply(s, ctx)
            if message == nil { return "Couldn't find that mode or task any more." }
        }
        suggestions.removeAll { $0.id == s.id }
        _ = try? await Backend.rpc("decide_suggestion", ["p_id": s.id, "p_add": add])
        changed()
        return message
    }

    /// Plain words for a suggestion's card.
    func describe(_ s: Suggestion, _ ctx: ModelContext) -> String {
        let p = s.payload
        let mode = p.mode ?? "your current mode"
        switch s.type {
        case "add_tasks":
            let n = p.tasks?.count ?? 0
            let into = p.project.map { "\(mode) › \($0)" } ?? mode
            return n == 1 ? "Add “\(p.tasks![0])” to \(into)" : "Add \(n) tasks to \(into)"
        case "move_task":
            let title = task(p.task_id, ctx)?.title ?? "a task"
            return "Move “\(title)” to \(mode)"
        case "daily_target":
            let m = p.minutes ?? 0
            return m == 0 ? "Clear \(mode)'s daily target" : "Set \(mode)'s daily target to \(fmt(TimeInterval(m * 60)))"
        case "auto_switch":
            let times = (p.times ?? []).map { "\($0.time) \(AutoRule.Days(rawValue: $0.days ?? "weekdays")?.label.lowercased() ?? "weekdays")" }
            return times.isEmpty ? "Stop auto-switching to \(mode)" : "Switch to \(mode) at " + times.joined(separator: ", ")
        default:
            return "Something this version doesn't know yet"
        }
    }

    /// The task lines of an add_tasks suggestion, to show under the card.
    func lines(_ s: Suggestion) -> [String] { s.type == "add_tasks" ? (s.payload.tasks ?? []) : [] }

    private func apply(_ s: Suggestion, _ ctx: ModelContext) -> String? {
        let p = s.payload
        let modes = Store.modes(ctx)
        let named = p.mode.flatMap { n in modes.first { $0.name.caseInsensitiveCompare(n) == .orderedSame || $0.id.uuidString.caseInsensitiveCompare(n) == .orderedSame } }
        switch s.type {
        case "add_tasks":
            guard let m = named ?? Store.mode(Clock.activeModeID, ctx) ?? modes.first else { return nil }
            let proj = project(p.project, in: m, ctx)
            let lines = (p.tasks ?? []).map(CaptureParser.clean).filter { !$0.isEmpty }
            let now = Date.now
            for (i, line) in lines.enumerated() {
                ctx.insert(TaskItem(modeID: m.id, projectID: proj?.id, title: line, createdAt: now.addingTimeInterval(Double(i) / 1000)))
            }
            try? ctx.save()
            return lines.count == 1 ? "Added to \(m.name)" : "Added \(lines.count) tasks to \(m.name)"
        case "move_task":
            guard let m = named, let t = task(p.task_id, ctx) else { return nil }
            t.modeID = m.id
            t.projectID = project(p.project, in: m, ctx)?.id
            try? ctx.save()
            return "Moved to \(m.name)"
        case "daily_target":
            guard let m = named else { return nil }
            m.targetMinutes = max(0, min(24 * 60, p.minutes ?? 0))
            try? ctx.save()
            Clock.changed(ctx)
            return "\(m.name) target set"
        case "auto_switch":
            guard let m = named else { return nil }
            m.rules = (p.times ?? []).compactMap { t in
                let hm = t.time.split(separator: ":").compactMap { Int($0) }
                guard hm.count == 2, (0..<24).contains(hm[0]), (0..<60).contains(hm[1]) else { return nil }
                return AutoRule(hour: hm[0], minute: hm[1], days: AutoRule.Days(rawValue: t.days ?? "weekdays") ?? .weekdays)
            }
            try? ctx.save()
            Clock.markPastFired(ctx)
            return "\(m.name) auto-switch updated"
        default:
            return nil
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
        guard Backend.isConfigured else { return }
        do {
            let data = try await Backend.select("ai_keys", query: "select=id,label,can_read,created_at,last_used_at&revoked=eq.false&order=created_at.desc")
            keys = try JSONDecoder().decode([AIKey].self, from: data)
            let snap = try await Backend.select("snapshots", query: "select=pushed_at,last_read_at")
            if let row = (try? JSONSerialization.jsonObject(with: snap) as? [[String: Any]])?.first {
                pushedAt = Backend.date(row["pushed_at"] as? String)
                lastReadAt = Backend.date(row["last_read_at"] as? String)
            }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// Make a key, turn the link on and upload straight away, so the key works the moment it's pasted.
    func makeKey(label: String, canRead: Bool) async throws -> String {
        let data = try await Backend.rpc("create_ai_key", ["p_label": label, "p_read": canRead])
        let key = try JSONDecoder().decode(String.self, from: data)
        enabled = true
        await push()
        await loadKeys()
        return key
    }

    func revoke(_ k: AIKey) async {
        _ = try? await Backend.rpc("revoke_ai_key", ["p_id": k.id])
        await loadKeys()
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
            days.append(["date": day.formatted(.iso8601.year().month().day()), "minutes": named])
        }
        let todayTotals = Clock.totals(on: today, ctx)

        let modeList: [[String: Any]] = modes.map { m in
            let mine = tasks.filter { $0.modeID == m.id }
            let projName = { (id: UUID?) in projects.first { $0.id == id }?.name as Any }
            return [
                "id": m.id.uuidString,
                "name": m.name,
                "daily_target_minutes": m.targetMinutes,
                "auto_switch": m.rules.map { ["time": String(format: "%02d:%02d", $0.hour, $0.minute), "days": $0.days.rawValue] },
                "projects": projects.filter { $0.modeID == m.id }.map { ["name": $0.name, "goal": $0.goal] },
                "open_tasks": mine.filter { !$0.done }.map { ["id": $0.id.uuidString, "title": $0.title, "project": projName($0.projectID), "added": iso.string(from: $0.createdAt)] },
                "done_last_7_days": mine.filter { $0.done && ($0.doneAt ?? .distantPast) > now.addingTimeInterval(-7 * 86400) }
                    .map { ["title": $0.title, "project": projName($0.projectID), "done": iso.string(from: $0.doneAt ?? now)] },
                "minutes_today": mins(todayTotals[m.id] ?? 0),
                "minutes_this_week": mins(week[m.id] ?? 0),
            ]
        }

        return [
            "app": "simple complex",
            "schema_version": 1,
            "generated_at": iso.string(from: now),
            "timezone": TimeZone.current.identifier,
            "clock": [
                "active_mode": Store.mode(Clock.activeModeID, ctx)?.name as Any,
                "running_since": Clock.runningSince.map { iso.string(from: $0) } as Any,
                "block_minutes": Clock.blockMinutes,
            ],
            "modes": modeList,
            "last_14_days": days,
        ]
    }

    // MARK: The briefing copied with a key

    static func briefing(key: String, canRead: Bool) -> String {
        let base = Backend.url.absoluteString + "/rest/v1/rpc"
        let headers = "Headers: apikey: \(Backend.anonKey) and Content-Type: application/json"
        var s = """
        # Briefing: you can see and suggest changes to my simple complex app

        simple complex is my iPhone app for switching between modes (like Work, Build, Admin, Off). Each mode has its own task list and projects, and a clock logs my time in each. You help me plan: what to work on, in which mode, and how my time is going. You only ever suggest. Every suggestion waits in the app until I tap Add or Let go.

        My key: \(key)
        Keep it to yourself. Every call below is a POST with these headers:
        \(headers)

        """
        if canRead {
            s += """

            ## Read my app
            POST \(base)/ai_read
            Body: {"p_token":"\(key)"}
            Returns my modes (each with its projects, open tasks with ids, tasks done in the last 7 days, daily target, auto-switch times, minutes today and this week), the clock (active mode, running since, block length), minutes per mode for the last 14 days, and `uploaded_at`. Read it before suggesting anything, and mention `uploaded_at` if it's more than a day old.

            """
        }
        s += """

        ## Suggest a change
        POST \(base)/ai_send
        Body: {"p_token":"\(key)","p_type":"<type>","p_payload":{...},"p_note":"one plain sentence on why"}
        Types:
        - add_tasks: {"mode":"Build","project":"Print Run","tasks":["Draft the launch post","Fix the share sheet"]}  (project is optional; use names exactly as I have them)
        - move_task: {"task_id":"<id from ai_read>","mode":"Admin","project":null}
        - daily_target: {"mode":"Build","minutes":180}  (0 clears it)
        - auto_switch: {"mode":"Work","times":[{"time":"09:00","days":"weekdays"}]}  (days: weekdays, everyDay or weekends; this replaces that mode's times; an empty list stops it)
        Keep tasks short and doable, one action each. Send related tasks together in one add_tasks.

        ## See what I did with your suggestions
        POST \(base)/ai_suggestions
        Body: {"p_token":"\(key)"}
        Each has a status: waiting, added or let_go.

        If you can't make web requests, write the tasks as a list with mode headings (like "Admin:") and I'll paste them into the app's quick capture.
        """
        return s
    }
}
