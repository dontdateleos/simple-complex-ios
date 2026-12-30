import Foundation
import SwiftData
import WatchConnectivity

/// The phone's side of the watch app: sends modes and the clock whenever they change, and does what the watch asks.
@MainActor
final class WatchLink: NSObject, WCSessionDelegate {
    static let shared = WatchLink()
    private var session: WCSession? { WCSession.isSupported() ? WCSession.default : nil }

    /// Every change to the clock, wherever it came from, ends here: tell the watch, the open screen and the notifications.
    static let clockChanged = Notification.Name("sc.clockChanged")

    func activate() {
        Clock.settleCalendar = { ctx, now in _ = CalendarSwitch.settle(ctx, now: now) }
        Clock.onChange = {
            WatchLink.shared.push()
            NotificationCenter.default.post(name: WatchLink.clockChanged, object: nil)
            let ctx = ModelContext(Store.container)
            Nudges.scheduleBlock(ctx)
            Nudges.scheduleStill(ctx)
            Nudges.scheduleRules(ctx)
            #if QUIET_APPS
            QuietApps.apply()
            #endif
        }
        guard let session else { return }
        session.delegate = self
        session.activate()
    }

    func state() -> WatchState {
        let ctx = ModelContext(Store.container)
        let totals = Clock.totals(on: .now, ctx)
        let modes = Store.modes(ctx)
        let hex = Dictionary(Store.everyMode(ctx).map { ($0.id, $0.colorHex) }, uniquingKeysWith: { a, _ in a })
        return WatchState(
            modes: modes.map { .init(id: $0.id, name: $0.name, hex: $0.colorHex, progress: min((totals[$0.id] ?? 0) / Clock.goal(for: $0), 1),
                                     seconds: totals[$0.id] ?? 0, goal: Clock.goal(for: $0)) },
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

    /// Do what the watch asked, at the moment it was tapped: out of range, the message can arrive much later.
    static func perform(_ cmd: String, id: UUID?, tapped: Date?, _ ctx: ModelContext) {
        let at = min(tapped ?? .now, .now)
        // The clock has changed since that tap, so it's out of date.
        if let last = Clock.changedAt, at < last.addingTimeInterval(-2) { return }
        // Counted from the tap, so a second tap waiting behind this one still goes through.
        defer { Clock.changedAt = at }
        if cmd == "toggle" { Clock.flip(ctx, at: at); return } // A watch app from before Start and Pause were separate.
        Clock.settle(ctx, now: at, stopping: cmd == "pause")
        defer { Clock.lastActive = max(Clock.lastActive ?? at, at) }
        switch cmd {
        case "start":
            guard let id, Store.mode(id, ctx) != nil else { return }
            // Not over time that's already logged.
            let from = Clock.isRunning ? at : max(at, min(Clock.lastSessionEnd(ctx) ?? at, .now))
            Clock.start(id, ctx, from: from)
        case "pause":
            Clock.stop(ctx, at: at)
        default: return
        }
    }

    private func perform(_ cmd: String?, _ id: String?, _ at: Double?) {
        let ctx = ModelContext(Store.container)
        Self.perform(cmd ?? "", id: id.flatMap(UUID.init(uuidString:)), tapped: at.map(Date.init(timeIntervalSince1970:)), ctx)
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
        let cmd = message["cmd"] as? String, id = message["id"] as? String, at = message["at"] as? Double
        Task { @MainActor in
            self.perform(cmd, id, at)
            let data = (try? JSONEncoder().encode(self.state())) ?? Data()
            replyHandler(["state": data])
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        let cmd = userInfo["cmd"] as? String, id = userInfo["id"] as? String, at = userInfo["at"] as? Double
        Task { @MainActor in self.perform(cmd, id, at) }
    }
}
