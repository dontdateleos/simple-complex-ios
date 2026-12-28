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

    private func task(_ title: String, _ app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any).matching(identifier: "task-\(title)").firstMatch
    }

    private func gone(_ e: XCUIElement) -> Bool {
        let x = expectation(for: NSPredicate(format: "exists == false"), evaluatedWith: e)
        return XCTWaiter().wait(for: [x], timeout: 6) == .completed
    }

    @MainActor
    func testSwipeDeleteAndUndo() {
        let app = open("-shots", "focus", "-shotMode", "Work")
        let t = task("Read the new brief", app)
        XCTAssertTrue(t.waitForExistence(timeout: 20))
        t.swipeLeft()
        let delete = app.buttons["Delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 4), "a swipe left shows Delete")
        XCTAssertTrue(app.buttons["Move"].firstMatch.exists)
        delete.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 4))
        XCTAssertTrue(gone(t), "it's deleted")
        app.buttons["Undo"].tap()
        XCTAssertTrue(t.waitForExistence(timeout: 4), "and back")
    }

    @MainActor
    func testTickAndUndo() {
        let app = open("-shots", "focus", "-shotMode", "Work")
        XCTAssertTrue(task("Read the new brief", app).waitForExistence(timeout: 20))
        let open = app.buttons.matching(NSPredicate(format: "label == 'Mark done'"))
        let before = open.count
        open.firstMatch.tap()
        XCTAssertTrue(app.buttons["Undo"].waitForExistence(timeout: 4))
        XCTAssertEqual(open.count, before - 1)
        app.buttons["Undo"].tap()
        let x = expectation(for: NSPredicate { _, _ in open.count == before }, evaluatedWith: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: 6), .completed)
    }

    @MainActor
    func testDragToReorder() {
        let app = open("-shots", "focus", "-shotMode", "Work")
        let first = task("Finish the quarterly review", app), last = task("Read the new brief", app)
        XCTAssertTrue(last.waitForExistence(timeout: 20))
        XCTAssertLessThan(first.frame.minY, last.frame.minY)
        let from = first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.5))
        let to = last.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 1.1))
        // Moving soon after it lifts. Held for about a second, the menu is opening and keeps the task.
        from.press(forDuration: 0.5, thenDragTo: to, withVelocity: .slow, thenHoldForDuration: 1)
        let x = expectation(for: NSPredicate { _, _ in first.frame.minY > last.frame.minY }, evaluatedWith: nil)
        XCTAssertEqual(XCTWaiter().wait(for: [x], timeout: 6), .completed, "it lands below the one it was dropped under. Menu open: \(app.buttons["Start the clock on this"].exists). \(first.frame) \(last.frame)")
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
        let app = open("-shots", "focus", "-shotMode", "Work")
        let t = task("Read the new brief", app)
        XCTAssertTrue(t.waitForExistence(timeout: 20))
        t.press(forDuration: 1.2)
        XCTAssertTrue(app.buttons["Start the clock on this"].waitForExistence(timeout: 4))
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
}
