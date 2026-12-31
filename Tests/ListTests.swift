import XCTest
import SwiftData
@testable import SimpleComplex

/// The list's order, putting things back, what Capture reads, and the exported file.
final class ListTests: ClockCase {
    private func add(_ title: String, _ minute: Double) -> TaskItem {
        let t = TaskItem(modeID: work.id, projectID: nil, title: title, createdAt: Date(timeIntervalSinceNow: -86400 + minute * 60))
        ctx.insert(t)
        return t
    }

    // MARK: Order

    func testDraggingPutsItWhereItLands() {
        let list = [add("a", 0), add("b", 1), add("c", 2)]
        func titles() -> String { TaskOrder.sorted(list).map(\.title).joined() }
        XCTAssertEqual(titles(), "abc")
        TaskOrder.place(list[0], after: true, of: list[2], in: list)
        XCTAssertEqual(titles(), "bca")
        TaskOrder.place(list[0], after: false, of: list[1], in: list)
        XCTAssertEqual(titles(), "abc")
        TaskOrder.place(list[2], after: true, of: list[0], in: list)
        XCTAssertEqual(titles(), "acb")
        XCTAssertEqual(list[0].daysOpen(), 1, "and it's as old as it was")
    }

    func testThereIsAlwaysRoomBetweenTwo() {
        let list = [add("a", 0), add("b", 1), add("c", 2)]
        for n in 0..<200 {
            let middle = TaskOrder.sorted(list)[1], last = TaskOrder.sorted(list)[2]
            TaskOrder.place(last, after: false, of: middle, in: list)
            XCTAssertEqual(TaskOrder.sorted(list)[1].id, last.id, "drag \(n)")
        }
    }

    func testTodaysTasksStayOnTop() {
        let list = [add("a", 0), add("b", 1), add("c", 2)]
        list[2].focusDay = TaskItem.dayKey(.now)
        TaskOrder.place(list[1], after: false, of: list[2], in: list)
        XCTAssertEqual(TaskOrder.sorted(list).map(\.title), ["c", "b", "a"])
    }

    func testTheScreensReadOnlyWhatTheyNeed() throws {
        let list = [add("open", 0), add("today", 1), add("old", 2)]
        list[1].setDone(true)
        list[2].setDone(true, on: at("2025-06-10 09:00"))
        try ctx.save()
        let from = Calendar.current.startOfDay(for: .now)
        func titles(_ p: Predicate<TaskItem>) throws -> [String] { try ctx.fetch(FetchDescriptor<TaskItem>(predicate: p)).map(\.title).sorted() }
        XCTAssertEqual(try titles(TaskItem.openOrFinished(since: from)), ["open", "today"])
        XCTAssertEqual(try titles(TaskItem.finished(since: from)), ["today"])
    }

    // MARK: Tomorrow's three

    func testLockingInThree() throws {
        let list = [add("a", 0), add("b", 1), add("c", 2), add("d", 3)]
        let day = TaskItem.dayKey(.now.addingTimeInterval(86400))
        func picks() -> [TaskItem] { LockIn.picks(list, on: day) }
        XCTAssertTrue(LockIn.add(list[2], on: day, to: picks()))
        XCTAssertTrue(LockIn.add(list[0], on: day, to: picks()))
        XCTAssertFalse(LockIn.add(list[0], on: day, to: picks()), "once each")
        XCTAssertTrue(LockIn.add(list[3], on: day, to: picks()))
        XCTAssertFalse(LockIn.add(list[1], on: day, to: picks()), "three is the most")
        XCTAssertEqual(picks().map(\.title), ["c", "a", "d"])
        LockIn.remove(list[2], on: day, from: picks())
        XCTAssertEqual(picks().map(\.title), ["a", "d"])
        XCTAssertEqual(list[2].focusDay, "", "back where it was")
        XCTAssertEqual(picks().map { $0.lock(on: day) }, [1, 2])
        // Planned for another day since: it's not one of the three, and it wasn't done.
        list[3].setDone(true)
        list[0].focusDay = "2099-01-01"
        XCTAssertEqual(picks().map(\.title), ["d"])
        XCTAssertEqual(LockIn.result(list, on: day).done, 1)
        XCTAssertEqual(LockIn.result(list, on: day).of, 2)
    }

    func testTheThreeLeadTheirListInOrder() {
        let list = [add("a", 0), add("b", 1), add("c", 2), add("d", 3)]
        let today = TaskItem.dayKey(.now)
        list[0].focusDay = today
        LockIn.add(list[3], on: today, to: [])
        LockIn.add(list[1], on: today, to: [list[3]])
        XCTAssertEqual(TaskOrder.sorted(list).map(\.title), ["d", "b", "a", "c"])
        TaskOrder.place(list[1], after: false, of: list[3], in: list)
        XCTAssertEqual(TaskOrder.sorted(list).map(\.title), ["b", "d", "a", "c"])
        list[1].setDone(true)
        XCTAssertEqual(TaskOrder.sorted(list).map(\.title), ["d", "a", "c", "b"])
    }

    func testAMissedDayStaysNearTheTop() {
        let list = [add("a", 0), add("b", 1)]
        list[1].focusDay = TaskItem.dayKey(Calendar.current.date(byAdding: .day, value: -1, to: .now)!)
        XCTAssertEqual(list[1].missedLabel(), "from yesterday")
        XCTAssertEqual(TaskOrder.sorted(list).map(\.title), ["b", "a"])
        list[1].focusDay = TaskItem.dayKey(Calendar.current.date(byAdding: .day, value: -9, to: .now)!)
        XCTAssertNil(list[1].missedLabel())
    }

    func testAnOldSymbolIsNotAPlace() {
        let t = add("a", 0)
        t.symbol = "drop.fill"
        XCTAssertEqual(t.sortKey, t.createdAt.timeIntervalSinceReferenceDate)
    }

    // MARK: Undo

    func testADeletedTaskComesBackWhole() throws {
        let t = add("Skincare", 0)
        t.steps = [TaskStep(title: "Oil"), TaskStep(title: "Balm")]
        t.setRepeat(Set(1...7))
        t.toggle(t.steps[0])
        t.note = "Gently"
        t.focusDay = "2030-01-01"
        try ctx.save()
        let id = t.id, copy = TaskCopy(t)
        ctx.delete(t)
        try ctx.save()
        copy.bringBack(ctx)
        let back = try XCTUnwrap(ctx.fetch(FetchDescriptor<TaskItem>(predicate: #Predicate { $0.id == id })).first)
        XCTAssertEqual(back.title, "Skincare")
        XCTAssertEqual(back.progress().0, 1)
        XCTAssertEqual(back.repeatSet.count, 7)
        XCTAssertEqual(back.note, "Gently")
        XCTAssertEqual(back.focusDay, "2030-01-01")
    }

    func testLettingGoCanBeTakenBack() throws {
        let t = add("Receipts", 0)
        t.focusDay = TaskItem.dayKey(.now)
        try ctx.save()
        let copy = TaskCopy(t)
        t.letGo()
        t.title = "Old receipts"
        try ctx.save()
        copy.putBack(ctx)
        XCTAssertFalse(t.done)
        XCTAssertFalse(t.isLetGo)
        XCTAssertTrue(t.isFocus())
        XCTAssertEqual(t.title, "Old receipts", "an edit since is kept")
    }

    // MARK: Capture

    /// 2025-06-10 is a Tuesday.
    private func read(_ s: String) -> CaptureWords.Found {
        CaptureWords.read(s, now: at("2025-06-10 10:00")) { $0 == "website" }
    }

    func testDays() {
        XCTAssertEqual(read("Send the invoice tomorrow"), .init(title: "Send the invoice", day: "2025-06-11"))
        XCTAssertEqual(read("Call Mum today."), .init(title: "Call Mum", day: "2025-06-10"))
        XCTAssertEqual(read("Call Mum on Friday"), .init(title: "Call Mum", day: "2025-06-13"))
        XCTAssertEqual(read("Call Mum on fri"), .init(title: "Call Mum", day: "2025-06-13"))
        XCTAssertEqual(read("Bins out Tuesday"), .init(title: "Bins out", day: "2025-06-17"), "today's name means next week")
    }

    func testRepeats() {
        XCTAssertEqual(read("Water the plants every Sunday"), .init(title: "Water the plants", days: [1]))
        XCTAssertEqual(read("Stand-up every weekday"), .init(title: "Stand-up", days: [2, 3, 4, 5, 6]))
        XCTAssertEqual(read("Gym every Mon, Wed and Fri"), .init(title: "Gym", days: [2, 4, 6]))
    }

    func testProjects() {
        XCTAssertEqual(read("Pick photos #Website tomorrow"), .init(title: "Pick photos", day: "2025-06-11", tag: "website"))
        XCTAssertEqual(read("Fix bug #42"), .init(title: "Fix bug #42"))
    }

    func testOrdinaryLinesAreLeftAlone() {
        for s in ["Read the Friday report", "Report due Friday", "Plan Black Friday", "Sit in the sun", "Water it every other day",
                  "Tomorrow", "every day", "#Website", "Book for Thursday", "Fix every bug"] {
            XCTAssertEqual(read(s), .init(title: s))
        }
    }

    // MARK: Export

    func testTheFile() {
        let rows = [TimeExport.Row(start: at("2025-06-10 09:00"), end: at("2025-06-10 11:10"), mode: "Work", project: ""),
                    TimeExport.Row(start: at("2025-06-10 13:30"), end: at("2025-06-10 14:10"), mode: "Build", project: "Site, \"new\"")]
        XCTAssertEqual(TimeExport.csv(rows), "date,start,end,mode,project,minutes\r\n2025-06-10,09:00,11:10,Work,,130\r\n2025-06-10,13:30,14:10,Build,\"Site, \"\"new\"\"\",40\r\n")
    }

    // MARK: Welcome

    func testTheWelcomeGoesAfterTheFirstStart() {
        XCTAssertFalse(Clock.everStarted(ctx))
        Clock.start(work.id, ctx)
        Clock.pause(ctx)
        XCTAssertTrue(Clock.everStarted(ctx), "even for a moment too short to save")
    }
}
