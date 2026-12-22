import SwiftUI
import WidgetKit
import AppIntents

// The mode outside the app: what the widget and the Live Activity draw. It lives in Shared so
// screenshot mode can photograph it (App/GlanceGallery.swift).

struct ModeSnapshot: Hashable {
    let id: UUID
    let name: String
    let hex: String
    let progress: Double
    var symbol: String? = nil
}

struct ModeEntry: TimelineEntry {
    let date: Date
    let current: ModeSnapshot?
    let runningSince: Date?
    let today: TimeInterval
    let modes: [ModeSnapshot]
}

/// The big, faint symbol behind a mode's name. Nothing for a mode without a symbol.
struct GhostSymbol: View {
    let symbol: String?
    let on: Color
    let size: CGFloat

    var body: some View {
        if let symbol {
            SymbolShape(name: symbol)
                .fill(on.opacity(0.16))
                .frame(width: size, height: size)
                .rotationEffect(.degrees(-8))
                .accessibilityHidden(true)
        }
    }
}

/// The widget's fill: the mode colour with its symbol above the button, clear of the time and the tiles.
struct ModeFlood: View {
    let current: ModeSnapshot?
    let medium: Bool

    var body: some View {
        let hex = current?.hex ?? "#2626D1"
        GeometryReader { g in
            Color(hex: hex)
            GhostSymbol(symbol: current?.symbol, on: Palette.on(hex), size: g.size.height * 0.6)
                .position(x: g.size.width * (medium ? 0.36 : 0.74), y: g.size.height * 0.37)
        }
        .clipped()
    }
}

/// Small: the mode, its time, and play in a ring. Medium adds a tile per mode to switch.
struct ModeWidgetView: View {
    let entry: ModeEntry
    let medium: Bool
    @Environment(\.widgetRenderingMode) private var rendering

    var body: some View {
        let on = Palette.on(entry.current?.hex ?? "#2626D1")
        Group {
            if medium {
                HStack(spacing: 14) {
                    small(on: on)
                    LazyVGrid(columns: [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)], spacing: 8) {
                        ForEach(entry.modes.prefix(4), id: \.id) { tile($0, on: on) }
                    }
                    .frame(width: 148)
                }
            } else {
                small(on: on)
            }
        }
        .foregroundStyle(on)
    }

    private func small(on: Color) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(entry.current?.name ?? "")
                .font(.system(size: 28, weight: .heavy))
                .tracking(-1)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Spacer(minLength: 4)
            HStack(alignment: .bottom) {
                if let since = entry.runningSince {
                    Text(since, style: .timer).font(.title2.weight(.semibold)).monospacedDigit()
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        Text(fmt(entry.today)).font(.title2.weight(.semibold)).monospacedDigit()
                        Text("today").font(.caption).opacity(0.85)
                    }
                }
                Spacer(minLength: 4)
                Button(intent: ToggleClockIntent()) {
                    ZStack {
                        if let c = entry.current {
                            RoughCircle(seed: c.id.seed, line: 0).rotation(.degrees(-90)).stroke(on.opacity(0.25), lineWidth: 2.5)
                            RoughCircle(seed: c.id.seed, line: 0).trim(from: 0, to: c.progress)
                                .stroke(on, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
                                .rotationEffect(.degrees(-90))
                        }
                        Image(systemName: entry.runningSince == nil ? "play" : "pause.fill")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(width: 32, height: 32)
                            .background(on.opacity(0.18), in: RoughCircle())
                    }
                    .frame(width: 42, height: 42)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.runningSince == nil ? "Start" : "Pause")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func tile(_ m: ModeSnapshot, on: Color) -> some View {
        let active = m.id == entry.current?.id
        // Tinted and clear Home Screens flatten every colour into one, which would hide the symbol.
        let full = rendering == .fullColor
        let shape = RoundedRectangle(cornerRadius: 14)
        return Button(intent: StartModeIntent(mode: ModeEntity(id: m.id, name: m.name, colorHex: m.hex))) {
            VStack(spacing: 3) {
                ModeGlyph(symbol: m.symbol, size: 24)
                Text(m.name).font(.caption2.weight(active ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .padding(.horizontal, 4)
            .frame(maxWidth: .infinity, minHeight: 56)
            .foregroundStyle(full ? Palette.on(m.hex) : on)
            .background(full ? Color(hex: m.hex) : on.opacity(0.15), in: shape)
            .overlay(shape.strokeBorder(on.opacity(active ? 1 : 0.25), lineWidth: active ? 2.5 : 1))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(m.name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}

/// A mode's symbol at a small size, or a plain disc when it has none.
struct ModeGlyph: View {
    let symbol: String?
    let size: CGFloat

    var body: some View {
        Group {
            if let symbol { SymbolShape(name: symbol).fill() } else { RoughCircle().fill().padding(size * 0.2) }
        }
        .frame(width: size, height: size)
    }
}

// MARK: - Live Activity

/// The block as a ring that fills on its own until the block runs out.
struct BlockRing: View {
    let state: ClockAttributes.ContentState
    let color: Color

    var body: some View {
        ProgressView(timerInterval: state.start...max(state.blockEnd, state.start.addingTimeInterval(60)), countsDown: false) {
            EmptyView()
        } currentValueLabel: {
            EmptyView()
        }
        .progressViewStyle(.circular)
        .tint(color)
    }
}

/// Pause, inside the block's ring.
struct PauseButton: View {
    let state: ClockAttributes.ContentState
    let on: Color

    var body: some View {
        Button(intent: ToggleClockIntent()) {
            ZStack {
                BlockRing(state: state, color: on)
                Image(systemName: "pause.fill").font(.system(size: 14))
                    .frame(width: 32, height: 32)
                    .background(on.opacity(0.18), in: RoughCircle())
            }
            .frame(width: 46, height: 46)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Pause")
    }
}

/// "Switch to Admin": the end-of-block nudge, right on the Lock Screen and in the Dynamic Island.
struct SwitchButton: View {
    let state: ClockAttributes.ContentState
    let on: Color

    var body: some View {
        if let id = state.nextID, let name = state.nextName {
            Button(intent: StartModeIntent(mode: ModeEntity(id: id, name: name, colorHex: state.nextHex ?? "#2626D1"))) {
                HStack(spacing: 7) {
                    if let sym = state.nextSymbol {
                        ModeGlyph(symbol: sym, size: 18)
                    } else {
                        RoughCircle().fill(Color(hex: state.nextHex ?? "#2626D1")).frame(width: 12, height: 12)
                            .overlay(RoughCircle().stroke(on.opacity(0.5), lineWidth: 1))
                    }
                    Text("Switch to \(name)").font(.subheadline.weight(.semibold)).lineLimit(1)
                }
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(on.opacity(0.18), in: Capsule())
            }
            .buttonStyle(.plain)
        }
    }
}

/// The Lock Screen card while the clock runs.
struct ClockCard: View {
    let name: String
    let state: ClockAttributes.ContentState
    let on: Color

    var body: some View {
        // The Lock Screen cuts a card off at 160 points, so keep this under.
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).font(.system(size: 22, weight: .heavy)).tracking(-1).lineLimit(1)
                    Text(state.start, style: .timer)
                        .font(.system(size: 32, weight: .semibold)).tracking(-1)
                        .monospacedDigit()
                    Text(caption)
                        .font(.caption2.weight(.semibold)).tracking(2).textCase(.uppercase)
                        .opacity(0.85)
                        .padding(.top, 2)
                }
                Spacer(minLength: 0)
                PauseButton(state: state, on: on)
            }
            SwitchButton(state: state, on: on)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 14)
        .background(alignment: .trailing) {
            GhostSymbol(symbol: state.symbol, on: on, size: 150).padding(.trailing, 58)
        }
        .foregroundStyle(on)
    }

    private var caption: String {
        let of = "of \(state.blockMinutes)m"
        guard let n = state.blockNumber, n > 0 else { return "\(of) block" }
        return "Block \(String(format: "%02d", n)) · \(of)"
    }
}

/// The small mark at the left of the Dynamic Island: the symbol, or the block's ring for a mode without one.
struct IslandMark: View {
    let state: ClockAttributes.ContentState
    let color: Color
    var size: CGFloat = 20

    var body: some View {
        if let sym = state.symbol {
            SymbolShape(name: sym).fill(color).frame(width: size, height: size)
        } else {
            BlockRing(state: state, color: color).frame(width: size - 2, height: size - 2)
        }
    }
}
