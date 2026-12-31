import Foundation
import SwiftData
import WidgetKit
import ActivityKit

/// A stretch of time in one mode, either a saved session or the one running now.
struct Span: Identifiable {
    let id: UUID
    let modeID: UUID
    let start: Date
    let end: Date
    let live: Bool
    var projectID: UUID? = nil
    var duration: TimeInterval { end.timeIntervalSince(start) }
}

/// The running clock. Its state lives in the shared app-group defaults so the app,
/// the widget, Siri and the Focus Filter all see and change the same clock.
@MainActor
enum Clock {
    private static var d: UserDefaults { Store.defaults }

    static var activeModeID: UUID? {
        get { d.string(forKey: "activeMode").flatMap(UUID.init(uuidString:)) }
        set { d.set(newValue?.uuidString, forKey: "activeMode") }
    }

    static var runningSince: Date? {
        get { let t = d.double(forKey: "runningSince"); return t > 0 ? Date(timeIntervalSince1970: t) : nil }
        set { d.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "runningSince") }
    }

    static var blockMinutes: Int {
        get { let v = d.integer(forKey: "block"); return v > 0 ? v : 60 }
        set { d.set(newValue, forKey: "block"); changed(nil) }
    }

    static var isRunning: Bool { runningSince != nil }

    /// Whether any time has ever been tracked, here or on another phone. Until then the welcome card shows.
    static func everStarted(_ ctx: ModelContext) -> Bool {
        if d.bool(forKey: "clock.ever") { return true }
        guard isRunning || ((try? ctx.fetchCount(FetchDescriptor<Session>())) ?? 0) > 0 else { return false }
        d.set(true, forKey: "clock.ever")
        return true
    }

    // MARK: Still working?

    /// The last time you touched the clock or opened the app.
    static var lastActive: Date? {
        get { let t = d.double(forKey: "lastActive"); return t > 0 ? Date(timeIntervalSince1970: t) : nil }
        set { d.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "lastActive") }
    }

    /// Ask if you're still working when the clock has run three blocks without a touch. On unless turned off.
    static var askStill: Bool {
        get { d.object(forKey: "still.on") as? Bool ?? true }
        set { d.set(newValue, forKey: "still.on") }
    }

    static func touch() { lastActive = .now }

    /// You did something in the app (ticked, added, logged) while the clock ran, so you're still there: the question
    /// counts from now. Not once it has gone unanswered: what ran since then still needs asking about.
    static func used(_ ctx: ModelContext, now: Date = .now) {
        guard isRunning, !ignored(ctx, now: now), now.timeIntervalSince(lastActive ?? .distantPast) > 60 else { return }
        touch()
        changed(ctx)
    }

    /// When the clock last started or stopped, by when it was asked to. A late message from the watch that's older is ignored.
    static var changedAt: Date? {
        get { let t = d.double(forKey: "clock.changedAt"); return t > 0 ? Date(timeIntervalSince1970: t) : nil }
        set { d.set(newValue?.timeIntervalSince1970 ?? 0, forKey: "clock.changedAt") }
    }

    /// The running stretch was started by the app (an auto-switch time, or an event ending), not by you.
    static var startedByApp: Bool { runningSince != nil && d.double(forKey: "clock.appSince") == d.double(forKey: "runningSince") }
    static func markStartedByApp() { d.set(d.double(forKey: "runningSince"), forKey: "clock.appSince") }

    /// Set by the app: puts the clock right after a calendar event that ended while nobody was looking.
    static var settleCalendar: ((ModelContext, Date) -> Void)?

    /// Call before acting on something outside the app's own screen (the widget, Siri, the watch, a place, a Focus,
    /// a notification), so a clock forgotten hours ago ends where it should. True if that stopped it.
    /// `stopping`: you're pausing it yourself, so it ends now, not at your last tap.
    @discardableResult
    static func settle(_ ctx: ModelContext, now: Date = .now, stopping: Bool = false) -> Bool {
        let was = isRunning, since = runningSince
        settleCalendar?(ctx, now)
        if stopping, was, !isRunning, let since, let ask = overrun(since: since, until: now, ctx) { unsure.append(ask) }
        if !stopping { autoStopIfIgnored(ctx, now: now) }
        return was && !isRunning
    }

    /// Opening the app soon after an event ended and stopped the clock: you may have kept going, so ask.
    /// Longer ago than the clock would run without a tap, and you'd left.
    static func askAfterEvent(since: Date?, _ ctx: ModelContext, now: Date = .now) {
        guard let since, !isRunning, let ask = overrun(since: since, until: now, ctx),
              ask.to.timeIntervalSince(ask.from) <= TimeInterval(blockMinutes * 60 * 3) else { return }
        unsure.append(ask)
    }

    /// An event ended and stopped the clock, and you're only pausing it now: the time in between, to ask about.
    /// Under five minutes isn't worth a question.
    private static func overrun(since: Date, until now: Date, _ ctx: ModelContext) -> Unsure? {
        var latest = FetchDescriptor<Session>(predicate: #Predicate { $0.end > since && $0.end <= now }, sortBy: [SortDescriptor(\.end, order: .reverse)])
        latest.fetchLimit = 1
        guard let s = try? ctx.fetch(latest).first, now.timeIntervalSince(s.end) >= 300,
              Store.mode(s.modeID, ctx)?.isRest != true else { return nil }
        return Unsure(mode: s.modeID, pieces: [.init(project: s.projectID, start: s.end, end: now)], counted: false, afterEvent: true)
    }

    /// Whether the Still working? question has gone 15 minutes without an answer.
    private static func ignored(_ ctx: ModelContext, now: Date) -> Bool {
        stillCheckpoint(ctx).map { now > $0.addingTimeInterval(15 * 60) } ?? false
    }

    /// What ran since your last tap, for asking about later.
    private static func untouched(until now: Date, counted: Bool) -> Unsure? {
        guard let mode = activeModeID else { return nil }
        let from = stopPoint
        let list = pieces(until: now).filter { $0.end > from }.map { Unsure.Piece(project: $0.project, start: max($0.start, from), end: $0.end) }
        return list.isEmpty ? nil : Unsure(mode: mode, pieces: list, counted: counted)
    }

    /// Pause from outside the app, by hand. All of it counts. After a long stretch without a tap the app asks about it.
    static func stop(_ ctx: ModelContext, at now: Date = .now) {
        guard isRunning else { return }
        let ask = ignored(ctx, now: now) ? untouched(until: now, counted: true) : nil
        pause(ctx, at: now)
        if let ask { unsure.append(ask) }
    }

    /// The moment to ask, or nil when there's nothing to ask (stopped, a rest mode, or turned off).
    static func stillCheckpoint(_ ctx: ModelContext) -> Date? {
        guard askStill, let since = runningSince, Store.mode(activeModeID, ctx)?.isRest != true else { return nil }
        let from = max(since, lastActive ?? since)
        return from.addingTimeInterval(TimeInterval(blockMinutes * 60 * 3))
    }

    /// What "Stop" means: the last touch, or the clock's start if that's later.
    static var stopPoint: Date { max(runningSince ?? .now, lastActive ?? runningSince ?? .now) }

    /// Nobody answered for 15 minutes after asking: stop the clock at the last touch, and keep the rest to ask about.
    /// Returns that moment.
    @discardableResult
    static func autoStopIfIgnored(_ ctx: ModelContext, now: Date = .now) -> Date? {
        guard ignored(ctx, now: now) else { return nil }
        let at = stopPoint
        let ask = untouched(until: now, counted: false)
        if let ask { unsure.append(ask) }
        pause(ctx, at: at)
        return at
    }

    // MARK: Actions

    /// Switch to a mode and make sure the clock is running in it.
    static func start(_ id: UUID, _ ctx: ModelContext) {
        touch()
        // An old widget, shortcut or place can still point at a mode you've deleted.
        if gone(id, ctx) { return }
        if isRunning && activeModeID == id { changed(ctx); return }
        endSession(ctx)
        activeModeID = id
        begin(id, at: .now, ctx)
        changed(ctx)
    }

    /// Switch to a mode with the clock starting at an earlier moment (a calendar event's start).
    /// A clock already running in another mode ends at that moment instead of now.
    static func start(_ id: UUID, _ ctx: ModelContext, from: Date) {
        if gone(id, ctx) { return }
        if isRunning && activeModeID == id { return }
        let at = min(from, .now)
        endSession(ctx, at: max(at, runningSince ?? at))
        activeModeID = id
        begin(id, at: at, ctx)
        changed(ctx)
    }

    private static func gone(_ id: UUID, _ ctx: ModelContext) -> Bool { Store.everyMode(ctx).contains { $0.id == id && $0.isGone } }

    /// Change the clock, and get back what undoes it: the stretch it ended carries on as if nothing happened.
    static func undoable(_ ctx: ModelContext, _ change: () -> Void) -> () -> Void {
        // What was saved in the last few seconds.
        func latest() -> [Session] {
            let from = Date.now.addingTimeInterval(-10)
            return (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.end > from }))) ?? []
        }
        let mode = activeModeID, since = runningSince, was = marks, before = Set(latest().map(\.id))
        let projects = Store.modes(ctx).map { m in ("project.\(m.id.uuidString)", d.string(forKey: "project.\(m.id.uuidString)")) }
        change()
        let newMode = activeModeID, newSince = runningSince
        let made = Set(latest().map(\.id)).subtracting(before)
        return {
            // Moved again since: what's there now stays.
            guard activeModeID == newMode, runningSince == newSince else { return }
            for id in made {
                if let s = try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.id == id })).first { ctx.delete(s) }
            }
            try? ctx.save()
            for (key, value) in projects { d.set(value, forKey: key) }
            activeModeID = mode
            runningSince = since
            marks = was
            changedAt = .now
            changed(ctx)
        }
    }

    static func pause(_ ctx: ModelContext, at: Date) {
        endSession(ctx, at: at)
        changed(ctx)
    }

    /// Switch to a mode. If the clock is running it moves with you; if not, it stays stopped.
    static func select(_ id: UUID, _ ctx: ModelContext) {
        touch()
        if isRunning { start(id, ctx) } else { activeModeID = id; changed(ctx) }
    }

    static func pause(_ ctx: ModelContext) {
        endSession(ctx)
        changed(ctx)
    }

    static func toggle(_ ctx: ModelContext) {
        touch()
        if isRunning { pause(ctx) }
        else if let id = activeModeID ?? Store.modes(ctx).first?.id { start(id, ctx) }
    }

    /// Start or pause from outside the app. An event that ended just now has already paused it, so it isn't started again.
    static func flip(_ ctx: ModelContext, at now: Date = .now) {
        let was = isRunning
        settle(ctx, now: now, stopping: was)
        if isRunning { stop(ctx, at: now) } else if !was { toggle(ctx) }
    }

    // MARK: Projects

    /// From this moment the running clock counts toward this project (nil: just the mode).
    private struct Mark: Codable {
        var project: UUID?
        var from: Date
    }

    /// The projects the running clock has counted toward, oldest first. Changing project adds one and leaves the timer alone.
    private static var marks: [Mark] {
        get { d.data(forKey: "projectMarks").flatMap { try? JSONDecoder().decode([Mark].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "projectMarks") }
    }

    /// The project the running clock is counting toward now.
    static var projectID: UUID? { isRunning ? marks.last?.project : nil }

    /// The project a mode was last on, which it picks up again next time.
    private static func remembered(_ mode: UUID, _ ctx: ModelContext) -> UUID? {
        guard let id = d.string(forKey: "project.\(mode.uuidString)").flatMap(UUID.init(uuidString:)) else { return nil }
        return Store.projects(ctx).contains { $0.id == id && $0.modeID == mode } ? id : nil
    }

    private static func begin(_ mode: UUID, at: Date, _ ctx: ModelContext) {
        runningSince = at
        d.set(true, forKey: "clock.ever")
        changedAt = .now
        marks = [Mark(project: remembered(mode, ctx), from: at)]
    }

    /// Count time toward a project, starting the clock in its mode if it isn't there already. Nil goes back to just the mode.
    static func count(_ project: UUID?, in mode: UUID, at: Date = .now, _ ctx: ModelContext) {
        d.set(project?.uuidString, forKey: "project.\(mode.uuidString)")
        guard isRunning && activeModeID == mode else { start(mode, ctx); return }
        touch()
        var m = marks.isEmpty ? [Mark(project: nil, from: runningSince ?? .now)] : marks
        let last = m[m.count - 1]
        guard last.project != project else { return }
        let age = at.timeIntervalSince(max(last.from, runningSince ?? last.from))
        // A quick change of mind replaces the last pick, and picking one in the first five minutes covers those minutes.
        if age < 30 || (last.project == nil && age < 300) {
            m[m.count - 1].project = project
            if m.count > 1 && m[m.count - 2].project == project { m.removeLast() }
        } else {
            m.append(Mark(project: project, from: at))
        }
        marks = m
        changed(ctx)
    }

    /// A project is being deleted: its time stays in the mode, without a project.
    static func forget(project id: UUID, _ ctx: ModelContext) {
        for s in (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.projectID == id }))) ?? [] { s.projectID = nil }
        marks = marks.map { Mark(project: $0.project == id ? nil : $0.project, from: $0.from) }
    }

    /// The running stretch cut into its projects, up to `end`.
    private static func pieces(until end: Date) -> [(project: UUID?, start: Date, end: Date)] {
        guard let since = runningSince else { return [] }
        let m = marks
        guard !m.isEmpty else { return end > since ? [(nil, since, end)] : [] }
        return m.indices.compactMap { i in
            let a = i == 0 ? since : max(m[i].from, since)
            let b = i + 1 < m.count ? min(m[i + 1].from, end) : end
            return b > a ? (m[i].project, a, b) : nil
        }
    }

    /// Time per project over the last seven days, or ever, with the running clock included.
    static func projectTotal(_ id: UUID, ever: Bool = false, _ ctx: ModelContext) -> TimeInterval {
        let cal = Calendar.current
        let from = ever ? Date.distantPast : cal.date(byAdding: .day, value: -6, to: cal.startOfDay(for: .now))!
        let saved = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.projectID == id && $0.end > from }))) ?? []
        let spans = saved.map { Span(id: $0.id, modeID: $0.modeID, start: max($0.start, from), end: $0.end, live: false, projectID: id) }
            + pieces(until: .now).filter { $0.project == id && $0.end > from }
                .map { Span(id: UUID(), modeID: activeModeID ?? id, start: max($0.start, from), end: $0.end, live: true, projectID: id) }
        return Span.flat(spans).reduce(0) { $0 + $1.duration }
    }

    /// Saves the running stretch as sessions, split by project and at midnight. Stretches under 30 seconds are dropped.
    static func endSession(_ ctx: ModelContext, at: Date = .now) {
        guard let start = runningSince, let mode = activeModeID else { return }
        let end = min(at, .now)
        let parts = pieces(until: end)
        runningSince = nil
        marks = []
        changedAt = .now
        guard end.timeIntervalSince(start) >= 30 else { return }
        save(parts, in: mode, ctx)
    }

    /// Saves stretches as sessions, split at midnight.
    static func save(_ parts: [(project: UUID?, start: Date, end: Date)], in mode: UUID, _ ctx: ModelContext) {
        let cal = Calendar.current
        for p in parts {
            var a = p.start
            while a < p.end {
                let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: a))!
                let b = min(p.end, next)
                ctx.insert(Session(modeID: mode, start: a, end: b, projectID: p.project))
                a = b
            }
        }
        try? ctx.save()
    }

    /// When the last saved stretch ended.
    static func lastSessionEnd(_ ctx: ModelContext) -> Date? {
        var desc = FetchDescriptor<Session>(sortBy: [SortDescriptor(\.end, order: .reverse)])
        desc.fetchLimit = 1
        return try? ctx.fetch(desc).first?.end
    }

    /// Set by the app to tell the watch, the open screen and the notifications; nil in the widget.
    static var onChange: (() -> Void)?

    /// Tell the widget, Live Activity and watch that something changed.
    static func changed(_ ctx: ModelContext?) {
        WidgetCenter.shared.reloadAllTimelines()
        ControlCenter.shared.reloadAllControls()
        onChange?()
        let context = ctx ?? ModelContext(Store.container)
        let mode = Store.mode(activeModeID, context)
        let next = mode.flatMap { m in runningSince.flatMap { suggestedNext(after: m.id, at: $0.addingTimeInterval(TimeInterval(blockMinutes * 60)), context) } }
        LiveActivity.sync(mode: mode, since: runningSince, block: blockMinutes, number: blockNumber(context), next: next,
                          askAt: stillCheckpoint(context), stopAt: stopPoint)
    }

    // MARK: Reading time

    /// The day's stretches, with nothing counted twice. `raw` gives the sessions as they were saved, for editing them.
    static func spans(on day: Date, _ ctx: ModelContext, raw: Bool = false) -> [Span] {
        let cal = Calendar.current
        let s = cal.startOfDay(for: day)
        let e = cal.date(byAdding: .day, value: 1, to: s)!
        let desc = FetchDescriptor<Session>(predicate: #Predicate { $0.start < e && $0.end > s },
                                            sortBy: [SortDescriptor(\.start)])
        var out = ((try? ctx.fetch(desc)) ?? []).map {
            Span(id: $0.id, modeID: $0.modeID, start: max($0.start, s), end: min($0.end, e), live: false, projectID: $0.projectID)
        }
        if let m = activeModeID {
            for p in pieces(until: .now) where p.end > s && p.start < e {
                out.append(Span(id: UUID(), modeID: m, start: max(p.start, s), end: min(p.end, e), live: true, projectID: p.project))
            }
        }
        return raw ? out : Span.flat(out)
    }

    /// Which block of the day the running one is in its mode: 1 for the first, counting earlier stints of 5 minutes or more.
    static func blockNumber(_ ctx: ModelContext) -> Int {
        guard let m = activeModeID, runningSince != nil else { return 0 }
        // Stretches that touch are one stint that changed project partway.
        var stints: [(start: Date, end: Date)] = []
        for s in spans(on: .now, ctx) where s.modeID == m && !s.live {
            if let last = stints.last, abs(s.start.timeIntervalSince(last.end)) < 1 { stints[stints.count - 1].end = s.end }
            else { stints.append((s.start, s.end)) }
        }
        return stints.filter { $0.end.timeIntervalSince($0.start) >= 300 }.count + 1
    }

    /// Every day at once, with nothing counted twice: one pass over the sessions, not a search for each day.
    static func byDay(_ sessions: [Session]) -> [Date: [Span]] {
        let cal = Calendar.current
        var out: [Date: [Span]] = [:]
        func add(_ id: UUID, _ mode: UUID, _ start: Date, _ end: Date, live: Bool, _ project: UUID?) {
            var a = start
            while a < end {
                let day = cal.startOfDay(for: a)
                let b = min(end, cal.date(byAdding: .day, value: 1, to: day)!)
                out[day, default: []].append(Span(id: id, modeID: mode, start: a, end: b, live: live, projectID: project))
                a = b
            }
        }
        for s in sessions { add(s.id, s.modeID, s.start, s.end, live: false, s.projectID) }
        if let m = activeModeID { for p in pieces(until: .now) { add(UUID(), m, p.start, p.end, live: true, p.project) } }
        return out.mapValues(Span.flat)
    }

    static func totals(on day: Date, _ ctx: ModelContext) -> [UUID: TimeInterval] {
        spans(on: day, ctx).reduce(into: [:]) { $0[$1.modeID, default: 0] += $1.duration }
    }

    /// What a mode's ring fills toward: its daily target if set, otherwise the focus block.
    static func goal(for mode: Mode) -> TimeInterval {
        TimeInterval((mode.targetMinutes > 0 ? mode.targetMinutes : blockMinutes) * 60)
    }

    /// The mode you most often spent time in around this hour over the last two weeks (not the current one).
    static func suggestedNext(after current: UUID, at time: Date, _ ctx: ModelContext) -> Mode? {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: time)
        let from = cal.date(byAdding: .day, value: -14, to: cal.startOfDay(for: .now))!
        let sessions = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.start >= from }))) ?? []
        var score: [UUID: TimeInterval] = [:]
        for s in sessions where s.modeID != current {
            let h = cal.component(.hour, from: s.start)
            if abs(h - hour) <= 1 { score[s.modeID, default: 0] += s.end.timeIntervalSince(s.start) }
        }
        let modes = Store.modes(ctx).filter { $0.id != current }
        if let m = modes.filter({ score[$0.id] != nil }).max(by: { score[$0.id]! < score[$1.id]! }) { return m }
        // No history yet: the next mode along, skipping rest modes.
        return modes.first { !$0.isRest } ?? modes.first
    }

    // MARK: Auto-switch

    private static func dayKey(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return "\(c.year!)-\(c.month!)-\(c.day!)"
    }

    private static func firedToday() -> [String] {
        let key = dayKey(.now)
        if d.string(forKey: "firedDay") != key { d.set(key, forKey: "firedDay"); d.set([String](), forKey: "fired") }
        return d.stringArray(forKey: "fired") ?? []
    }

    /// The time the last switch was due, for "Count from 9:00".
    private(set) static var autoDue: Date?

    /// Runs the latest auto-switch time that has passed today and hasn't run yet.
    /// Called when the app opens and every half minute while it's open, so it also catches up.
    @discardableResult
    static func autoCheck(_ ctx: ModelContext) -> Mode? {
        let now = Date.now, cal = Calendar.current
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        var fired = firedToday()
        var best: (Mode, Int)?
        for m in Store.modes(ctx) {
            for r in m.rules where r.applies(on: now) && r.minutesOfDay <= nowMin {
                let key = "\(m.id)@\(r.minutesOfDay)"
                guard !fired.contains(key) else { continue }
                fired.append(key)
                if best == nil || r.minutesOfDay > best!.1 { best = (m, r.minutesOfDay) }
            }
        }
        d.set(fired, forKey: "fired")
        guard let (mode, minutes) = best else { return nil }
        // You (or a calendar event) started something after that time, or it was over an hour ago:
        // it's done, but leave the clock alone. Opening the app at 9pm isn't the start of the working day.
        guard let due = cal.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now),
              now.timeIntervalSince(due) < 3600 else { return nil }
        if let since = runningSince, since >= due { return nil }
        if let last = lastSessionEnd(ctx), last > due { return nil }
        let already = isRunning && activeModeID == mode.id
        start(mode.id, ctx)
        if !already { markStartedByApp() }
        autoDue = already ? nil : due
        return mode
    }

    /// An auto-switch that caught up late: count from the time it was due. What ran in the old mode since then goes with it.
    static func countFrom(_ due: Date, _ ctx: ModelContext) {
        guard let since = runningSince, due < since else { return }
        let app = startedByApp
        let over = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.end > due }))) ?? []
        for s in over { if s.start < due { s.end = due } else { ctx.delete(s) } }
        try? ctx.save()
        runningSince = due
        if app { markStartedByApp() }
        touch()
        changed(ctx)
    }

    /// After editing times, mark the ones already past as done so they don't fire straight away.
    static func markPastFired(_ ctx: ModelContext) {
        let now = Date.now, cal = Calendar.current
        let nowMin = cal.component(.hour, from: now) * 60 + cal.component(.minute, from: now)
        var fired = firedToday()
        for m in Store.modes(ctx) {
            for r in m.rules where r.applies(on: now) && r.minutesOfDay <= nowMin {
                let key = "\(m.id)@\(r.minutesOfDay)"
                if !fired.contains(key) { fired.append(key) }
            }
        }
        d.set(fired, forKey: "fired")
    }
}

// MARK: - Live Activity

struct ClockAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        var start: Date
        var blockMinutes: Int
        /// Where the end-of-block button switches to: the mode you usually do next.
        var nextID: UUID? = nil
        var nextName: String? = nil
        var nextHex: String? = nil
        /// For "Still in Build?": where Stop would end the clock.
        var stopAt: Date? = nil
        /// Which block of the day this is.
        var blockNumber: Int? = nil
        /// The mode, kept here so a switch from the Lock Screen or watch can change the card in place
        /// (iOS won't start a new one while the app is in the background).
        var modeName: String? = nil
        var colorHex: String? = nil

        var blockEnd: Date { start.addingTimeInterval(TimeInterval(blockMinutes * 60)) }
    }
    var modeName: String
    var colorHex: String
}

@MainActor
enum LiveActivity {
    /// The sync before this one. Each waits its turn, so two in a row can't leave two cards.
    private static var last: Task<Void, Never>?

    static func sync(mode: Mode?, since: Date?, block: Int, number: Int? = nil, next: Mode? = nil, askAt: Date? = nil, stopAt: Date? = nil) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let name = mode?.name, hex = mode?.colorHex
        let nextID = next?.id, nextName = next?.name, nextHex = next?.colorHex
        let before = last
        last = Task {
            await before?.value
            // One iOS has ended (it does after eight hours) can't be changed any more, so it makes way for a new one.
            let all = Activity<ClockAttributes>.activities
            let current = all.filter { $0.activityState != .ended && $0.activityState != .dismissed }
            guard let since, let name, let hex else {
                for a in all { await a.end(nil, dismissalPolicy: .immediate) }
                return
            }
            for a in all where a.activityState == .ended { await a.end(nil, dismissalPolicy: .immediate) }
            let state = ClockAttributes.ContentState(start: since, blockMinutes: block,
                                                     nextID: nextID, nextName: nextName, nextHex: nextHex, stopAt: stopAt,
                                                     blockNumber: number, modeName: name, colorHex: hex)
            if let a = current.first {
                await a.update(ActivityContent(state: state, staleDate: askAt))
                for other in current.dropFirst() { await other.end(nil, dismissalPolicy: .immediate) }
                return
            }
            // You swiped this stretch's card away, so it stays away.
            if all.contains(where: { $0.activityState == .dismissed && abs($0.content.state.start.timeIntervalSince(since)) < 1 }) { return }
            _ = try? Activity.request(attributes: ClockAttributes(modeName: name, colorHex: hex),
                                      content: ActivityContent(state: state, staleDate: askAt))
        }
    }
}
