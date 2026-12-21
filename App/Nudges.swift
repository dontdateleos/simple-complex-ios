import Foundation
import UIKit
import SwiftData
import UserNotifications
import EventKit

/// Notifications that can switch mode from the Lock Screen, without opening the app:
/// - a calendar event that matches a rule starts: "Switch to Work"
/// - the focus block runs out: "Keep going" or "Switch to Admin"
/// Each mode gets its own notification category, so the button can name the mode.
@MainActor
enum Nudges {
    static let center = UNUserNotificationCenter.current()
    private static var d: UserDefaults { Store.defaults }

    /// The end-of-block nudge. On unless turned off in settings.
    static var blockNudge: Bool {
        get { d.object(forKey: "nudge.block") as? Bool ?? true }
        set { d.set(newValue, forKey: "nudge.block"); if !newValue { center.removePendingNotificationRequests(withIdentifiers: ["block"]) } }
    }

    @discardableResult
    static func requestPermission() async -> Bool {
        #if DEBUG
        if Shots.screen != nil { return false }
        #endif
        return (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
    }

    static func allowed() async -> Bool {
        let s = await center.notificationSettings()
        return s.authorizationStatus == .authorized || s.authorizationStatus == .provisional
    }

    /// One category per mode for each kind, so the button reads "Switch to Admin".
    static func registerCategories(_ ctx: ModelContext) {
        var cats = Set<UNNotificationCategory>()
        for m in Store.modes(ctx) {
            let sw = UNNotificationAction(identifier: "switch", title: "Switch to \(m.name)", options: [])
            cats.insert(UNNotificationCategory(identifier: "cal.\(m.id.uuidString)", actions: [sw], intentIdentifiers: []))
            let keep = UNNotificationAction(identifier: "keep", title: "Keep going", options: [])
            let sw2 = UNNotificationAction(identifier: "switch", title: "Switch to \(m.name)", options: [])
            cats.insert(UNNotificationCategory(identifier: "block.\(m.id.uuidString)", actions: [keep, sw2], intentIdentifiers: []))
        }
        let keepOnly = UNNotificationAction(identifier: "keep", title: "Keep going", options: [])
        cats.insert(UNNotificationCategory(identifier: "block.none", actions: [keepOnly], intentIdentifiers: []))
        center.setNotificationCategories(cats)
    }

    /// Re-plan everything: call when the app opens, goes to the background, or the clock changes.
    static func reschedule(_ ctx: ModelContext) {
        Task {
            guard await allowed() else { return }
            registerCategories(ctx)
            scheduleCalendar(ctx)
            scheduleBlock(ctx)
        }
    }

    // MARK: Calendar

    /// A notification at the start of each matching event in the next two days.
    static func scheduleCalendar(_ ctx: ModelContext) {
        let pendingIDs = { (prefix: String) async -> [String] in
            await center.pendingNotificationRequests().map(\.identifier).filter { $0.hasPrefix(prefix) }
        }
        Task {
            center.removePendingNotificationRequests(withIdentifiers: await pendingIDs("cal."))
            guard CalendarSwitch.enabled, CalendarSwitch.authorized else { return }
            let rules = CalendarSwitch.rules
            guard !rules.isEmpty else { return }
            let store = CalendarSwitch.store
            let now = Date.now
            let events = store.events(matching: store.predicateForEvents(withStart: now, end: now.addingTimeInterval(48 * 3600), calendars: nil))
                .filter { !$0.isAllDay && $0.startDate > now && $0.status != .canceled }
                .sorted { $0.startDate < $1.startDate }
            for e in events.prefix(30) {
                guard let r = CalendarSwitch.rule(for: e, in: rules), let m = Store.mode(r.modeID, ctx) else { continue }
                let c = UNMutableNotificationContent()
                c.title = e.title ?? "Event"
                c.body = "Starting now. Switch to \(m.name) and start the clock?"
                c.categoryIdentifier = "cal.\(m.id.uuidString)"
                c.interruptionLevel = .timeSensitive
                c.userInfo = ["kind": "cal", "mode": m.id.uuidString, "key": CalendarSwitch.key(e),
                              "start": e.startDate.timeIntervalSince1970, "end": e.endDate.timeIntervalSince1970]
                let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: e.startDate)
                let req = UNNotificationRequest(identifier: "cal." + CalendarSwitch.key(e),
                                                content: c, trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false))
                try? await center.add(req)
            }
        }
    }

    // MARK: End of block

    /// When the running block runs out: keep going, or switch to the mode you usually do next.
    static func scheduleBlock(_ ctx: ModelContext) {
        center.removePendingNotificationRequests(withIdentifiers: ["block"])
        guard blockNudge, let since = Clock.runningSince, let current = Clock.activeModeID else { return }
        let fire = since.addingTimeInterval(TimeInterval(Clock.blockMinutes * 60))
        guard fire > .now.addingTimeInterval(5) else { return }
        let name = Store.mode(current, ctx)?.name ?? "This mode"
        let next = suggestedNext(after: current, at: fire, ctx)
        let c = UNMutableNotificationContent()
        c.title = "\(name): \(Clock.blockMinutes == 120 ? "2h" : "\(Clock.blockMinutes)m") done"
        c.body = next.map { "Keep going, or switch to \($0.name)?" } ?? "Keep going, or take a break?"
        c.categoryIdentifier = next.map { "block.\($0.id.uuidString)" } ?? "block.none"
        c.sound = .default
        c.userInfo = ["kind": "block", "mode": next?.id.uuidString ?? ""]
        let req = UNNotificationRequest(identifier: "block", content: c,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: fire.timeIntervalSinceNow, repeats: false))
        center.add(req)
    }

    /// The mode you most often spent time in around this hour over the last two weeks (not the current one).
    static func suggestedNext(after current: UUID, at time: Date, _ ctx: ModelContext) -> Mode? {
        let cal = Calendar.current
        let hour = cal.component(.hour, from: time)
        let from = cal.date(byAdding: .day, value: -14, to: cal.startOfDay(for: .now))!
        let sessions = (try? ctx.fetch(FetchDescriptor<Session>(predicate: #Predicate { $0.start >= from }))) ?? []
        var score: [UUID: TimeInterval] = [:]
        for s in sessions where s.modeID != current {
            let h = cal.component(.hour, from: s.start)
            if abs(h - hour) <= 1 { score[s.modeID, default: 0] += s.end.timeIntervalSince(s.start) }
        }
        let modes = Store.modes(ctx).filter { $0.id != current }
        if let best = score.max(by: { $0.value < $1.value })?.key, let m = modes.first(where: { $0.id == best }) { return m }
        // No history yet: the next mode along, skipping rest modes.
        return modes.first { !$0.isRest } ?? modes.first
    }

    // MARK: Answering a button

    static func handle(_ info: [AnyHashable: Any], action: String) {
        let ctx = ModelContext(Store.container)
        let kind = info["kind"] as? String
        guard let id = (info["mode"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        if kind == "cal", action == "switch" || action == UNNotificationDefaultActionIdentifier {
            let start = Date(timeIntervalSince1970: info["start"] as? Double ?? Date.now.timeIntervalSince1970)
            let end = Date(timeIntervalSince1970: info["end"] as? Double ?? Date.now.timeIntervalSince1970)
            CalendarSwitch.apply(modeID: id, key: info["key"] as? String ?? "", start: start, end: end, ctx)
        } else if kind == "block", action == "switch" {
            Clock.start(id, ctx)
        }
        reschedule(ctx)
    }
}

/// Receives notification taps and button presses, also when the app was closed.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        return true
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        let action = response.actionIdentifier
        await MainActor.run { Nudges.handle(info, action: action) }
    }

    func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
