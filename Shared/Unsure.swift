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

    /// Your answer. Yes keeps the time, or adds it; no leaves it out.
    static func answer(_ u: Unsure, yes: Bool, _ ctx: ModelContext) {
        unsure.removeAll { $0.id == u.id }
        if yes && !u.counted {
            save(u.pieces.map { ($0.project, $0.start, $0.end) }, in: u.mode, ctx)
        } else if !yes && u.counted {
            let id = u.mode, from = u.from, to = u.to
            let saved = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.modeID == id && $0.end > from && $0.start < to }))) ?? []
            for s in saved {
                if s.start >= from.addingTimeInterval(-1) { ctx.delete(s) } else { s.end = from }
            }
            try? ctx.save()
        }
        changed(ctx)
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
