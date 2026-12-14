import XCTest

/// By person: a person's notes act like the main timeline's. Logen 12-14:
/// "I can't like or repost" there — the rows ran the empty default
/// FeedActions, so every button did nothing.
///
/// Needs an app already set up with a THROWAWAY signing key that follows a
/// few people (it publishes one reaction as that key). Run it alone with
/// `-only-testing:UIT/ByPersonActionsTests`.
final class ByPersonActionsTests: XCTestCase {
    func testLikeFromAPersonsNotes() {
        let app = XCUIApplication(bundleIdentifier: "com.havenapp.relay")
        app.activate()
        XCTAssertTrue(FeedUITestDriving.pick("Following", in: app))
        let picker = FeedUITestDriving.feedPicker(app)
        picker.tap(); sleep(2)
        if !app.buttons["By person"].exists, app.buttons["More feeds"].exists { app.buttons["More feeds"].tap(); sleep(2) }
        app.buttons["By person"].firstMatch.tap(); sleep(6)
        if app.buttons["Skip"].exists { app.buttons["Skip"].tap(); sleep(1) }

        let person = app.buttons["byPerson.row"].firstMatch
        XCTAssertTrue(person.waitForExistence(timeout: 60), "no people in By person")
        person.tap(); sleep(4)

        // Threaded layout: open the first card's post in place; expanded
        // rows already show their buttons.
        let react = app.buttons.matching(NSPredicate(format: "label == 'React' OR label BEGINSWITH 'Your reaction'")).firstMatch
        if !react.waitForExistence(timeout: 3) {
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: 200, dy: 200)).tap(); sleep(4)
        }
        XCTAssertTrue(react.waitForExistence(timeout: 10), "no React button on the opened note")
        for label in ["Reply", "Repost", "Quote", "More"] {
            XCTAssertTrue(app.buttons[label].firstMatch.exists, "\(label) missing")
        }
        // Toggle twice (like, then back), so a rerun finds the same state.
        let before = react.label
        let frame = react.frame
        let button = { app.buttons.matching(NSPredicate(format: "label == 'React' OR label BEGINSWITH 'Your reaction'"))
            .allElementsBoundByIndex.first { $0.frame == frame } }
        react.tap(); sleep(3)
        XCTAssertNotEqual(button()?.label, before, "tapping the reaction button did nothing")
        button()?.tap(); sleep(3)
        XCTAssertEqual(button()?.label, before, "the second tap did not undo it")
    }
}
