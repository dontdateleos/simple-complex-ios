import Foundation
import SwiftUI

/// What the phone tells the watch: the modes with today's rings, the clock, and today's ribbon.
struct WatchState: Codable, Equatable {
    struct Mode: Codable, Equatable, Identifiable {
        var id: UUID
        var name: String
        var hex: String
        /// Today's ring, 0…1, toward the mode's target or the block.
        var progress: Double
        /// Today's time and what the ring fills toward, so the watch can keep it moving. Missing from an older phone app.
        var seconds: Double? = nil
        var goal: Double? = nil
    }
    struct Stretch: Codable, Equatable {
        var hex: String
        var start: Date
        var end: Date
    }

    var modes: [Mode] = []
    var active: UUID?
    var since: Date?
    var block: Int = 60
    var ribbon: [Stretch] = []
    var sent = Date.now

    var current: Mode? { modes.first { $0.id == active } ?? modes.first }
    var blockEnd: Date? { since?.addingTimeInterval(TimeInterval(block * 60)) }

    /// Time since the phone last said, today only, when the clock is running.
    private func extra(at now: Date) -> TimeInterval {
        guard let since else { return 0 }
        return max(now.timeIntervalSince(max(since, sent, Calendar.current.startOfDay(for: now))), 0)
    }

    private func isToday(_ now: Date) -> Bool { Calendar.current.isDate(sent, inSameDayAs: now) }

    /// A mode's ring at this moment. A new day starts empty, even before the phone has been heard from.
    func progress(_ m: Mode, at now: Date = .now) -> Double {
        guard let seconds = m.seconds, let goal = m.goal, goal > 0 else { return isToday(now) ? m.progress : 0 }
        return min(((isToday(now) ? seconds : 0) + (m.id == active ? extra(at: now) : 0)) / goal, 1)
    }

    /// The ribbon at this moment: the running stretch carries on, and yesterday's are gone.
    func stretches(at now: Date = .now) -> [Stretch] {
        let day = Calendar.current.startOfDay(for: now)
        var out = ribbon.filter { $0.end > day }.map { Stretch(hex: $0.hex, start: max($0.start, day), end: $0.end) }
        if let since, let hex = current?.hex, now > sent {
            // The phone's last stretch is the running one if it reaches past the clock's start.
            if let last = out.last, last.end > since, last.hex == hex { out[out.count - 1].end = now }
            else { out.append(Stretch(hex: hex, start: max(since, day), end: now)) }
        }
        return out
    }

    static let group = "group.com.jordandf.simplecomplex"
    private static let key = "watch.state"

    /// The last state the watch heard, kept for the complications.
    static var saved: WatchState {
        get {
            guard let data = UserDefaults(suiteName: group)?.data(forKey: key) else { return WatchState() }
            return (try? JSONDecoder().decode(WatchState.self, from: data)) ?? WatchState()
        }
        set { UserDefaults(suiteName: group)?.set(try? JSONEncoder().encode(newValue), forKey: key) }
    }
}

extension Color {
    /// "#RRGGBB" without UIKit, for the watch.
    init(watchHex hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        self.init(red: Double((v >> 16) & 0xFF) / 255, green: Double((v >> 8) & 0xFF) / 255, blue: Double(v & 0xFF) / 255)
    }

    /// Ink or white, whichever reads on this mode colour.
    /// Dark mode colours vanish on a black watch face; lift them a little.
    init(watchRing hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        let r = Double((v >> 16) & 0xFF), g = Double((v >> 8) & 0xFF), b = Double(v & 0xFF)
        let lum = 0.299 * r + 0.587 * g + 0.114 * b
        let lift = lum < 90 ? 0.45 : 0
        self.init(red: (r + (255 - r) * lift) / 255, green: (g + (255 - g) * lift) / 255, blue: (b + (255 - b) * lift) / 255)
    }
}
