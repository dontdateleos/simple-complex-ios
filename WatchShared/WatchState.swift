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
        /// Drawn in the dot. Missing from an older phone app, so optional.
        var symbol: String? = nil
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
    init(watchOn hex: String) {
        var s = hex
        if s.hasPrefix("#") { s.removeFirst() }
        let v = UInt64(s, radix: 16) ?? 0
        let lum = 0.299 * Double((v >> 16) & 0xFF) + 0.587 * Double((v >> 8) & 0xFF) + 0.114 * Double(v & 0xFF)
        self = lum > 160 ? Color(watchHex: "#1D1C1A") : .white
    }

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
