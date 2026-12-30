import XCTest
@testable import MediaLogic

final class WebSideTests: XCTestCase {
    func testStaysOnTheSideYouLeft() {
        for side in WebSide.allCases { XCTAssertEqual(WebSide.restored(side.rawValue), side) }
        XCTAssertEqual(WebSide.allCases.map(\.rawValue), ["trust", "relays"])
    }

    func testStartsOnTheWebOfTrust() {
        XCTAssertEqual(WebSide.restored(nil), .trust)
        XCTAssertEqual(WebSide.restored("something newer"), .trust)
    }

    func testFlipGoesThereAndBack() {
        XCTAssertEqual(WebSide.trust.other, .relays)
        XCTAssertEqual(WebSide.relays.other, .trust)
    }

    /// The dock's triple-tap: the third quick tap flips, and what it leaves is saved.
    @MainActor func testTripleTapFlipsAndIsSaved() {
        let store = WebSideStore.shared, start = store.side
        defer { store.show(start) }
        store.show(.trust)
        var taps = TabTapCounter(), now = Date(timeIntervalSince1970: 1_800_000_000)
        func tap(_ times: Int) {
            for _ in 0..<times { now += 0.2; if taps.register(tab: DockScreen.wot.tab, at: now) == 3 { store.flip() } }
            now += 2
        }
        tap(1); tap(2)
        XCTAssertEqual(store.side, .trust)
        tap(3)
        XCTAssertEqual(store.side, .relays)
        XCTAssertEqual(UserDefaults.standard.string(forKey: "nv-web-side"), "relays")
        tap(3)
        XCTAssertEqual(store.side, .trust)
    }

    func testNames() {
        XCTAssertEqual(WebSide.allCases.map(\.label), ["WoT", "WoR"])
        XCTAssertEqual(WebSide.allCases.map(\.spoken), ["Web of trust", "Web of relays"])
    }
}
