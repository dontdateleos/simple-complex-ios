import Foundation
import SwiftData
import WatchConnectivity

/// The phone's side of the watch app: sends modes and the clock whenever they change, and does what the watch asks.
@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    func activate() {
        guard let session else { return }
        session.delegate = self
        session.activate()
        Clock.onChange = { WatchLink.shared.push() }
    }

    func state() -> WatchState {
        let ctx = ModelContext(Store.container)
        let totals = Clock.totals(on: .now, ctx)
        let modes = Store.modes(ctx)
        let hex = Dictionary(uniqueKeysWithValues: modes.map { ($0.id, $0.colorHex) })
        return WatchState(
            modes: modes.map { .init(id: $0.id, name: $0.name, hex: $0.colorHex, progress: min((totals[$0.id] ?? 0) / Clock.goal(for: $0), 1), symbol: $0.shownSymbol) },
            active: Clock.activeModeID,
            since: Clock.runningSince,
            block: Clock.blockMinutes,
            ribbon: Clock.spans(on: .now, ctx).map { .init(hex: hex[$0.modeID] ?? "#9A958D", start: $0.start, end: $0.end) })
    }

    func push() {
        guard let session, session.activationState == .activated, session.isPaired, session.isWatchAppInstalled,
              let data = try? JSONEncoder().encode(state()) else { return }
        try? session.updateApplicationContext(["state": data])
        if session.isComplicationEnabled && session.remainingComplicationUserInfoTransfers > 0 {
            session.transferCurrentComplicationUserInfo(["state": data])
        }
    }

    private func perform(_ msg: [String: Any]) {
        let ctx = ModelContext(Store.container)
        switch msg["cmd"] as? String {
        case "start": if let id = (msg["id"] as? String).flatMap(UUID.init(uuidString:)) { Clock.start(id, ctx) }
        case "toggle": Clock.toggle(ctx)
        default: break
        }
        Nudges.reschedule(ctx)
        push()
    }

    // MARK: WCSessionDelegate

    nonisolated func session(_ session: WCSession, activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor in self.push() }
    }
    nonisolated func sessionDidBecomeInactive(_ session: WCSession) {}
    nonisolated func sessionDidDeactivate(_ session: WCSession) { session.activate() }

    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any], replyHandler: @escaping ([String: Any]) -> Void) {
        let cmd = message["cmd"] as? String, id = message["id"] as? String
        Task { @MainActor in
            self.perform(["cmd": cmd ?? "", "id": id ?? ""])
            let data = (try? JSONEncoder().encode(self.state())) ?? Data()
            replyHandler(["state": data])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let cmd = userInfo["cmd"] as? String, id = userInfo["id"] as? String
        Task { @MainActor in self.perform(["cmd": cmd ?? "", "id": id ?? ""]) }
    }
}
