import XCTest
@testable import MediaLogic

final class FoldedDockButtonTests: XCTestCase {
    func testEachScreenGetsItsOwnButton() {
        let kinds = DockScreen.allCases.map { FoldedDockButton.on(tab: $0.tab, canSign: true) }
        XCTAssertEqual(kinds, [.compose, .compose, .compose, .myWeb, .vaultDashboard, .myRelays])
    }

    /// A read-only sign-in can't post, but still has the three pages.
    func testReadOnlyKeepsAllButPost() {
        let kinds = DockScreen.allCases.map { FoldedDockButton.on(tab: $0.tab, canSign: false) }
        XCTAssertEqual(kinds, [nil, nil, nil, .myWeb, .vaultDashboard, .myRelays])
    }

    func testRelaysSaysMyRelaysAndWoTKeepsMyWeb() {
        XCTAssertEqual(FoldedDockButton.on(tab: DockScreen.relays.tab, canSign: true)?.label, "My Relays")
        XCTAssertEqual(FoldedDockButton.on(tab: DockScreen.wot.tab, canSign: true)?.label, "My Web")
    }
}
