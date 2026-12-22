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

    /// The moment to ask, or nil when there's nothing to ask (stopped, a rest mode, or turned off).
    static func stillCheckpoint(_ ctx: ModelContext) -> Date? {
        guard askStill, let since = runningSince, Store.mode(activeModeID, ctx)?.isRest != true else { return nil }
        let from = max(since, lastActive ?? since)
        return from.addingTimeInterval(TimeInterval(blockMinutes * 60 * 3))
    }

    /// What "Stop" means: the last touch, or the clock's start if that's later.
    static var stopPoint: Date { max(runningSince ?? .now, lastActive ?? runningSince ?? .now) }

    /// Nobody answered for 15 minutes after asking: stop the clock at the last touch. Returns that moment.
    @discardableResult
    static func autoStopIfIgnored(_ ctx: ModelContext) -> Date? {
        guard let cp = stillCheckpoint(ctx), Date.now > cp.addingTimeInterval(15 * 60) else { return nil }
        let at = stopPoint
        pause(ctx, at: at)
        return at
    }

    // MARK: Actions

    /// Switch to a mode and make sure the clock is running in it.
    static func start(_ id: UUID, _ ctx: ModelContext) {
        touch()
        if isRunning && activeModeID == id { changed(ctx); return }
        endSession(ctx)
        activeModeID = id
        runningSince = .now
        changed(ctx)
    }

    /// Switch to a mode with the clock starting at an earlier moment (a calendar event's start).
    /// A clock already running in another mode ends at that moment instead of now.
    static func start(_ id: UUID, _ ctx: ModelContext, from: Date) {
        if isRunning && activeModeID == id { return }
        let at = min(from, .now)
        endSession(ctx, at: max(at, runningSince ?? at))
        activeModeID = id
        runningSince = at
        changed(ctx)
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

    /// Saves the running stretch as sessions, split at midnight. Stretches under 30 seconds are dropped.
    static func endSession(_ ctx: ModelContext, at: Date = .now) {
        guard let start = runningSince, let mode = activeModeID else { return }
        runningSince = nil
        let end = min(at, .now)
        guard end.timeIntervalSince(start) >= 30 else { return }
        let cal = Calendar.current
        var a = start
        while a < end {
            let next = cal.date(byAdding: .day, value: 1, to: cal.startOfDay(for: a))!
            let b = min(end, next)
            ctx.insert(Session(modeID: mode, start: a, end: b))
            a = b
        }
        try? ctx.save()
    }

    /// Set by the app to tell the watch; nil in the widget.
    static var onChange: (() -> Void)?

    /// Tell the widget, Live Activity and watch that something changed.
    static func changed(_ ctx: ModelContext?) {
        WidgetCenter.shared.reloadAllTimelines()
        onChange?()
        let context = ctx ?? ModelContext(Store.container)
        let mode = Store.mode(activeModeID, context)
        let next = mode.flatMap { m in runningSince.flatMap { suggestedNext(after: m.id, at: $0.addingTimeInterval(TimeInterval(blockMinutes * 60)), context) } }
        LiveActivity.sync(mode: mode, since: runningSince, block: blockMinutes, number: blockNumber(context), next: next,
                          askAt: stillCheckpoint(context), stopAt: stopPoint)
    }

    // MARK: Reading time

    static func spans(on day: Date, _ ctx: ModelContext) -> [Span] {
        let cal = Calendar.current
        let s = cal.startOfDay(for: day)
        let e = cal.date(byAdding: .day, value: 1, to: s)!
        let desc = FetchDescriptor<Session>(predicate: #Predicate { $0.start < e && $0.end > s },
                                            sortBy: [SortDescriptor(\.start)])
        var out = ((try? ctx.fetch(desc)) ?? []).map {
            Span(id: $0.id, modeID: $0.modeID, start: max($0.start, s), end: min($0.end, e), live: false)
        }
        if let since = runningSince, let m = activeModeID {
            let now = Date.now, st = max(since, s)
            if now > st && st < e { out.append(Span(id: UUID(), modeID: m, start: st, end: min(now, e), live: true)) }
        }
        return out
    }

    /// Which block of the day the running one is in its mode: 1 for the first, counting earlier stints of 5 minutes or more.
    static func blockNumber(_ ctx: ModelContext) -> Int {
        guard let m = activeModeID, runningSince != nil else { return 0 }
        return spans(on: .now, ctx).filter { $0.modeID == m && !$0.live && $0.duration >= 300 }.count + 1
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
        if let best = score.max(by: { $0.value < $1.value })?.key, let m = modes.first(where: { $0.id == best }) { return m }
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
        if let b = best { start(b.0.id, ctx); return b.0 }
        return nil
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
        /// The mode's symbol, the next mode's, and which block of the day this is.
        var symbol: String? = nil
        var nextSymbol: String? = nil
        var blockNumber: Int? = nil

        var blockEnd: Date { start.addingTimeInterval(TimeInterval(blockMinutes * 60)) }
    }
    var modeName: String
    var colorHex: String
}

@MainActor
enum LiveActivity {
    static func sync(mode: Mode?, since: Date?, block: Int, number: Int? = nil, next: Mode? = nil, askAt: Date? = nil, stopAt: Date? = nil) {
        guard ActivityAuthorizationInfo().areActivitiesEnabled else { return }
        let name = mode?.name, hex = mode?.colorHex
        let nextID = next?.id, nextName = next?.name, nextHex = next?.colorHex
        let symbol = mode?.shownSymbol, nextSymbol = next?.shownSymbol
        Task {
            let current = Activity<ClockAttributes>.activities
            guard let since, let name, let hex else {
                for a in current { await a.end(nil, dismissalPolicy: .immediate) }
                return
            }
            let state = ClockAttributes.ContentState(start: since, blockMinutes: block,
                                                     nextID: nextID, nextName: nextName, nextHex: nextHex, stopAt: stopAt,
                                                     symbol: symbol, nextSymbol: nextSymbol, blockNumber: number)
            if let a = current.first, a.attributes.modeName == name {
                await a.update(ActivityContent(state: state, staleDate: askAt))
                return
            }
            for a in current { await a.end(nil, dismissalPolicy: .immediate) }
            _ = try? Activity.request(attributes: ClockAttributes(modeName: name, colorHex: hex),
                                      content: ActivityContent(state: state, staleDate: askAt))
        }
    }
}
