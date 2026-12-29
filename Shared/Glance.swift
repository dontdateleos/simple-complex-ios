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
}

struct ModeEntry: TimelineEntry {
    let date: Date
    let current: ModeSnapshot?
    let runningSince: Date?
    let today: TimeInterval
    let modes: [ModeSnapshot]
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
                // It does what it shows, however old the picture is.
                Group {
                    if entry.runningSince == nil { Button(intent: StartClockIntent()) { playPause(on) } }
                    else { Button(intent: PauseClockIntent()) { playPause(on) } }
                }
                .buttonStyle(.plain)
                .accessibilityLabel(entry.runningSince == nil ? "Start" : "Pause")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private func playPause(_ on: Color) -> some View {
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

    private func tile(_ m: ModeSnapshot, on: Color) -> some View {
        let active = m.id == entry.current?.id
        // Tinted and clear Home Screens flatten every colour into one, which would hide the name.
        let full = rendering == .fullColor
        let shape = RoundedRectangle(cornerRadius: 14)
        return Button(intent: StartModeIntent(mode: ModeEntity(id: m.id, name: m.name, colorHex: m.hex))) {
            Text(m.name).font(.footnote.weight(active ? .bold : .medium)).lineLimit(1).minimumScaleFactor(0.7)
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
        Button(intent: PauseClockIntent()) {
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
                    RoughCircle().fill(Color(hex: state.nextHex ?? "#2626D1")).frame(width: 12, height: 12)
                        .overlay(RoughCircle().stroke(on.opacity(0.5), lineWidth: 1))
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
        .foregroundStyle(on)
    }

    private var caption: String {
        let of = "of \(state.blockMinutes)m"
        guard let n = state.blockNumber, n > 0 else { return "\(of) block" }
        return "Block \(String(format: "%02d", n)) · \(of)"
    }
}
