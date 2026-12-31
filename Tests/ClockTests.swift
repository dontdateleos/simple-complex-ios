import XCTest
import SwiftData
@testable import SimpleComplex

/// Time is the one thing the app can't get wrong. Each test works on an empty database in memory and
/// puts the real clock back afterwards. Dates are in the past, so they mean the same whenever this runs.
@MainActor
class ClockCase: XCTestCase {
    var ctx: ModelContext!
    var work: Mode!
    var build: Mode!
    var site: Project!
    var letter: Project!
    private var box: ModelContainer!
    private var saved: [String: Any] = [:]
    private var zone = NSTimeZone.default

    /// Everything in the shared defaults a test might touch.
    private static let keys = ["activeMode", "runningSince", "projectMarks", "lastActive", "block", "fired", "firedDay", "still.on",
                               "clock.changedAt", "clock.appSince", "cal.return", "cal.fired", "restDeleted", "seed.modes", "seed.at", "seed.guess", "starters", "wrap.min", "clock.ever", "clock.unsure", "wrap.day"]

    override func setUp() async throws {
        let schema = Schema([Mode.self, Project.self, TaskItem.self, SimpleComplex.Session.self])
        box = try ModelContainer(for: schema, configurations: ModelConfiguration(schema: schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        ctx = ModelContext(box)
        saved = Store.defaults.dictionaryRepresentation()
        zone = NSTimeZone.default
        use("Australia/Brisbane")
        work = Mode(name: "Work", colorHex: "#4A4744", order: 0)
        build = Mode(name: "Build", colorHex: "#2626D1", order: 1)
        site = Project(modeID: build.id, name: "Website", order: 0)
        letter = Project(modeID: build.id, name: "Newsletter", order: 1)
        ctx.insert(work); ctx.insert(build); ctx.insert(site); ctx.insert(letter)
        try ctx.save()
        Clock.runningSince = nil
        Clock.activeModeID = build.id
        for k in Self.keys where !["activeMode", "runningSince"].contains(k) { Store.defaults.removeObject(forKey: k) }
    }

    override func tearDown() async throws {
        for k in Self.keys {
            if let v = saved[k] { Store.defaults.set(v, forKey: k) } else { Store.defaults.removeObject(forKey: k) }
        }
        NSTimeZone.default = zone
        ctx = nil
        box = nil
    }

    func use(_ name: String) { NSTimeZone.default = TimeZone(identifier: name)! }

    /// "2025-10-04 23:00" in the zone in use.
    func at(_ s: String) -> Date {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = NSTimeZone.default
        f.dateFormat = "yyyy-MM-dd HH:mm"
        return f.date(from: s)!
    }

    /// Run the clock from one moment to another.
    func run(_ m: Mode, _ from: String, _ to: String) {
        Clock.start(m.id, ctx, from: at(from))
        Clock.pause(ctx, at: at(to))
    }

    func sessions() -> [SimpleComplex.Session] {
        (try? ctx.fetch(FetchDescriptor<SimpleComplex.Session>(sortBy: [SortDescriptor(\.start)]))) ?? []
    }
    func hours(_ list: [SimpleComplex.Session]) -> Double { list.reduce(0) { $0 + $1.end.timeIntervalSince($1.start) } / 3600 }
    func ago(_ minutes: Double) -> Date { .now.addingTimeInterval(-minutes * 60) }
}

@MainActor
final class ClockTests: ClockCase {
    func testZoneReachesTheCalendar() {
        use("Australia/Sydney")
        XCTAssertEqual(Calendar.current.timeZone.identifier, "Australia/Sydney", "The other tests rely on this")
    }

    func testAPlainStretch() {
        run(build, "2025-06-10 09:00", "2025-06-10 09:45")
        XCTAssertEqual(sessions().count, 1)
        XCTAssertEqual(hours(sessions()), 0.75, accuracy: 0.001)
        XCTAssertEqual(Clock.totals(on: at("2025-06-10 12:00"), ctx)[build.id] ?? 0, 2700, accuracy: 0.5)
        XCTAssertFalse(Clock.isRunning)
    }

    func testMidnightSplitsAndLosesNothing() {
        run(build, "2025-06-10 23:00", "2025-06-11 01:30")
        XCTAssertEqual(sessions().count, 2)
        XCTAssertEqual(hours(sessions()), 2.5, accuracy: 0.001)
        XCTAssertEqual(Clock.totals(on: at("2025-06-10 12:00"), ctx)[build.id] ?? 0, 3600, accuracy: 0.5)
        XCTAssertEqual(Clock.totals(on: at("2025-06-11 12:00"), ctx)[build.id] ?? 0, 5400, accuracy: 0.5)
    }

    func testSeveralMidnights() {
        run(build, "2025-06-10 22:00", "2025-06-13 02:00")
        XCTAssertEqual(sessions().count, 4)
        XCTAssertEqual(hours(sessions()), 52, accuracy: 0.001)
    }

    func testTheNightClocksGoForward() {
        use("Australia/Sydney")
        // 2am to 3am doesn't exist on 5 October 2025.
        run(build, "2025-10-05 01:00", "2025-10-05 04:00")
        XCTAssertEqual(hours(sessions()), 2, accuracy: 0.001)
        XCTAssertEqual(Clock.totals(on: at("2025-10-05 12:00"), ctx)[build.id] ?? 0, 7200, accuracy: 0.5)
    }

    func testTheNightClocksGoBack() {
        use("Australia/Sydney")
        // 2am to 3am happens twice on 6 April 2025, so the day has 25 hours.
        run(build, "2025-04-05 23:00", "2025-04-07 01:00")
        XCTAssertEqual(sessions().count, 3)
        XCTAssertEqual(hours(sessions()), 27, accuracy: 0.001)
        XCTAssertEqual((Clock.totals(on: at("2025-04-06 12:00"), ctx)[build.id] ?? 0) / 3600, 25, accuracy: 0.001)
    }

    func testProjectsSplitTheStretch() {
        Clock.start(build.id, ctx, from: at("2025-06-10 09:00"))
        Clock.count(site.id, in: build.id, at: at("2025-06-10 09:20"), ctx)
        Clock.count(letter.id, in: build.id, at: at("2025-06-10 10:00"), ctx)
        Clock.pause(ctx, at: at("2025-06-10 10:30"))
        XCTAssertEqual(sessions().map(\.projectID), [nil, site.id, letter.id])
        XCTAssertEqual(hours(sessions()), 1.5, accuracy: 0.001)
        XCTAssertEqual(Clock.projectTotal(site.id, ever: true, ctx), 2400, accuracy: 0.5)
    }

    func testPickingAProjectEarlyCoversTheStart() {
        Clock.start(build.id, ctx, from: at("2025-06-10 09:00"))
        Clock.count(site.id, in: build.id, at: at("2025-06-10 09:04"), ctx)
        Clock.pause(ctx, at: at("2025-06-10 10:00"))
        XCTAssertEqual(sessions().map(\.projectID), [site.id])
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.001)
    }

    func testAProjectAcrossMidnight() {
        Clock.start(build.id, ctx, from: at("2025-06-10 23:00"))
        Clock.count(site.id, in: build.id, at: at("2025-06-10 23:30"), ctx)
        Clock.pause(ctx, at: at("2025-06-11 00:30"))
        XCTAssertEqual(sessions().map(\.projectID), [nil, site.id, site.id])
        XCTAssertEqual(hours(sessions()), 1.5, accuracy: 0.001)
    }

    func testDeletingAProjectKeepsItsTime() {
        Clock.start(build.id, ctx, from: at("2025-06-10 09:00"))
        Clock.count(site.id, in: build.id, at: at("2025-06-10 09:01"), ctx)
        Clock.pause(ctx, at: at("2025-06-10 10:00"))
        Clock.forget(project: site.id, ctx)
        XCTAssertEqual(sessions().map(\.projectID), [nil])
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.001)
    }

    func testAMomentIsNotSaved() {
        Clock.start(build.id, ctx, from: at("2025-06-10 09:00"))
        Clock.pause(ctx, at: at("2025-06-10 09:00").addingTimeInterval(20))
        XCTAssertTrue(sessions().isEmpty)
    }

    func testStoppingBeforeTheStartSavesNothing() {
        Clock.start(build.id, ctx, from: at("2025-06-10 09:00"))
        Clock.pause(ctx, at: at("2025-06-10 08:00"))
        XCTAssertTrue(sessions().isEmpty)
        XCTAssertFalse(Clock.isRunning)
    }

    func testAnEventEndsTheOldModeAtItsStart() {
        Clock.start(build.id, ctx, from: at("2025-06-10 09:00"))
        Clock.start(work.id, ctx, from: at("2025-06-10 10:00"))
        Clock.pause(ctx, at: at("2025-06-10 11:00"))
        XCTAssertEqual(sessions().map(\.modeID), [build.id, work.id])
        XCTAssertEqual(hours(sessions()), 2, accuracy: 0.001, "Nothing counted twice, nothing lost")
    }

    func testTheRunningStretchIsInTheTotals() {
        Clock.start(build.id, ctx, from: ago(50))
        Clock.count(site.id, in: build.id, at: ago(49), ctx)
        XCTAssertEqual(Clock.projectTotal(site.id, ctx), 3000, accuracy: 5)
        let shown = Clock.totals(on: .now, ctx)[build.id] ?? 0
        Clock.pause(ctx)
        XCTAssertEqual(Clock.totals(on: .now, ctx)[build.id] ?? 0, shown, accuracy: 5, "Stopping doesn't change the total")
        XCTAssertEqual(Clock.projectTotal(site.id, ctx), 3000, accuracy: 5)
    }

    func testStartingAgainRemembersTheProject() {
        Clock.count(site.id, in: build.id, ctx)
        XCTAssertEqual(Clock.projectID, site.id)
        Clock.start(work.id, ctx)
        XCTAssertNil(Clock.projectID)
        Clock.start(build.id, ctx)
        XCTAssertEqual(Clock.projectID, site.id)
    }
}

@MainActor
final class HabitTests: ClockCase {
    private func habit(target: Int = 0) -> TaskItem {
        let t = TaskItem(modeID: build.id, projectID: nil, title: "Water", createdAt: at("2025-06-01 09:00"))
        t.repeatSet = Set(1...7)
        t.isHabit = true
        t.target = target
        ctx.insert(t)
        return t
    }

    func testCounting() {
        let t = habit(target: 3)
        t.logOne(); t.logOne()
        XCTAssertFalse(t.done)
        t.logOne()
        XCTAssertTrue(t.done)
        t.addCount(-1)
        XCTAssertFalse(t.done)
        XCTAssertEqual(t.count(), 2)
    }

    func testStreaks() {
        let t = habit()
        for d in 5...9 { t.setDone(true, on: at("2025-06-0\(d) 20:00")) }
        XCTAssertEqual(t.streak(now: at("2025-06-09 21:00")), 5)
        XCTAssertEqual(t.streak(now: at("2025-06-10 08:00")), 5, "Today not done yet doesn't break it")
        XCTAssertEqual(t.streak(now: at("2025-06-11 08:00")), 0)
    }

    func testStepsTickTheTask() {
        let t = habit()
        t.steps = [TaskStep(title: "One"), TaskStep(title: "Two")]
        t.logOne()
        XCTAssertFalse(t.done)
        t.logOne()
        XCTAssertTrue(t.done)
        t.toggle(t.steps[0])
        XCTAssertFalse(t.done)
    }

    func testRoutinesComeBackInTheMorning() {
        let t = habit()
        t.setDone(true, on: .now.addingTimeInterval(-86400))
        Store.resetRoutines(ctx)
        XCTAssertFalse(t.done)
        XCTAssertTrue(t.wasDone(on: .now.addingTimeInterval(-86400)), "Yesterday stays ticked in the history")
    }
}
