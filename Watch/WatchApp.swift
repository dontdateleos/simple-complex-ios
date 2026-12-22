import SwiftUI
import WatchConnectivity
import WidgetKit

@main
struct SimpleComplexWatchApp: App {
    @State private var model = WatchModel.shared

    var body: some Scene {
        WindowGroup {
            WatchHome().environment(model)
        }
    }
}

/// The watch's copy of the clock, kept in step with the phone.
@MainActor
@Observable
final class WatchModel: NSObject, WCSessionDelegate {
    static let shared = WatchModel()
    var state = WatchState.saved
    var reachable = false

    override init() {
        super.init()
        #if DEBUG
        // Screenshots only: a made-up day, and no phone to correct it.
        if ProcessInfo.processInfo.arguments.contains("-shotWatch") {
            let modes: [WatchState.Mode] = [
                .init(id: UUID(), name: "Work", hex: "#4A4744", progress: 0.8, symbol: "laptop"),
                .init(id: UUID(), name: "Build", hex: "#2626D1", progress: 0.6, symbol: "hammer"),
                .init(id: UUID(), name: "Admin", hex: "#E6987A", progress: 0.3, symbol: "envelope"),
                .init(id: UUID(), name: "Off", hex: "#C5CDC5", progress: 0.5, symbol: "chair"),
            ]
            state = WatchState(modes: modes, active: modes[1].id, since: .now.addingTimeInterval(-2530))
            return
        }
        #endif
        if WCSession.isSupported() {
            WCSession.default.delegate = self
            WCSession.default.activate()
        }
    }

    func take(_ data: Data?) {
        guard let data, let s = try? JSONDecoder().decode(WatchState.self, from: data) else { return }
        state = s
        WatchState.saved = s
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Ask the phone to switch or start/pause. Shown straight away; the phone's answer corrects it.
    func send(_ cmd: String, id: UUID? = nil) {
        var guess = state
        if cmd == "start", let id { guess.active = id; if guess.since == nil || state.active != id { guess.since = .now } }
        if cmd == "toggle" { guess.since = state.since == nil ? .now : nil }
        state = guess
        WatchState.saved = guess
        WidgetCenter.shared.reloadAllTimelines()

        let msg: [String: Any] = ["cmd": cmd, "id": id?.uuidString ?? ""]
        let session = WCSession.default
        if session.isReachable {
            session.sendMessage(msg, replyHandler: { reply in
                let data = reply["state"] as? Data
                Task { @MainActor in WatchModel.shared.take(data) }
            }, errorHandler: { _ in session.transferUserInfo(msg) })
        } else {
            session.transferUserInfo(msg)
        }
    }

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        let data = session.receivedApplicationContext["state"] as? Data
        let r = session.isReachable
        Task { @MainActor in self.reachable = r; self.take(data) }
    }

    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        let r = session.isReachable
        Task { @MainActor in self.reachable = r }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        let data = applicationContext["state"] as? Data
        Task { @MainActor in self.take(data) }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let data = userInfo["state"] as? Data
        Task { @MainActor in self.take(data) }
    }
}

/// Mode dots to tap, the running time, and play or pause.
struct WatchHome: View {
    @Environment(WatchModel.self) private var model

    var body: some View {
        let s = model.state
        NavigationStack {
            ScrollView {
                VStack(spacing: 8) {
                    HStack {
                        Text(s.current?.name ?? "simple complex")
                            .font(.headline)
                            .foregroundStyle(Color(watchRing: s.current?.hex ?? "#9CA0FF"))
                        Spacer()
                        if let since = s.since {
                            Text(since, style: .timer).monospacedDigit().font(.headline)
                        }
                    }
                    if s.modes.isEmpty {
                        Text("Open simple complex on your iPhone once to bring your modes here.")
                            .font(.footnote).foregroundStyle(.secondary).padding(.top, 8)
                    } else {
                        LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 6) {
                            ForEach(s.modes) { m in dot(m, active: m.id == s.current?.id) }
                        }
                        Button { model.send("toggle") } label: {
                            Label(s.since == nil ? "Start" : "Pause", systemImage: s.since == nil ? "play.fill" : "pause.fill")
                                .frame(maxWidth: .infinity)
                        }
                        .tint(Color(watchRing: s.current?.hex ?? "#9CA0FF"))
                        .padding(.top, 4)
                    }
                }
                .padding(.horizontal, 4)
            }
        }
    }

    private func dot(_ m: WatchState.Mode, active: Bool) -> some View {
        let ring = Color(watchRing: m.hex)
        return Button { model.send("start", id: m.id) } label: {
            VStack(spacing: 2) {
                ZStack {
                    RoughCircle(seed: m.id.seed, line: 0).rotation(.degrees(-90)).stroke(ring.opacity(0.3), lineWidth: 4)
                    RoughCircle(seed: m.id.seed, line: 0).trim(from: 0, to: m.progress)
                        .stroke(ring, style: StrokeStyle(lineWidth: 4, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                    RoughCircle().fill(active ? Color.white : Color(watchHex: m.hex)).padding(7)
                    if let sym = m.symbol {
                        SymbolShape(name: sym)
                            .fill(active ? Color(watchHex: "#1D1C1A") : Color(watchOn: m.hex))
                            .frame(width: 22, height: 22)
                    }
                }
                .frame(width: 50, height: 50)
                Text(m.name).font(.caption2).fontWeight(active ? .bold : .regular).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(m.name)
        .accessibilityAddTraits(active ? .isSelected : [])
    }
}
