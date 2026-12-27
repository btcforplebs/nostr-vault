import XCTest
@testable import MediaLogic

/// ⌘1 or a clicked notification took a half-filled Mac form away with its page.
@MainActor
final class FormPageHoldTests: XCTestCase {
    func testNothingFilledInGoesAtOnce() {
        var went = 0
        FormPageHold().leave { went += 1 }
        XCTAssertEqual(went, 1)
    }

    func testAFilledFormAsksAndDiscardGoes() {
        let hold = FormPageHold(), form = UUID()
        var went = 0, asked: [() -> Void] = []
        hold.hold(form, busy: false) { asked.append($0) }
        hold.leave { went += 1 }
        XCTAssertEqual(went, 0, "kept until Discard")
        XCTAssertEqual(asked.count, 1)
        // Keep editing: nothing runs, and the next try asks again.
        hold.leave { went += 1 }
        XCTAssertEqual(asked.count, 2)
        // Discard: goes once, and what it does next isn't asked about.
        asked[1]()
        XCTAssertEqual(went, 1)
        hold.leave { went += 1 }
        XCTAssertEqual(went, 2)
        XCTAssertEqual(asked.count, 2)
    }

    func testAPostingFormKeepsThePage() {
        let hold = FormPageHold(), form = UUID()
        var went = false
        hold.hold(form, busy: true) { _ in XCTFail("nothing to ask while posting") }
        hold.leave { went = true }
        XCTAssertFalse(went)
        hold.release(form)
        hold.leave { went = true }
        XCTAssertTrue(went)
    }

    func testAClosingFormDoesNotDropAnotherFormsHold() {
        let hold = FormPageHold()
        var asked = 0
        hold.hold(UUID(), busy: false) { _ in asked += 1 }
        hold.release(UUID())
        hold.leave { XCTFail("the other form is still filled in") }
        XCTAssertEqual(asked, 1)
    }

    func testTheFormsAndTheWindowUseIt() throws {
        for form in ["Views/MarketplaceSellView.swift", "Views/DivineComposeView.swift", "Views/Profile/ProfileEditView.swift"] {
            XCTAssertTrue(try AppSource.read(form).contains(".holdsMacPage(changed: "), form)
        }
        XCTAssertTrue(try AppSource.read("Views/MenuBarView.swift").contains("@HeldPage var selectedTab"))
        XCTAssertTrue(try AppSource.read("Services/LocalNotificationService.swift")
            .contains("FormPageHold.shared.leave { go(type: type, id: id, npub: npub, carried: carried) }"))
    }
}
