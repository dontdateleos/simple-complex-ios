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
    static let mute = Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? UIColor(hex: "#A39E95") : UIColor(hex: "#6F6A62") })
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
    static let swatches = ["#4A4744", "#2626D1", "#E6987A", "#C5CDC5", "#1F8A70", "#D94F70",
                           "#E0B43A", "#6B4FD8", "#2F7FBF", "#A0522D", "#111111", "#7FB7A4"]

    static func isLight(_ hex: String) -> Bool {
        var s = hex; if s.hasPrefix("#") { s.removeFirst() }
        var v: UInt64 = 0; Scanner(string: s).scanHexInt64(&v)
        let r = Double((v >> 16) & 0xFF), g = Double((v >> 8) & 0xFF), b = Double(v & 0xFF)
        return 0.299 * r + 0.587 * g + 0.114 * b > 160
    }

    /// Text colour that reads on top of a mode colour.
    static func on(_ hex: String) -> Color { isLight(hex) ? Color(hex: "#1D1C1A") : .white }

    /// The drifting blob: a touch lighter than the mode colour (or darker, on light colours).
    static func tint(_ hex: String) -> Color {
        isLight(hex) ? Color(hex: hex).mix(with: .black, by: 0.06) : Color(hex: hex).mix(with: .white, by: 0.12)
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
