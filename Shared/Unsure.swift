import Foundation
import SwiftData

/// A stretch the clock ran with nobody touching it. It's kept, with its projects, until you say whether it counts,
/// so a clock the app stopped by itself never loses time.
struct Unsure: Codable, Identifiable, Equatable {
    struct Piece: Codable, Equatable {
        var project: UUID?
        var start: Date
        var end: Date
    }

    var id = UUID()
    var mode: UUID
    var pieces: [Piece]
    /// Already in your history (you pressed Pause yourself), or left out (the app stopped the clock).
    var counted: Bool
    /// A calendar event ended first, and you paused later: this is the time between. Optional, as older saves don't have it.
    var afterEvent: Bool? = nil

    /// Your last tap, and when the clock was stopped.
    var from: Date { pieces.first?.start ?? .now }
    var to: Date { pieces.last?.end ?? .now }
}

extension Clock {
    /// The stretches still to ask about, oldest first. After a week the question is dropped.
    static var unsure: [Unsure] {
        get {
            let all = Store.defaults.data(forKey: "clock.unsure").flatMap { try? JSONDecoder().decode([Unsure].self, from: $0) } ?? []
            return all.filter { $0.to > Date.now.addingTimeInterval(-7 * 86400) }
        }
        set { Store.defaults.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: "clock.unsure") }
    }

    /// The saved sessions this is about, as Pause left them. One you've corrected since no longer matches and is left alone.
    private static func matches(_ u: Unsure, _ ctx: ModelContext) -> [Session] {
        let id = u.mode, from = u.from, to = u.to
        let near = { (a: Date, b: Date) in abs(a.timeIntervalSince(b)) < 1 }
        let cal = Calendar.current
        let midnight = { (d: Date) in near(d, cal.startOfDay(for: d.addingTimeInterval(1))) }
        return ((try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.modeID == id && $0.end > from && $0.start < to }))) ?? [])
            .filter { s in
                (s.start <= from.addingTimeInterval(1) || midnight(s.start) || u.pieces.contains { near($0.start, s.start) })
                    && (midnight(s.end) || u.pieces.contains { near($0.end, s.end) })
            }
    }

    /// What's left to add: the stretch without any time you've filled in since.
    private static func missing(_ u: Unsure, _ ctx: ModelContext) -> [(project: UUID?, start: Date, end: Date)] {
        let from = u.from, to = u.to
        let filled = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.end > from && $0.start < to },
                                                              sortBy: [SortDescriptor(\.start)]))) ?? []
        var out: [(project: UUID?, start: Date, end: Date)] = []
        for p in u.pieces {
            var a = p.start
            for s in filled where s.end > a && s.start < p.end {
                if s.start > a { out.append((p.project, a, s.start)) }
                a = max(a, s.end)
            }
            if a < p.end { out.append((p.project, a, p.end)) }
        }
        return out.filter { $0.end.timeIntervalSince($0.start) >= 30 }
    }

    /// Whether there's still something to ask. Not once you've corrected or filled that time by hand.
    static func stands(_ u: Unsure, _ ctx: ModelContext) -> Bool {
        u.counted ? !matches(u, ctx).isEmpty : !missing(u, ctx).isEmpty
    }

    /// Your answer. Yes keeps the time, or adds it; no leaves it out. Returns what takes the answer back.
    @discardableResult
    static func answer(_ u: Unsure, yes: Bool, _ ctx: ModelContext, now: Date = .now) -> () -> Void {
        unsure.removeAll { $0.id == u.id }
        var undo: [() -> Void] = []
        if yes && !u.counted {
            save(missing(u, ctx), in: u.mode, ctx)
            // You were there all along, and the app only just stopped the clock: it carries on. Not when you paused it yourself.
            let to = u.to
            let since = (try? ctx.fetchCount(FetchDescriptor<Session>(predicate: #Predicate { $0.end > to }))) ?? 0
            if u.afterEvent != true && !isRunning && since == 0 && now.timeIntervalSince(to) < 15 * 60 {
                touch()
                start(u.mode, ctx, from: to)
            }
        } else if !yes && u.counted {
            let from = u.from
            for s in matches(u, ctx) {
                let mode = s.modeID, start = s.start, end = s.end, project = s.projectID, id = s.id
                if start >= from.addingTimeInterval(-1) {
                    ctx.delete(s)
                    undo.append { ctx.insert(Session(modeID: mode, start: start, end: end, projectID: project)) }
                } else {
                    s.end = from
                    undo.append {
                        (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.id == id })))?.first?.end = end
                    }
                }
            }
            try? ctx.save()
        }
        changed(ctx)
        return {
            undo.forEach { $0() }
            try? ctx.save()
            unsure.append(u)
            changed(ctx)
        }
    }
}

extension Span {
    /// Two phones on one iCloud can both log the same hours. This gives every moment to one stretch, the one that
    /// started last, so nothing is counted twice. Stretches that don't overlap come back as they were.
    static func flat(_ spans: [Span]) -> [Span] {
        let list = spans.sorted { ($0.start, $0.end, $0.id.uuidString) < ($1.start, $1.end, $1.id.uuidString) }
        var out: [Span] = []
        var i = 0
        while i < list.count {
            // A run of stretches that overlap each other.
            var j = i + 1, end = list[i].end
            while j < list.count, list[j].start < end { end = max(end, list[j].end); j += 1 }
            if j == i + 1 { out.append(list[i]) } else { out += carve(Array(list[i..<j])) }
            i = j
        }
        return out
    }

    private static func carve(_ run: [Span]) -> [Span] {
        let cuts = Set(run.flatMap { [$0.start, $0.end] }).sorted()
        var out: [Span] = []
        var owner: UUID?
        var used = Set<UUID>()
        for (a, b) in zip(cuts, cuts.dropFirst()) {
            // `run` is in order of start, so the last one covering this moment is the one that started last.
            guard let s = run.last(where: { $0.start <= a && $0.end >= b }) else { owner = nil; continue }
            if owner == s.id, let last = out.popLast() {
                out.append(Span(id: last.id, modeID: s.modeID, start: last.start, end: b, live: s.live, projectID: s.projectID))
            } else {
                out.append(Span(id: used.insert(s.id).inserted ? s.id : UUID(), modeID: s.modeID, start: a, end: b, live: s.live, projectID: s.projectID))
            }
            owner = s.id
        }
        return out
    }
}
