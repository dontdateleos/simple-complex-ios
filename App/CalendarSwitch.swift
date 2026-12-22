import Foundation
import SwiftUI
import SwiftData
import EventKit

/// One way to match a calendar event to a mode: by the calendar it's on, or by a word in its title.
struct CalendarRule: Codable, Hashable, Identifiable {
    enum Kind: String, Codable { case calendar, word }
    var id: UUID = UUID()
    var kind: Kind
    /// The calendar's identifier, or the word to look for.
    var value: String
    /// What to show: the calendar's name, or the word.
    var label: String
    var modeID: UUID
}

/// When a matching event starts, switch to its mode and start the clock from the event's start.
/// When it ends, switch back, unless you switched yourself in the meantime.
/// iOS doesn't wake the app at an event's start, so it checks whenever the app is open
/// (on opening and every half minute) and fills the time in from the start.
@MainActor
enum CalendarSwitch {
    static let store = EKEventStore()
    private static var d: UserDefaults { Store.defaults }

    static var enabled: Bool {
        get { d.bool(forKey: "cal.enabled") }
        set { d.set(newValue, forKey: "cal.enabled") }
    }

    static var rules: [CalendarRule] {
        get { (d.data(forKey: "cal.rules")).flatMap { try? JSONDecoder().decode([CalendarRule].self, from: $0) } ?? [] }
        set { d.set(try? JSONEncoder().encode(newValue), forKey: "cal.rules") }
    }

    static var authorized: Bool { EKEventStore.authorizationStatus(for: .event) == .fullAccess }
    static var denied: Bool {
        let s = EKEventStore.authorizationStatus(for: .event)
        return s == .denied || s == .restricted
    }

    static func requestAccess() async -> Bool {
        (try? await store.requestFullAccessToEvents()) ?? false
    }

    static func calendars() -> [EKCalendar] {
        guard authorized else { return [] }
        return store.calendars(for: .event).sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
    }

    /// Words beat calendars: "standup" on your Work calendar can still go to its own mode.
    static func rule(for e: EKEvent, in rules: [CalendarRule]) -> CalendarRule? {
        let title = (e.title ?? "").lowercased()
        if let w = rules.first(where: { $0.kind == .word && !$0.value.isEmpty && title.contains($0.value.lowercased()) }) { return w }
        return rules.first { $0.kind == .calendar && $0.value == e.calendar?.calendarIdentifier }
    }

    // MARK: Remembering what already ran

    static func key(_ e: EKEvent) -> String {
        (e.calendarItemIdentifier) + "@" + String(Int(e.startDate.timeIntervalSince1970))
    }

    private static var fired: [String] {
        get { d.stringArray(forKey: "cal.fired") ?? [] }
        set { d.set(Array(newValue.suffix(60)), forKey: "cal.fired") }
    }

    /// The switch to undo when the event ends.
    private struct Return: Codable {
        var eventMode: UUID
        var previous: UUID?
        var wasRunning: Bool
        var end: Date
    }

    private static var pending: Return? {
        get { d.data(forKey: "cal.return").flatMap { try? JSONDecoder().decode(Return.self, from: $0) } }
        set { d.set(newValue.flatMap { try? JSONEncoder().encode($0) }, forKey: "cal.return") }
    }

    // MARK: The check

    /// Returns a short message when it switched, for the toast.
    static func check(_ ctx: ModelContext) -> String? {
        guard enabled, authorized else { return nil }
        let now = Date.now
        var message: String?

        // 1. An event that switched us has ended: go back.
        if let r = pending, now >= r.end {
            pending = nil
            if Clock.activeModeID == r.eventMode && Clock.isRunning {
                if r.wasRunning, let prev = r.previous {
                    Clock.start(prev, ctx, from: r.end)
                    message = "Event over: back to \(Store.mode(prev, ctx)?.name ?? "your mode")"
                } else {
                    Clock.pause(ctx, at: r.end)
                    if let prev = r.previous { Clock.activeModeID = prev; Clock.changed(ctx) }
                    message = "Event over: clock stopped"
                }
            }
        }

        // 2. An event that's on now and hasn't run yet.
        let list = Self.rules
        guard !list.isEmpty else { return message }
        let start = now.addingTimeInterval(-12 * 3600)
        let events = store.events(matching: store.predicateForEvents(withStart: start, end: now.addingTimeInterval(60), calendars: nil))
            .filter { !$0.isAllDay && $0.startDate <= now && $0.endDate > now && $0.status != .canceled }
            .sorted { $0.startDate > $1.startDate }
        let done = Set(fired)
        guard let e = events.first(where: { rule(for: $0, in: list) != nil && !done.contains(key($0)) }),
              let r = rule(for: e, in: list), let mode = Store.mode(r.modeID, ctx) else { return message }
        guard apply(modeID: mode.id, key: key(e), start: e.startDate, end: e.endDate, ctx) else { return message }
        return "\(e.title ?? "Event"): switched to \(mode.name)"
    }

    /// Switch for an event (from the check, or a notification's button). Runs once per event.
    @discardableResult
    static func apply(modeID: UUID, key k: String, start: Date, end: Date, _ ctx: ModelContext) -> Bool {
        guard !fired.contains(k), Date.now < end, Store.mode(modeID, ctx) != nil else { return false }
        fired = fired + [k]
        // You started something yourself after the event began: leave it alone.
        if let since = Clock.runningSince, since > start { return false }
        if Clock.isRunning && Clock.activeModeID == modeID { return false }

        let previous = Clock.activeModeID
        let wasRunning = Clock.isRunning
        // Don't write over time already logged since the event began.
        let lastEnd = lastSessionEnd(ctx) ?? .distantPast
        Clock.start(modeID, ctx, from: max(start, wasRunning ? start : lastEnd))
        pending = Return(eventMode: modeID, previous: previous, wasRunning: wasRunning, end: end)
        return true
    }

    private static func lastSessionEnd(_ ctx: ModelContext) -> Date? {
        var desc = FetchDescriptor<Session>(sortBy: [SortDescriptor(\.end, order: .reverse)])
        desc.fetchLimit = 1
        return try? ctx.fetch(desc).first?.end
    }
}

// MARK: - Settings

struct CalendarSection: View {
    @Environment(\.modelContext) private var ctx
    @Query(sort: \Mode.order) private var modes: [Mode]
    @State private var enabled = CalendarSwitch.enabled
    @State private var rules = CalendarSwitch.rules
    @State private var calendars: [EKCalendar] = CalendarSwitch.calendars()
    @State private var word = ""
    @State private var denied = CalendarSwitch.denied

    var body: some View {
        Section {
            Toggle("Switch with your calendar", isOn: $enabled)
                .onChange(of: enabled) { _, on in
                    CalendarSwitch.enabled = on
                    if on { Task { await Nudges.requestPermission(); Nudges.reschedule(ctx) } }
                    if on && !CalendarSwitch.authorized {
                        Task {
                            let ok = await CalendarSwitch.requestAccess()
                            calendars = CalendarSwitch.calendars()
                            denied = !ok
                            if !ok { enabled = false; CalendarSwitch.enabled = false }
                        }
                    }
                }
            if denied {
                Text("Calendar access is off. Turn it on in Settings → Apps → simple complex → Calendars.")
                    .font(.subheadline).foregroundStyle(Color.mute)
            }
            if enabled && CalendarSwitch.authorized {
                ForEach(rules) { r in
                    HStack {
                        Label(r.label, systemImage: r.kind == .calendar ? "calendar" : "text.quote")
                            .lineLimit(1)
                        Spacer()
                        Menu {
                            ForEach(modes) { m in Button(m.name) { update(r) { $0.modeID = m.id } } }
                        } label: {
                            HStack(spacing: 6) {
                                RoughCircle().fill(Color(hex: modes.first { $0.id == r.modeID }?.colorHex ?? "#999999")).frame(width: 10, height: 10)
                                Text(modes.first { $0.id == r.modeID }?.name ?? "Pick a mode")
                            }
                        }
                    }
                    .swipeActions { Button("Remove", role: .destructive) { rules.removeAll { $0.id == r.id }; save() } }
                }
                Menu {
                    ForEach(calendars, id: \.calendarIdentifier) { c in
                        Button(c.title) { add(.calendar, value: c.calendarIdentifier, label: c.title) }
                    }
                } label: { Label("Add a calendar", systemImage: "plus") }
                HStack {
                    Image(systemName: "plus").foregroundStyle(Color.mute)
                    TextField("Add a word, like standup or gym", text: $word)
                        .submitLabel(.done)
                        .onSubmit {
                            let w = word.trimmingCharacters(in: .whitespaces)
                            if !w.isEmpty { add(.word, value: w, label: "“\(w)”") }
                            word = ""
                        }
                }
            }
        } header: {
            Text("Follow your calendar")
        } footer: {
            Text("When a matching event starts you get a notification: tap Switch and the clock starts in its mode from the event's start, without opening the app. When it ends it switches back. Words beat calendars. Switch by hand during an event and it leaves you alone.")
        }
    }

    private func add(_ kind: CalendarRule.Kind, value: String, label: String) {
        guard let m = Store.mode(Clock.activeModeID, ctx) ?? modes.first else { return }
        rules.append(CalendarRule(kind: kind, value: value, label: label, modeID: m.id))
        save()
    }

    private func update(_ r: CalendarRule, _ change: (inout CalendarRule) -> Void) {
        guard let i = rules.firstIndex(where: { $0.id == r.id }) else { return }
        change(&rules[i])
        save()
    }

    private func save() { CalendarSwitch.rules = rules; Nudges.reschedule(ctx) }
}
