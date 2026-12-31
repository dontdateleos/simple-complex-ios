import XCTest
import SwiftData
@testable import SimpleComplex

/// One test per way the clock has lost, invented or misfiled time. The names say what must stay true.
@MainActor
final class ForgottenClockTests: ClockCase {
    func testAForgottenClockEndsAtTheLastTouch() {
        Clock.start(build.id, ctx, from: ago(16 * 60))
        Clock.lastActive = ago(16 * 60 - 5)
        XCTAssertTrue(Clock.settle(ctx))
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(hours(sessions()) * 60, 5, accuracy: 0.1)
    }

    func testTheTimeSinceIsKeptUntilYouSay() throws {
        Clock.start(build.id, ctx, from: ago(300))
        Clock.count(site.id, in: build.id, at: ago(200), ctx)
        Clock.lastActive = ago(240)
        Clock.settle(ctx)
        let ask = try XCTUnwrap(Clock.unsure.first)
        XCTAssertEqual(ask.from.timeIntervalSince(ago(240)), 0, accuracy: 2)
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.01)
        Clock.answer(ask, yes: true, ctx)
        XCTAssertTrue(Clock.unsure.isEmpty)
        XCTAssertEqual(hours(sessions()), 5, accuracy: 0.01, "All of it is back")
        XCTAssertEqual(hours(sessions().filter { $0.projectID == site.id }), 200.0 / 60, accuracy: 0.01, "with its project")
    }

    func testSayingNoAddsNothing() throws {
        Clock.start(build.id, ctx, from: ago(300))
        Clock.lastActive = ago(240)
        Clock.settle(ctx)
        Clock.answer(try XCTUnwrap(Clock.unsure.first), yes: false, ctx)
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.01)
        XCTAssertTrue(Clock.unsure.isEmpty)
    }

    func testPauseCountsTheWholeStretchAndNeverStartsIt() throws {
        Clock.start(build.id, ctx, from: ago(300))
        Clock.lastActive = ago(240)
        Clock.settle(ctx, stopping: true)
        Clock.stop(ctx)
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(hours(sessions()), 5, accuracy: 0.01)
        Clock.stop(ctx)
        XCTAssertFalse(Clock.isRunning, "Pausing a paused clock leaves it paused")
        // Asked about, and trimmed on a no.
        let ask = try XCTUnwrap(Clock.unsure.first)
        XCTAssertTrue(ask.counted)
        Clock.answer(ask, yes: false, ctx)
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.01)
    }

    func testNoLeavesAlonePartsYouCorrected() throws {
        // Yesterday at nine, so midnight never falls inside it.
        let nine = Calendar.current.startOfDay(for: .now).addingTimeInterval(-15 * 3600)
        Clock.start(build.id, ctx, from: nine)
        Clock.lastActive = nine
        Clock.stop(ctx, at: nine.addingTimeInterval(8 * 3600))
        let ask = try XCTUnwrap(Clock.unsure.first)
        XCTAssertTrue(Clock.stands(ask, ctx))
        sessions()[0].end = nine.addingTimeInterval(3 * 3600)
        try ctx.save()
        XCTAssertFalse(Clock.stands(ask, ctx), "Nothing left to ask")
        Clock.answer(ask, yes: false, ctx)
        XCTAssertEqual(hours(sessions()), 3, accuracy: 0.01)
    }

    func testNoCanBeTakenBack() throws {
        Clock.start(build.id, ctx, from: ago(300))
        Clock.lastActive = ago(240)
        Clock.stop(ctx)
        let undo = Clock.answer(try XCTUnwrap(Clock.unsure.first), yes: false, ctx)
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.01)
        undo()
        XCTAssertEqual(hours(sessions()), 5, accuracy: 0.01)
        XCTAssertEqual(Clock.unsure.count, 1)
    }

    func testYesCarriesOnAndSkipsWhatYouFilled() throws {
        Clock.start(build.id, ctx, from: ago(300))
        Clock.lastActive = ago(240)
        Clock.settle(ctx)
        ctx.insert(SimpleComplex.Session(modeID: work.id, start: ago(200), end: ago(140)))
        try ctx.save()
        Clock.answer(try XCTUnwrap(Clock.unsure.first), yes: true, ctx)
        XCTAssertEqual(hours(sessions()), 5, accuracy: 0.01, "The hour filled by hand isn't added twice")
        XCTAssertTrue(Clock.isRunning)
        XCTAssertEqual(Clock.activeModeID, build.id)
    }

    func testAQuickPauseAsksNothing() {
        Clock.start(build.id, ctx, from: ago(30))
        Clock.stop(ctx)
        XCTAssertTrue(Clock.unsure.isEmpty)
    }

    func testTheOldToggleStopsThenStarts() {
        Clock.start(build.id, ctx, from: ago(300))
        Clock.lastActive = ago(290)
        Clock.flip(ctx)
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(hours(sessions()), 5, accuracy: 0.01)
        Clock.flip(ctx)
        XCTAssertTrue(Clock.isRunning)
    }

    func testTwoPhonesCountOnce() {
        let day = at("2025-06-10 12:00")
        for (m, a, b) in [(work!, "09:00", "12:00"), (work!, "09:00", "12:00"), (build!, "10:00", "11:00")] {
            ctx.insert(SimpleComplex.Session(modeID: m.id, start: at("2025-06-10 \(a)"), end: at("2025-06-10 \(b)")))
        }
        try? ctx.save()
        let t = Clock.totals(on: day, ctx)
        XCTAssertEqual(t[build.id] ?? 0, 3600, accuracy: 0.5, "The one that started last has its hour")
        XCTAssertEqual(t[work.id] ?? 0, 7200, accuracy: 0.5)
        let spans = Clock.spans(on: day, ctx)
        XCTAssertEqual(Set(spans.map(\.id)).count, spans.count)
        XCTAssertEqual(Clock.spans(on: day, ctx, raw: true).count, 3, "All three can still be opened")
    }

    func testStretchesThatOnlyTouchStayAsTheyWere() {
        let list = [Span(id: UUID(), modeID: work.id, start: at("2025-06-10 09:00"), end: at("2025-06-10 10:00"), live: false),
                    Span(id: UUID(), modeID: work.id, start: at("2025-06-10 10:00"), end: at("2025-06-10 11:00"), live: false)]
        XCTAssertEqual(Span.flat(list).map(\.id), list.map(\.id))
    }

    func testAnyFreeTimeCanBeFilled() {
        let day = at("2025-06-10 12:00"), later = at("2025-06-20 12:00")
        XCTAssertEqual(FixTime.free([], on: day, now: later).first?.pick?.start, at("2025-06-10 09:00"), "An empty day starts at nine")
        run(work, "2025-06-10 09:00", "2025-06-10 10:00")
        run(work, "2025-06-10 11:00", "2025-06-10 12:00")
        let free = FixTime.free(Clock.spans(on: day, ctx), on: day, now: later)
        XCTAssertEqual(free.map(\.start), [at("2025-06-10 00:00"), at("2025-06-10 10:00"), at("2025-06-10 12:00")])
        XCTAssertEqual(free.last?.end, at("2025-06-11 00:00"))
        XCTAssertEqual(free[0].pick, DateInterval(start: at("2025-06-10 08:00"), end: at("2025-06-10 09:00")), "The hour before you started")
    }

    func testADeletedSessionComesBack() throws {
        run(build, "2025-06-10 09:00", "2025-06-10 10:00")
        let s = try XCTUnwrap(sessions().first), id = s.id, copy = SessionCopy(s)
        ctx.delete(s)
        try ctx.save()
        XCTAssertTrue(sessions().isEmpty)
        copy.bringBack(ctx)
        XCTAssertEqual(sessions().map(\.id), [id])
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.001)
    }

    func testALateSwitchCanCountFromItsTime() {
        run(build, "2025-06-10 07:00", "2025-06-10 09:20")
        Clock.start(work.id, ctx, from: at("2025-06-10 09:20"))
        Clock.countFrom(at("2025-06-10 09:00"), ctx)
        XCTAssertEqual(Clock.runningSince, at("2025-06-10 09:00"))
        XCTAssertEqual(sessions().map(\.end), [at("2025-06-10 09:00")], "what Build ran since goes to Work")
    }

    func testStartingATaskCanBeTakenBack() {
        Clock.start(build.id, ctx, from: ago(30))
        let since = Clock.runningSince
        let undo = Clock.undoable(ctx) { Clock.count(nil, in: work.id, ctx) }
        XCTAssertEqual(Clock.activeModeID, work.id)
        XCTAssertEqual(sessions().count, 1)
        undo()
        XCTAssertEqual(Clock.activeModeID, build.id)
        XCTAssertEqual(Clock.runningSince, since)
        XCTAssertTrue(sessions().isEmpty, "it's one stretch again")
    }

    func testMidnightOnTheEndWheelIsTheEndOfTheDay() {
        let start = at("2025-06-10 22:00"), midnight = at("2025-06-11 00:00")
        XCTAssertEqual(FixTime.end(midnight, on: start, upTo: midnight), midnight)
        XCTAssertEqual(FixTime.end(at("2025-06-11 23:30"), on: start, upTo: midnight), at("2025-06-10 23:30"))
        XCTAssertEqual(FixTime.end(at("2025-06-11 21:00"), on: start, upTo: midnight), at("2025-06-10 22:01"), "never before the start")
    }

    func testUsingTheAppPutsOffTheQuestion() {
        Clock.start(build.id, ctx, from: ago(90))
        Store.defaults.set(ago(60), forKey: "lastActive")
        Clock.used(ctx)
        XCTAssertLessThan(Date.now.timeIntervalSince(Clock.lastActive ?? .distantPast), 5)
    }

    func testAnAutoSwitchLongGoneOrAlreadyDoneIsLeft() throws {
        let now = Calendar.current.dateComponents([.hour, .minute], from: .now)
        let minutes = now.hour! * 60 + now.minute!
        try XCTSkipIf(minutes < 130, "Too close to midnight to have an earlier time today")
        work.rules = [AutoRule(hour: (minutes - 120) / 60, minute: (minutes - 120) % 60, days: .everyDay)]
        try ctx.save()
        XCTAssertNil(Clock.autoCheck(ctx), "Two hours ago isn't now")
        XCTAssertFalse(Clock.isRunning)
        // Twenty minutes ago would switch, but you've worked and paused since.
        Store.defaults.removeObject(forKey: "fired")
        work.rules = [AutoRule(hour: (minutes - 20) / 60, minute: (minutes - 20) % 60, days: .everyDay)]
        ctx.insert(SimpleComplex.Session(modeID: build.id, start: ago(18), end: ago(5)))
        try ctx.save()
        XCTAssertNil(Clock.autoCheck(ctx))
        XCTAssertFalse(Clock.isRunning)
    }

    func testAClockYouTouchedLatelyRunsOn() {
        Clock.start(build.id, ctx, from: ago(16 * 60))
        Clock.lastActive = ago(30)
        XCTAssertFalse(Clock.settle(ctx))
        XCTAssertTrue(Clock.isRunning)
    }

    func testAnAutoSwitchLeavesALaterStartAlone() throws {
        let now = Calendar.current.dateComponents([.hour, .minute], from: .now)
        let minutes = now.hour! * 60 + now.minute!
        try XCTSkipIf(minutes < 60, "Too close to midnight to have an earlier time today")
        work.rules = [AutoRule(hour: (minutes - 40) / 60, minute: (minutes - 40) % 60, days: .everyDay)]
        try ctx.save()
        Clock.start(build.id, ctx, from: ago(10))
        XCTAssertNil(Clock.autoCheck(ctx))
        XCTAssertEqual(Clock.activeModeID, build.id)
        // One that was already going when the time came does switch.
        Store.defaults.removeObject(forKey: "fired")
        Clock.runningSince = ago(55)
        XCTAssertEqual(Clock.autoCheck(ctx)?.id, work.id)
        XCTAssertTrue(Clock.startedByApp)
    }
}

@MainActor
final class WatchTests: ClockCase {
    func testATapOutOfRangeCountsFromTheTap() {
        Clock.start(build.id, ctx, from: ago(120))
        Clock.changedAt = ago(120)
        WatchLink.perform("pause", id: nil, tapped: ago(60), ctx)
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.01)
        WatchLink.perform("pause", id: nil, tapped: ago(50), ctx)
        XCTAssertFalse(Clock.isRunning, "Pausing twice is still paused")
        WatchLink.perform("start", id: work.id, tapped: ago(40), ctx)
        XCTAssertEqual(Clock.activeModeID, work.id)
        XCTAssertEqual(Clock.runningSince!.timeIntervalSince(ago(40)), 0, accuracy: 1)
    }

    func testATapFromBeforeTheLastChangeIsIgnored() {
        Clock.start(build.id, ctx, from: ago(5))
        WatchLink.perform("pause", id: nil, tapped: ago(60), ctx)
        XCTAssertTrue(Clock.isRunning)
    }

    func testRingsMoveAndStartTheDayEmpty() {
        let m = WatchState.Mode(id: UUID(), name: "Build", hex: "#2626D1", progress: 0.5, seconds: 1800, goal: 3600)
        let noon = at("2025-06-10 12:00")
        var s = WatchState(modes: [m], active: m.id, since: at("2025-06-10 11:30"), sent: noon)
        XCTAssertEqual(s.progress(m, at: noon), 0.5, accuracy: 0.001)
        XCTAssertEqual(s.progress(m, at: at("2025-06-10 12:15")), 0.75, accuracy: 0.001)
        XCTAssertEqual(s.stretches(at: at("2025-06-10 12:15")).last?.end, at("2025-06-10 12:15"))
        s.since = nil
        XCTAssertEqual(s.progress(m, at: at("2025-06-11 07:00")), 0)
        XCTAssertTrue(s.stretches(at: at("2025-06-11 07:00")).isEmpty)
    }
}

@MainActor
final class CalendarTests: ClockCase {
    private func event(_ m: Mode, _ from: String, _ to: String, tapped: String) {
        CalendarSwitch.apply(modeID: m.id, key: "\(m.name)\(from)", start: at(from), end: at(to), ctx, now: at(tapped))
    }

    func testAStretchStartedAfterTheEventStays() {
        event(work, "2025-06-10 09:00", "2025-06-10 09:30", tapped: "2025-06-10 09:01")
        Clock.pause(ctx, at: at("2025-06-10 09:25"))
        Clock.start(work.id, ctx, from: at("2025-06-10 09:45"))
        CalendarSwitch.settle(ctx, now: at("2025-06-10 10:30"))
        XCTAssertEqual(Clock.runningSince, at("2025-06-10 09:45"))
    }

    func testBackToBackEventsEndWhereTheyShould() {
        event(work, "2025-06-10 09:00", "2025-06-10 10:00", tapped: "2025-06-10 09:01")
        event(build, "2025-06-10 10:00", "2025-06-10 11:00", tapped: "2025-06-10 10:01")
        CalendarSwitch.settle(ctx, now: at("2025-06-10 11:30"))
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(sessions().map(\.modeID), [work.id, build.id])
        XCTAssertEqual(hours(sessions()), 2, accuracy: 0.01)
    }

    func testAnEventInsideAnotherGoesBackToIt() {
        event(work, "2025-06-10 09:00", "2025-06-10 12:00", tapped: "2025-06-10 09:01")
        event(build, "2025-06-10 10:00", "2025-06-10 11:00", tapped: "2025-06-10 10:01")
        CalendarSwitch.settle(ctx, now: at("2025-06-10 12:30"))
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(sessions().map(\.modeID), [work.id, build.id, work.id])
        XCTAssertEqual(sessions().last?.end, at("2025-06-10 12:00"))
    }

    func testOverlappingEventsInOneModeLastUntilTheLaterEnd() {
        Clock.activeModeID = build.id
        Clock.start(build.id, ctx, from: at("2025-06-10 08:00"))
        event(work, "2025-06-10 09:00", "2025-06-10 10:00", tapped: "2025-06-10 09:01")
        event(work, "2025-06-10 09:30", "2025-06-10 11:00", tapped: "2025-06-10 09:31")
        CalendarSwitch.settle(ctx, now: at("2025-06-10 10:30"))
        XCTAssertEqual(Clock.activeModeID, work.id)
        CalendarSwitch.settle(ctx, now: at("2025-06-10 11:30"))
        XCTAssertEqual(Clock.activeModeID, build.id)
        XCTAssertEqual(Clock.runningSince, at("2025-06-10 11:00"))
    }

    func testOverlappingEventsInTwoModesGoBackPastBoth() {
        Clock.start(build.id, ctx, from: at("2025-06-10 08:00"))
        let gym = Mode(name: "Gym", colorHex: "#9CC3E6", order: 2)
        ctx.insert(gym)
        event(work, "2025-06-10 09:00", "2025-06-10 10:00", tapped: "2025-06-10 09:01")
        event(gym, "2025-06-10 09:30", "2025-06-10 11:00", tapped: "2025-06-10 09:31")
        CalendarSwitch.settle(ctx, now: at("2025-06-10 11:30"))
        XCTAssertEqual(Clock.activeModeID, build.id)
        XCTAssertEqual(Clock.runningSince, at("2025-06-10 11:00"))
    }
}

@MainActor
final class OverrunTests: ClockCase {
    /// Stopped before the event, so its end stops the clock again.
    private func event(from: Double, to: Double) {
        CalendarSwitch.apply(modeID: work.id, key: "over\(from)", start: ago(from), end: ago(to), ctx, now: ago(from - 1))
    }

    func testPausingLateAfterAnEventAsksAboutTheRest() throws {
        event(from: 100, to: 10)
        Clock.settle(ctx, stopping: true)
        Clock.stop(ctx)
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(hours(sessions()) * 60, 90, accuracy: 0.1)
        let ask = try XCTUnwrap(Clock.unsure.first)
        XCTAssertEqual(Clock.unsure.count, 1)
        XCTAssertEqual(ask.mode, work.id)
        XCTAssertEqual(ask.to.timeIntervalSince(ask.from), 600, accuracy: 2)
        XCTAssertTrue(Clock.stands(ask, ctx))
        Clock.answer(ask, yes: true, ctx)
        XCTAssertEqual(hours(sessions()) * 60, 100, accuracy: 0.1)
        XCTAssertFalse(Clock.isRunning, "You paused it, so a yes doesn't start it again")
    }

    func testAMinuteOrTwoOverIsntWorthAsking() {
        event(from: 60, to: 3)
        Clock.settle(ctx, stopping: true)
        XCTAssertTrue(Clock.unsure.isEmpty)
    }

    func testAnEventThatEndsByItselfAsksNothing() {
        event(from: 100, to: 30)
        Clock.settle(ctx)
        XCTAssertFalse(Clock.isRunning)
        XCTAssertTrue(Clock.unsure.isEmpty)
    }

    func testOpeningTheAppSoonAfterAnEventAsks() throws {
        event(from: 100, to: 30)
        let since = Clock.runningSince
        XCTAssertNotNil(CalendarSwitch.settle(ctx))
        Clock.askAfterEvent(since: since, ctx)
        let ask = try XCTUnwrap(Clock.unsure.first)
        XCTAssertEqual(ask.to.timeIntervalSince(ask.from), 1800, accuracy: 5)
        Clock.answer(ask, yes: true, ctx)
        XCTAssertEqual(hours(sessions()) * 60, 100, accuracy: 0.2)
    }

    func testOpeningItTheNextMorningDoesnt() {
        event(from: 900, to: 800)
        let since = Clock.runningSince
        _ = CalendarSwitch.settle(ctx)
        Clock.askAfterEvent(since: since, ctx)
        XCTAssertTrue(Clock.unsure.isEmpty)
    }

    func testAnAskSavedBeforeStillOpens() throws {
        let old = #"[{"id":"\#(UUID().uuidString)","mode":"\#(work.id.uuidString)","pieces":[{"start":0,"end":60}],"counted":false}]"#
        XCTAssertNil(try JSONDecoder().decode([Unsure].self, from: Data(old.utf8)).first?.afterEvent)
    }
}

@MainActor
final class CountingTests: ClockCase {
    private func task(_ title: String, days: Set<Int> = [], habit: Bool = false) -> TaskItem {
        let t = TaskItem(modeID: work.id, projectID: nil, title: title, createdAt: at("2025-06-01 09:00"))
        t.repeatSet = days
        t.isHabit = habit
        ctx.insert(t)
        return t
    }

    func testRepeatsCountOnEachDayAndHabitsDont() {
        let once = task("Once"), often = task("Often", days: Set(1...7)), habit = task("Habit", days: Set(1...7), habit: true)
        once.setDone(true, on: at("2025-06-10 09:00"))
        for d in ["2025-06-09 09:00", "2025-06-10 09:00"] { often.setDone(true, on: at(d)); habit.setDone(true, on: at(d)) }
        // The morning after, it's open again, and yesterday still counts it.
        often.done = false; often.doneAt = nil
        let days = TaskItem.cleared([once, often, habit], since: .distantPast)
        XCTAssertEqual(days[at("2025-06-10 00:00")]?.map(\.title).sorted(), ["Often", "Once"])
        XCTAssertEqual(days[at("2025-06-09 00:00")]?.map(\.title), ["Often"])
        XCTAssertEqual(days.count, 2)
        XCTAssertEqual(TaskItem.cleared([once, often], since: at("2025-06-10 00:00")).count, 1)
    }

    func testACountedHabitStopsAtItsTarget() {
        let t = task("Water", days: Set(1...7), habit: true)
        t.target = 3
        for _ in 1...5 { t.logOne() }
        XCTAssertEqual(t.count(), 3)
        XCTAssertTrue(t.done)
    }

    /// Two phones' copies can meet with today's tick in one and "open" in the other. It has to be possible to finish.
    func testAFullHabitThatShowsOpenIsPutRight() throws {
        let t = task("Water", days: Set(1...7), habit: true)
        t.target = 2
        t.logOne(); t.logOne()
        t.done = false; t.doneAt = nil
        t.logOne()
        XCTAssertTrue(t.done, "one tap finishes it")
        XCTAssertEqual(t.count(), 2)
        t.done = false; t.doneAt = nil
        try ctx.save()
        Store.resetRoutines(ctx)
        XCTAssertTrue(t.done, "and so does opening the app")
    }

    func testEveryDayAtOnceMatchesOneAtATime() {
        run(work, "2025-06-10 09:00", "2025-06-10 11:00")
        run(build, "2025-06-10 22:00", "2025-06-11 02:00")
        ctx.insert(SimpleComplex.Session(modeID: work.id, start: at("2025-06-10 10:00"), end: at("2025-06-10 12:00")))
        let all = Clock.byDay(sessions())
        for d in ["2025-06-10 00:00", "2025-06-11 00:00"] {
            let one = Clock.spans(on: at(d), ctx)
            XCTAssertEqual(all[at(d)]?.map(\.start), one.map(\.start))
            XCTAssertEqual(all[at(d)]?.map(\.end), one.map(\.end))
        }
        XCTAssertEqual(all.count, 2)
    }

    func testEveryColourHasItsOwnName() {
        XCTAssertEqual(Set(Palette.swatches.map(Palette.name)).count, Palette.swatches.count)
        XCTAssertFalse(Palette.swatches.map(Palette.name).contains(Palette.name("#123456")))
    }
}

@MainActor
final class GrokUndoTests: ClockCase {
    private func all() -> [TaskItem] { (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? [] }
    private func suggest(_ type: String, _ p: Suggestion.Payload) -> Suggestion {
        Suggestion(id: "test", type: type, payload: p, note: nil, from_label: "Grok", created_at: nil)
    }

    func testASplitCanBeTakenBack() throws {
        let t = TaskItem(modeID: build.id, projectID: site.id, title: "Big one")
        t.note = "Keep me"
        ctx.insert(t)
        let id = t.id
        let s = suggest("add_tasks", .init(mode: "Build", tasks: ["One", "Two"], replaces: id.uuidString))
        XCTAssertTrue(s.opensFirst, "It shows what it would do first")
        _ = try GrokLink.shared.apply(s, ctx)
        XCTAssertEqual(Set(all().map(\.title)), ["One", "Two"])
        try XCTUnwrap(GrokLink.shared.undo)()
        XCTAssertEqual(all().map(\.title), ["Big one"])
        XCTAssertEqual(all().first?.id, id)
        XCTAssertEqual(all().first?.note, "Keep me")
        XCTAssertEqual(all().first?.projectID, site.id)
    }

    func testAMoveAndADeletedModeCanBeTakenBack() throws {
        let t = TaskItem(modeID: build.id, projectID: site.id, title: "Mine")
        ctx.insert(t)
        _ = try GrokLink.shared.apply(suggest("move_task", .init(mode: "Work", task_id: t.id.uuidString)), ctx)
        XCTAssertEqual(t.modeID, work.id)
        try XCTUnwrap(GrokLink.shared.undo)()
        XCTAssertEqual(t.modeID, build.id)
        XCTAssertEqual(t.projectID, site.id)
        _ = try GrokLink.shared.apply(suggest("remove_mode", .init(mode: "Build")), ctx)
        XCTAssertEqual(Store.modes(ctx).map(\.name), ["Work"])
        try XCTUnwrap(GrokLink.shared.undo)()
        XCTAssertEqual(Store.modes(ctx).map(\.name), ["Work", "Build"])
        XCTAssertEqual(all().map(\.title), ["Mine"])
    }
}

@MainActor
final class KeepingThingsTests: ClockCase {
    private func all() -> [TaskItem] { (try? ctx.fetch(FetchDescriptor<TaskItem>())) ?? [] }

    func testDeletingAModeKeepsHabits() {
        let water = TaskItem(modeID: work.id, projectID: nil, title: "Water")
        water.isHabit = true
        water.setRepeat(Set(1...7))
        ctx.insert(water)
        ctx.insert(TaskItem(modeID: work.id, projectID: nil, title: "Invoice"))
        Store.deleteMode(work, ctx)
        XCTAssertEqual(all().map(\.title), ["Water"])
        XCTAssertEqual(all().first?.modeID, build.id)
    }

    func testADeletedModeKeepsItsNameForPastTime() throws {
        run(build, "2025-06-10 09:00", "2025-06-10 10:00")
        ctx.insert(TaskItem(modeID: build.id, projectID: site.id, title: "Open"))
        let old = TaskItem(modeID: build.id, projectID: site.id, title: "Done")
        old.setDone(true)
        ctx.insert(old)
        try ctx.save()
        let id = build.id
        let undo = Store.removable(build, ctx)
        Store.deleteMode(build, ctx)
        XCTAssertEqual(Store.modes(ctx).map(\.id), [work.id])
        XCTAssertNil(Store.mode(id, ctx))
        XCTAssertNil(Store.mode(byName: "Build", ctx))
        XCTAssertEqual(try ctx.fetch(FetchDescriptor<Mode>(predicate: Mode.live)).map(\.id), [work.id], "The screens' lists agree")
        XCTAssertEqual(Store.everyMode(ctx).first { $0.id == id }?.name, "Build")
        XCTAssertEqual(all().map(\.title), ["Done"], "Only the open task goes")
        Clock.start(id, ctx)
        XCTAssertFalse(Clock.isRunning, "An old widget can't start it")
        undo()
        XCTAssertEqual(Set(Store.modes(ctx).map(\.id)), [work.id, id])
        XCTAssertEqual(Set(all().map(\.title)), ["Open", "Done"])
    }

    func testATickedRepeatGoesWithItsModeAndBack() throws {
        let bills = TaskItem(modeID: build.id, projectID: nil, title: "Bills")
        bills.setRepeat(Set(1...7))
        bills.setDone(true)
        ctx.insert(bills)
        try ctx.save()
        Clock.start(build.id, ctx, from: ago(60))
        let id = build.id
        let undo = Store.removable(build, ctx)
        Store.deleteMode(build, ctx)
        XCTAssertTrue(all().isEmpty, "It can't turn up in another mode tomorrow")
        XCTAssertFalse(Clock.isRunning)
        undo()
        XCTAssertEqual(all().map(\.title), ["Bills"])
        XCTAssertTrue(Clock.isRunning)
        XCTAssertEqual(Clock.activeModeID, id)
    }

    func testAModeDeletedOnTheOtherPhone() throws {
        Clock.start(build.id, ctx, from: ago(60))
        ctx.insert(TaskItem(modeID: build.id, projectID: nil, title: "Added here"))
        build.isGone = true
        try ctx.save()
        Store.leaveGoneModes(ctx)
        XCTAssertFalse(Clock.isRunning)
        XCTAssertEqual(Clock.activeModeID, work.id)
        XCTAssertEqual(hours(sessions()), 1, accuracy: 0.01, "Its time is kept")
        XCTAssertEqual(all().first?.modeID, work.id)
    }

    func testTimeOffIsYourChoice() {
        let m = Mode(name: "Off", colorHex: "#C5CDC5", order: 2)
        XCTAssertTrue(m.isRest)
        m.isRest = true
        m.name = "Family"
        XCTAssertTrue(m.isRest, "A new name doesn't make it work")
        m.isRest = false
        m.name = "Off"
        XCTAssertFalse(m.isRest)
        m.isGone = true
        XCTAssertFalse(m.isRest)
        m.isGone = false
        XCTAssertEqual(m.symbol, "mode.busy")
    }

    func testTheTaskFieldReadsTheDay() throws {
        let now = at("2025-06-10 12:00")
        let a = QuickAdd.add("Send the invoice tomorrow #Website", mode: work.id, project: nil, at: now, ctx)
        XCTAssertEqual(a.task.title, "Send the invoice")
        XCTAssertEqual(a.task.focusDay, "2025-06-11")
        XCTAssertEqual(a.task.modeID, build.id)
        XCTAssertEqual(a.task.projectID, site.id)
        XCTAssertEqual(a.note, "Tomorrow · Website")
        QuickAdd.asTyped(a.task, "Send the invoice tomorrow #Website", mode: work.id, project: nil)
        XCTAssertEqual(a.task.title, "Send the invoice tomorrow #Website")
        XCTAssertEqual(a.task.focusDay, "")
        XCTAssertEqual(a.task.modeID, work.id)
        let b = QuickAdd.add("Water the plants every Sunday", mode: work.id, project: nil, at: now, ctx)
        XCTAssertEqual(b.task.repeatSet, [1])
        let plain = QuickAdd.add("Read the Friday report", mode: work.id, project: nil, at: now, ctx)
        XCTAssertNil(plain.note)
    }

    func testTheLastModeStays() {
        Store.deleteMode(work, ctx)
        Store.deleteMode(build, ctx)
        XCTAssertEqual(Store.modes(ctx).count, 1)
    }

    func testDeletedOffTimeIsStillOff() throws {
        let off = Mode(name: "Off", colorHex: "#C5CDC5", order: 2)
        ctx.insert(off)
        try ctx.save()
        let id = off.id
        Store.deleteMode(off, ctx)
        XCTAssertTrue(Store.restIDs(Store.modes(ctx)).contains(id))
    }

    func testStartingModesGiveWayToYoursFromICloud() throws {
        // What a new phone makes for itself, with an hour already logged in it.
        let w = Mode(name: "Work", colorHex: "#4A4744", order: 0), b = Mode(name: "Build", colorHex: "#2626D1", order: 1)
        ctx.insert(w); ctx.insert(b)
        // Yours, from the old phone.
        for m in [work!, build!] { ctx.insert(SimpleComplex.Session(modeID: m.id, start: ago(30 * 1440), end: ago(30 * 1440 - 60))) }
        ctx.insert(TaskItem(modeID: b.id, projectID: nil, title: "New"))
        ctx.insert(SimpleComplex.Session(modeID: b.id, start: ago(90), end: ago(30)))
        try ctx.save()
        Clock.activeModeID = b.id
        Store.defaults.set([w.id.uuidString, b.id.uuidString], forKey: "seed.modes")
        Store.defaults.set(Date.now.timeIntervalSince1970, forKey: "seed.at")
        Store.tidySeeds(ctx)
        XCTAssertEqual(Set(Store.modes(ctx).map(\.id)), [work.id, build.id])
        XCTAssertEqual(Clock.activeModeID, build.id)
        XCTAssertEqual(all().first?.modeID, build.id)
        XCTAssertEqual(sessions().filter { $0.modeID == build.id }.count, 2)
        XCTAssertEqual(sessions().count, 3)
        XCTAssertEqual(Store.projects(ctx).count, 2)
    }

    func testTwoNewPhonesKeepOneSetBetweenThem() throws {
        // Each phone made its own starting modes and iCloud swapped them. Each tidies on its own;
        // what one takes away, the other must keep.
        let other = [Mode(name: "Work", colorHex: "#4A4744", order: 0), Mode(name: "Build", colorHex: "#2626D1", order: 1)]
        other.forEach(ctx.insert)
        try ctx.save()
        let mine = [work!, build!]
        func tidied(_ seeds: [Mode]) throws -> Set<UUID> {
            let before = Set(Store.modes(ctx).map(\.id))
            let kept = Store.modes(ctx).map { ($0.id, $0.name, $0.colorHex, $0.order) }
            Store.defaults.set(seeds.map(\.id.uuidString), forKey: "seed.modes")
            Store.defaults.set(Date.now.timeIntervalSince1970, forKey: "seed.at")
            Store.tidySeeds(ctx)
            let gone = before.subtracting(Store.modes(ctx).map(\.id))
            for k in kept where gone.contains(k.0) {
                let m = Mode(name: k.1, colorHex: k.2, order: k.3)
                m.id = k.0
                ctx.insert(m)
            }
            try ctx.save()
            return gone
        }
        let otherIDs = other.map(\.id.uuidString)
        let a = try tidied(mine)
        let b = try tidied(Store.modes(ctx).filter { otherIDs.contains($0.id.uuidString) })
        XCTAssertTrue(a.isDisjoint(with: b))
        XCTAssertEqual(a.count + b.count, 2)
    }

    func testAFreshInstallKeepsItsStartingModes() throws {
        Store.defaults.set([work.id.uuidString, build.id.uuidString], forKey: "seed.modes")
        Store.defaults.set(Date.now.timeIntervalSince1970, forKey: "seed.at")
        // Halfway through typing "Workshop" as a new mode's name.
        ctx.insert(Mode(name: "Work", colorHex: "#9CC3E6", order: 2))
        try ctx.save()
        Store.tidySeeds(ctx)
        XCTAssertEqual(Store.modes(ctx).count, 3)
    }

    func testLongStreaksKeepCounting() {
        let t = TaskItem(modeID: work.id, projectID: nil, title: "Read", createdAt: at("2025-01-01 08:00"))
        t.setRepeat(Set(1...7), now: at("2025-01-01 08:00"))
        ctx.insert(t)
        let first = at("2025-01-01 20:00")
        for d in 0..<100 { t.setDone(true, on: Calendar.current.date(byAdding: .day, value: d, to: first)!) }
        XCTAssertEqual(t.streak(now: Calendar.current.date(byAdding: .day, value: 99, to: first)!), 100)
    }

    func testMakingAnOldTaskRepeatStartsItsRecordToday() {
        let t = TaskItem(modeID: work.id, projectID: nil, title: "Stretch", createdAt: at("2025-06-01 08:00"))
        let now = at("2025-06-20 09:00")
        t.setDone(true, on: at("2025-06-20 08:00"))
        t.setRepeat(Set(1...7), now: now)
        XCTAssertEqual(t.record(now: now).0, 1)
        XCTAssertEqual(t.record(now: now).1, 1)
        XCTAssertEqual(t.streak(now: now), 1)
    }

    func testLoweringTheTargetTicksIt() {
        let t = TaskItem(modeID: work.id, projectID: nil, title: "Water")
        t.setRepeat(Set(1...7))
        t.setTarget(8)
        t.addCount(5)
        t.setTarget(4)
        XCTAssertTrue(t.done)
        t.setTarget(6)
        XCTAssertFalse(t.done)
    }

    func testTitlesKeepTheirNumbers() {
        XCTAssertEqual(CaptureParser.clean("1.1 release notes"), "1.1 release notes")
        XCTAssertEqual(CaptureParser.clean("3.5mm cable"), "3.5mm cable")
        XCTAssertEqual(CaptureParser.clean("1. Buy milk"), "Buy milk")
    }

    func testADayThatEndsAfterMidnight() {
        DayWrap.minutes = 60
        XCTAssertFalse(DayWrap.isEvening(at("2025-06-10 10:00")))
        XCTAssertTrue(DayWrap.isEvening(at("2025-06-10 01:30")))
        DayWrap.minutes = 18 * 60
        XCTAssertTrue(DayWrap.isEvening(at("2025-06-10 19:00")))
        XCTAssertEqual(DayWrap.tomorrowKey(at("2025-06-10 00:30")), "2025-06-10", "Before 4am, tomorrow is the day that's begun")
        XCTAssertEqual(DayWrap.tomorrowKey(at("2025-06-10 19:00")), "2025-06-11")
    }
}
