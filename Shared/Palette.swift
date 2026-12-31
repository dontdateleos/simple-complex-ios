import SwiftUI
import UIKit

extension Color {
    init(hex: String) {
        self.init(uiColor: UIColor(hex: hex))
    }

    /// Warm paper in light mode, near-black in dark mode.
    static let paper = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#131211") : UIColor(hex: "#F5F1EA") })
    static let card = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#1F1D1B") : UIColor(hex: "#EBE5DA") })
    static let line = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#2B2926") : UIColor(hex: "#E3DDD2") })
    static let ink = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#F2EEE8") : UIColor(hex: "#1D1C1A") })
    static let mute = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#A39E95") : UIColor(hex: "#69645C") })
}

extension UIColor {
    convenience init(hex: String) {
        var s = hex.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0
        Scanner(string: s).scanHexInt64(&v)
        let r = CGFloat((v >> 16) & 0xFF) / 255, g = CGFloat((v >> 8) & 0xFF) / 255, b = CGFloat(v & 0xFF) / 255
        self.init(red: r, green: g, blue: b, alpha: 1)
    }
}

enum Palette {
    /// The studio's orange, the same in every Thinkswim app. Words on it are ink, never white.
    static let orange = "#FF5A1F"
    /// Admin's colour until December 2026: a mode still on it moves to the orange once.
    static let salmon = "#E6987A"

    /// The four the app starts with, then eight in the same dusty, paper-friendly tone.
    static let swatches = ["#4A4744", "#2626D1", orange, "#C5CDC5", "#2E6B4F", "#D2667A",
                           "#DDAA3A", "#B3A6E6", "#9CC3E6", "#B8532F", "#5A2D50", "#8E9A5B"]

    /// Colours from the first palette that read too close to another (Purple, Blue, Black).
    /// Modes on them move once to the nearest of the eight new colours.
    static let retired: Set<String> = ["#6B4FD8", "#2F7FBF", "#111111"]

    static func nearestNew(to hex: String) -> String {
        func rgb(_ h: String) -> (Double, Double, Double) {
            var s = h; if s.hasPrefix("#") { s.removeFirst() }
            var v: UInt64 = 0; Scanner(string: s).scanHexInt64(&v)
            return (Double((v >> 16) & 0xFF), Double((v >> 8) & 0xFF), Double(v & 0xFF))
        }
        let a = rgb(hex)
        return swatches.dropFirst(4).min { x, y in
            let p = rgb(x), q = rgb(y)
            return pow(p.0 - a.0, 2) + pow(p.1 - a.1, 2) + pow(p.2 - a.2, 2) < pow(q.0 - a.0, 2) + pow(q.1 - a.1, 2) + pow(q.2 - a.2, 2)
        } ?? swatches[0]
    }

    static func isLight(_ hex: String) -> Bool {
        var s = hex; if s.hasPrefix("#") { s.removeFirst() }
        // ink reads twice as well as white on the orange, though the sum below says otherwise
        if s.uppercased() == orange.dropFirst() { return true }
        var v: UInt64 = 0; Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF), g = Double((v >> 8) & 0xFF), b = Double(v & 0xFF)
        return 0.299 * r + 0.587 * g + 0.114 * b > 130
    }

    /// A project's shade of its mode colour: the first is the colour itself, later ones step lighter (or darker, on light colours).
    /// Nil is time with no project, faded toward the background.
    static func shade(_ hex: String, _ index: Int?) -> Color {
        guard let index else { return dot(hex).mix(with: .paper, by: 0.7) }
        let toward = isLight(hex) ? Color(hex: "#1D1C1A") : Color(hex: "#F5F1EA")
        return dot(hex).mix(with: toward, by: [0, 0.42, 0.22, 0.6][index % 4])
    }

    /// A mode's colour for a dot or a bar on the paper. In dark mode a dark one (Work's grey, Build's blue) is
    /// lifted toward white, or it disappears into the page.
    static func dot(_ hex: String) -> Color {
        guard !isLight(hex) else { return Color(hex: hex) }
        return Color(uiColor: UIColor { t in
            let base = UIColor(hex: hex)
            guard t.userInterfaceStyle == .dark else { return base }
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0
            base.getRed(&r, green: &g, blue: &b, alpha: nil)
            let up = { (v: CGFloat) in v + (1 - v) * 0.45 }
            return UIColor(red: up(r), green: up(g), blue: up(b), alpha: 1)
        })
    }

    /// Text colour that reads on top of a mode colour.
    static func on(_ hex: String) -> Color { isLight(hex) ? Color(hex: "#1D1C1A") : .white }

    /// Behind a label or button on a mode colour: away from the text's colour, so small words read on every swatch.
    static func pill(_ hex: String) -> Color { isLight(hex) ? .white.opacity(0.22) : .black.opacity(0.18) }

    /// What VoiceOver calls a colour.
    static func name(_ hex: String) -> String {
        let names = ["Charcoal", "Blue", "Orange", "Pale sage", "Green", "Pink", "Mustard", "Lavender", "Sky blue", "Rust", "Plum", "Olive"]
        return zip(swatches, names).first { $0.0 == hex.uppercased() }?.1 ?? "Your own colour"
    }

    /// The drifting blob: a touch lighter than the mode colour (or darker, on light colours).
    static func tint(_ hex: String) -> Color {
        isLight(hex) ? Color(hex: hex).mix(with: .black, by: 0.09) : Color(hex: hex).mix(with: .white, by: 0.15)
    }
}

/// "45m", "1h 05m", "<1m"
func fmt(_ t: TimeInterval) -> String {
    let m = Int((t / 60).rounded())
    if m < 1 { return "<1m" }
    if m < 60 { return "\(m)m" }
    let h = m / 60, r = m % 60
    return r == 0 ? "\(h)h" : "\(h)h " + String(format: "%02dm", r)
}

/// "34:12" or "1:04:09"
func clockText(_ t: TimeInterval) -> String {
    let s = max(0, Int(t))
    let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, sec) : String(format: "%d:%02d", m, sec)
}
