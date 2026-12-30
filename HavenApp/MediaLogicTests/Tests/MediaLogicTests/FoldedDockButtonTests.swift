import XCTest
@testable import MediaLogic

final class FoldedDockButtonTests: XCTestCase {
    private func kinds(_ web: WebSide, canSign: Bool) -> [FoldedDockButton?] {
        DockScreen.allCases.map { FoldedDockButton.on(tab: $0.tab, web: web, canSign: canSign) }
    }

    func testEachScreenGetsItsOwnButton() {
        XCTAssertEqual(kinds(.trust, canSign: true), [.compose, .compose, .compose, .myWeb, .vaultDashboard])
        XCTAssertEqual(kinds(.relays, canSign: true), [.compose, .compose, .compose, .myRelays, .vaultDashboard])
    }

    /// A read-only sign-in can't post, but still has the other pages.
    func testReadOnlyKeepsAllButPost() {
        XCTAssertEqual(kinds(.trust, canSign: false), [nil, nil, nil, .myWeb, .vaultDashboard])
        XCTAssertEqual(kinds(.relays, canSign: false), [nil, nil, nil, .myRelays, .vaultDashboard])
    }

    func testTheRiverSaysMyRelaysAndWoTKeepsMyWeb() {
        XCTAssertEqual(FoldedDockButton.on(tab: DockScreen.wot.tab, web: .relays, canSign: true)?.label, "My Relays")
        XCTAssertEqual(FoldedDockButton.on(tab: DockScreen.wot.tab, web: .trust, canSign: true)?.label, "My Web")
    }
}
