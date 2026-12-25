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
        let stillKeep = UNNotificationAction(identifier: "keep", title: "Yes, keep going", options: [])
        let stillStop = UNNotificationAction(identifier: "stop", title: "Stop at my last tap", options: [.destructive])
        cats.insert(UNNotificationCategory(identifier: "still", actions: [stillKeep, stillStop], intentIdentifiers: []))
        center.setNotificationCategories(cats)
    }

    /// Re-plan everything: call when the app opens, goes to the background, or the clock changes.
    static func reschedule(_ ctx: ModelContext) {
        Task {
            guard await allowed() else { return }
            registerCategories(ctx)
            scheduleCalendar(ctx)
            scheduleBlock(ctx)
            scheduleStill(ctx)
            DayWrap.schedule(ctx)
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
                .filter { !$0.isAllDay && $0.startDate > now && !CalendarSwitch.isOff($0) }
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
        guard blockNudge, let since = Clock.runningSince, let current = Clock.activeModeID,
              Store.mode(current, ctx)?.isRest != true else { return }
        let fire = since.addingTimeInterval(TimeInterval(Clock.blockMinutes * 60))
        guard fire > .now.addingTimeInterval(5) else { return }
        let name = Store.mode(current, ctx)?.name ?? "This mode"
        let next = Clock.suggestedNext(after: current, at: fire, ctx)
        let c = UNMutableNotificationContent()
        // "Print Run, 1h" and "2 tasks done. Keep going, or switch to Admin?"
        let project = Clock.projectID.flatMap { id in Store.projects(ctx).first { $0.id == id }?.name }
        let ticked = ((try? ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.modeID == current && $0.done }))) ?? [])
            .filter { !$0.isHabit && ($0.doneAt ?? .distantPast) >= since }.count
        c.title = "\(project ?? name), \(fmt(TimeInterval(Clock.blockMinutes * 60)))"
        c.body = (ticked > 0 ? "\(ticked) task\(ticked == 1 ? "" : "s") done. " : "")
            + (next.map { "Keep going, or switch to \($0.name)?" } ?? "Keep going, or take a break?")
        c.categoryIdentifier = next.map { "block.\($0.id.uuidString)" } ?? "block.none"
        c.sound = .default
        c.userInfo = ["kind": "block", "mode": next?.id.uuidString ?? ""]
        let req = UNNotificationRequest(identifier: "block", content: c,
                                        trigger: UNTimeIntervalNotificationTrigger(timeInterval: fire.timeIntervalSinceNow, repeats: false))
        center.add(req)
    }

    // MARK: Still working?

    /// Three blocks with no touch: ask. No answer in 15 minutes and the app stops the clock at the last touch when it next runs.
    static func scheduleStill(_ ctx: ModelContext) {
        center.removePendingNotificationRequests(withIdentifiers: ["still"])
        guard let at = Clock.stillCheckpoint(ctx), at > .now.addingTimeInterval(5) else { return }
        let name = Store.mode(Clock.activeModeID, ctx)?.name ?? "this mode"
        let last = Clock.stopPoint.formatted(date: .omitted, time: .shortened)
        let c = UNMutableNotificationContent()
        c.title = "Still in \(name)?"
        c.body = "The clock's been going a while. No answer and it stops at \(last), your last tap."
        c.categoryIdentifier = "still"
        c.interruptionLevel = .timeSensitive
        c.sound = .default
        c.userInfo = ["kind": "still"]
        center.add(UNNotificationRequest(identifier: "still", content: c,
                                         trigger: UNTimeIntervalNotificationTrigger(timeInterval: at.timeIntervalSinceNow, repeats: false)))
    }

    // MARK: Answering a button

    static func handle(_ info: [AnyHashable: Any], action: String) {
        let ctx = ModelContext(Store.container)
        let kind = info["kind"] as? String
        if kind == "still" {
            if action == "stop" { Clock.pause(ctx, at: Clock.stopPoint) }
            else if action == "keep" { Clock.touch(); Clock.changed(ctx) }
            reschedule(ctx)
            return
        }
        if kind == "wrap" {
            DayWrap.pending = true
            NotificationCenter.default.post(name: DayWrap.openNotice, object: nil)
            return
        }
        if kind == "block", action == "keep" {
            // "Keep going" is a touch: the Still working? question counts from here.
            Clock.touch()
            Clock.changed(ctx)
            reschedule(ctx)
            return
        }
        guard let id = (info["mode"] as? String).flatMap(UUID.init(uuidString:)) else { return }
        if kind == "cal", action == "switch" || action == UNNotificationDefaultActionIdentifier {
            let start = Date(timeIntervalSince1970: info["start"] as? Double ?? Date.now.timeIntervalSince1970)
            let end = Date(timeIntervalSince1970: info["end"] as? Double ?? Date.now.timeIntervalSince1970)
            Clock.settle(ctx)
            CalendarSwitch.apply(modeID: id, key: info["key"] as? String ?? "", start: start, end: end, ctx)
        } else if kind == "block", action == "switch" {
            Clock.settle(ctx)
            Clock.start(id, ctx)
        }
        reschedule(ctx)
    }
}

/// Receives notification taps and button presses, also when the app was closed.
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        UNUserNotificationCenter.current().delegate = self
        // Region monitoring wakes the app on arrival; the manager must exist to hear it.
        Places.shared.start()
        WatchLink.shared.activate()
        return true
    }

    /// Sideways is only the clock, so while a sheet is open the app stays upright.
    func application(_ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?) -> UIInterfaceOrientationMask {
        #if DEBUG
        if Shots.sideways { return .landscapeRight }
        #endif
        return window?.rootViewController?.presentedViewController == nil ? [.portrait, .landscapeLeft, .landscapeRight] : .portrait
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
