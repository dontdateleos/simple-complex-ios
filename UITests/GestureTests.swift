import XCTest

/// The things only a finger can check: swiping, dragging, undoing. Each starts from the made-up day in App/Shots.swift.
final class GestureTests: XCTestCase {
    private func open(_ args: String...) -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchArguments = args
        app.launch()
        return app
    }

    /// A test that stops while the phone is on its side would leave it there for the next one.
    override func tearDown() async throws {
        await MainActor.run { XCUIDevice.shared.orientation = .portrait }
    }

    private func task(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "task-\(title)").firstMatch
    }

    private func gone(_ e: XCUIElement) -> Bool {
        // The runner can take seconds to answer one question. A row that's stuck is still there at the end.
        let from = Date.now
        let ok = e.waitForNonExistence(timeout: 15)
        print("Test Case row gone: \(ok) after \(String(format: "%.1f", Date.now.timeIntervalSince(from)))s (passed or failed below)")
        return ok
    }

    /// True once `check` is, within 15 seconds.
    private func settles(_ what: String, _ check: () -> Bool) -> Bool {
        let from = Date.now
        var ok = check()
        while !ok && Date.now.timeIntervalSince(from) < 15 {
            RunLoop.current.run(until: .now.addingTimeInterval(0.3))
            ok = check()
        }
        print("Test Case \(what): \(ok) after \(String(format: "%.1f", Date.now.timeIntervalSince(from)))s (passed or failed below)")
        return ok
    }

    @MainActor
    func testSwipeDeleteAndUndo() {
        let app = open("-shots", "focus", "-shotMode", "Work", "-holdToast")
        let t = task("Read the new brief", app)
        XCTAssertTrue(t.waitForExistence(timeout: 20))
        // More than once: a list that misses a delete only does it now and then.
        for round in 1...4 {
            t.swipeLeft()
            let delete = app.buttons["Delete"].firstMatch
            XCTAssertTrue(delete.waitForExistence(timeout: 10), "a swipe left shows Delete, round \(round)")
            XCTAssertTrue(app.buttons["Move"].firstMatch.exists)
            delete.tap()
            XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
            XCTAssertTrue(gone(t), "it's deleted, round \(round)")
            app.buttons["Undo"].tap()
            XCTAssertTrue(t.waitForExistence(timeout: 10), "and back, round \(round)")
        }
    }

    @MainActor
    func testLockingInTomorrowsThree() {
        let app = open("-shots", "wrap", "-shotMode", "Build", "-shotEvening", "1")
        let found = { (id: String) in app.descendants(matching: .any).matching(identifier: id).firstMatch }
        let first = found("left-Write the pricing page")
        XCTAssertTrue(first.waitForExistence(timeout: 20))
        first.tap()
        XCTAssertTrue(found("pick-1").waitForExistence(timeout: 10), "a tap makes it the first")
        let field = app.textFields["Tap one below, or type it"]
        field.tap()
        field.typeText("Ring the bank\n")
        XCTAssertTrue(found("pick-2").waitForExistence(timeout: 10), "a typed one is the second")
        field.typeText("Pack the van\n")
        XCTAssertTrue(found("pick-3").waitForExistence(timeout: 10))
        XCTAssertTrue(gone(field), "three is the most")
        app.buttons["Take Ring the bank out"].firstMatch.tap()
        XCTAssertTrue(gone(found("pick-3")))
    }

    @MainActor
    func testTheThreeComeUpOneAtATime() {
        let app = open("-shots", "focus", "-shotMode", "Build", "-shotThree", "1")
        let start = app.buttons["Start the clock on Send the invoice"]
        XCTAssertTrue(start.waitForExistence(timeout: 20))
        XCTAssertTrue(settles("ready") { start.isEnabled })
        start.tap()
        let done = app.descendants(matching: .any).matching(identifier: "three").firstMatch.buttons["Mark Send the invoice done"]
        XCTAssertTrue(done.waitForExistence(timeout: 10), "it becomes Done once the clock is there")
        done.tap()
        XCTAssertTrue(app.buttons["Start the clock on Finish the quarterly review"].waitForExistence(timeout: 10), "then the next, in its own mode")
    }

    @MainActor
    func testTickAndUndo() {
        let app = open("-shots", "focus", "-shotMode", "Work", "-holdToast")
        XCTAssertTrue(task("Read the new brief", app).waitForExistence(timeout: 20))
        let open = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Mark ' AND label ENDSWITH ' done' AND NOT (label ENDSWITH ' not done')"))
        let before = open.count
        open.firstMatch.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
        XCTAssertTrue(settles("ticked") { open.count == before - 1 })
        app.buttons["Undo"].tap()
        XCTAssertTrue(settles("unticked") { open.count == before }, "\(open.count) open, wanted \(before)")
    }

    @MainActor
    func testDragToReorder() {
        // The made-up finger sometimes loses its hold: a slow launch, or the menu opening just as it moves.
        // So it gets three goes, each from a fresh start. A drag that never works still fails.
        for _ in 1...3 {
            let app = open("-shots", "focus", "-shotMode", "Work")
            let first = task("Finish the quarterly review", app), last = task("Read the new brief", app)
            XCTAssertTrue(last.waitForExistence(timeout: 20))
            XCTAssertLessThan(first.frame.minY, last.frame.minY)
            let from = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
            let to = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.1))
            from.press(forDuration: 0.6, thenDragTo: to, withVelocity: .default, thenHoldForDuration: 0.5)
            let x = expectation(for: NSPredicate { _, _ in first.exists && last.exists && first.frame.minY > last.frame.minY }, evaluatedWith: nil)
            if XCTWaiter().wait(for: [x], timeout: 6) == .completed { return }
        }
        XCTFail("it lands below the one it was dropped under")
    }

    @MainActor
    func testTapToEdit() {
        let app = open("-shots", "focus", "-shotMode", "Work")
        let t = task("Read the new brief", app)
        XCTAssertTrue(t.waitForExistence(timeout: 20))
        t.tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 6))
        app.typeText(" twice\n")
        XCTAssertTrue(task("Read the new brief twice", app).waitForExistence(timeout: 6))
    }

    @MainActor
    func testHoldOpensTheMenu() {
        let app = open("-shots", "focus", "-shotMode", "Work", "-holdToast")
        let t = task("Read the new brief", app)
        XCTAssertTrue(t.waitForExistence(timeout: 20))
        t.press(forDuration: 1.2)
        let start = app.buttons["Start the clock on this"]
        XCTAssertTrue(start.waitForExistence(timeout: 4))
        XCTAssertTrue(app.buttons["Tomorrow"].exists)
        // Choosing one closes the menu. Left open, it holds up the test after this.
        start.tap()
        let undo = app.buttons["Undo"]
        XCTAssertTrue(undo.waitForExistence(timeout: 10), "a start can be taken back")
        undo.tap()
        XCTAssertTrue(gone(undo))
    }

    @MainActor
    func testWelcomeLeavesOnceTheClockStarts() {
        let app = open("-shots", "focus", "-shotMode", "Build", "-shotWelcome", "1")
        let card = app.descendants(matching: .any).matching(NSPredicate(format: "label BEGINSWITH 'Pick a mode. Press play.'")).firstMatch
        XCTAssertTrue(card.waitForExistence(timeout: 20))
        app.buttons["Start the clock"].firstMatch.tap()
        XCTAssertTrue(gone(card))
    }

    @MainActor
    func testNotTodayOpensAndDeletes() {
        let app = open("-shots", "focus", "-shotMode", "Admin", "-shotLater", "1", "-holdToast")
        let line = app.buttons["Not today · 1"].firstMatch
        XCTAssertTrue(line.waitForExistence(timeout: 20))
        line.tap()
        let row = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Send the weekly update'")).firstMatch
        if !row.waitForExistence(timeout: 10) { app.swipeUp() }
        XCTAssertTrue(row.waitForExistence(timeout: 5), "On screen: \(app.buttons.allElementsBoundByIndex.map { "\($0.label) \($0.frame.integral)" })")
        if !row.isHittable { app.swipeUp() }
        row.tap()
        let delete = app.buttons["Delete task"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 6))
        for _ in 1...4 where !delete.isHittable { app.swipeUp() }
        delete.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 6))
        XCTAssertTrue(gone(line), "It was the only one. On screen: \(app.buttons.allElementsBoundByIndex.map(\.label)) \(app.staticTexts.allElementsBoundByIndex.map(\.label))")
        app.buttons["Undo"].tap()
        XCTAssertTrue(line.waitForExistence(timeout: 6), "and back")
    }

    @MainActor
    func testTheFieldReadsTheDay() {
        let app = open("-shots", "focus", "-shotMode", "Work")
        let field = app.textFields["Task for Work"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        if !field.isHittable { app.swipeUp() }
        field.tap()
        field.typeText("Post the parcel tomorrow\n")
        XCTAssertTrue(task("Post the parcel", app).waitForExistence(timeout: 6))
    }

    @MainActor
    func testCaptureReadsTheDay() {
        let app = open("-shots", "capture", "-shotMode", "Admin")
        let box = app.textViews.firstMatch
        XCTAssertTrue(box.waitForExistence(timeout: 20))
        box.tap()
        box.typeText("Post the parcel tomorrow")
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "label CONTAINS 'Tomorrow'")).firstMatch.waitForExistence(timeout: 4))
        app.buttons["Add"].firstMatch.tap()
        XCTAssertTrue(task("Post the parcel", app).waitForExistence(timeout: 6))
    }

    private func step(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.textFields.matching(NSPredicate(format: "value == %@", title)).firstMatch
    }

    @MainActor
    func testAStepTypedWithoutReturnIsKept() {
        let app = open("-shots", "detail", "-shotMode", "Off")
        let field = app.textFields["Add a step"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 20))
        for _ in 1...3 where !field.isHittable { app.swipeUp() }
        field.tap()
        field.typeText("Floss")
        let done = app.buttons["Done"].firstMatch
        for _ in 1...3 where !done.isHittable { app.swipeDown() }
        done.tap()
        let row = app.buttons["Open Evening skincare"].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        XCTAssertTrue(settles("sheet closed") { row.isHittable || !done.exists })
        for _ in 1...3 where !row.isHittable { app.swipeUp() }
        row.tap()
        XCTAssertTrue(step("Floss", app).waitForExistence(timeout: 10))
    }

    @MainActor
    func testAHabitStaysOpenWhenThePhoneTurns() {
        let app = open("-shots", "focus", "-shotMode", "Work", "-holdToast")
        let walk = app.buttons["Walk"].firstMatch
        XCTAssertTrue(walk.waitForExistence(timeout: 20))
        if !walk.isHittable { app.swipeUp() }
        // A mis-tap can be taken back.
        for _ in 1...3 where !walk.isHittable { app.buttons["Water"].firstMatch.swipeLeft() }
        walk.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 10))
        app.buttons["Undo"].tap()
        XCTAssertTrue(walk.waitForExistence(timeout: 10))
        walk.press(forDuration: 1)
        let field = app.textFields["Add a step"].firstMatch
        XCTAssertTrue(field.waitForExistence(timeout: 10))
        for _ in 1...3 where !field.isHittable { app.swipeUp() }
        field.tap()
        field.typeText("Shoes")
        XCUIDevice.shared.orientation = .landscapeLeft
        // Time for it to turn, if it were going to: the app stays upright while a sheet is open.
        RunLoop.current.run(until: .now.addingTimeInterval(3))
        XCTAssertTrue(step("Shoes", app).waitForExistence(timeout: 10), "What was typed is still there")
        XCUIDevice.shared.orientation = .portrait
        RunLoop.current.run(until: .now.addingTimeInterval(3))
        XCTAssertTrue(step("Shoes", app).waitForExistence(timeout: 10), "and once it's upright again")
    }
}
