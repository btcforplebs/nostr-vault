import XCTest

/// Logen, 2026-12-23: the WoT tab's live button is at the bottom left on one
/// line; the Vault's first list is "Recent"; the dashboard is the page's own
/// button, and a row in the list only where a page has no such button.
final class VaultListAndLiveCornerTests: XCTestCase {
    private func read(_ path: String) throws -> String {
        try MotionBarsSource.read("HavenApp/Views/" + path)
    }

    /// The keyboard layer fills the page, so it decides the corner.
    func testEachWotButtonKeepsItsOwnCorner() throws {
        let page = try read("TrustWeb/TrustWebView.swift")
        let live = try XCTUnwrap(page.range(of: "liveHUD.padding"))
        XCTAssertTrue(page[live.upperBound...].prefix(160).contains("OffOtherKeyboards(alignment: .bottomLeading)"))
        let row = try read("Music/FloatingButtonRow.swift")
        XCTAssertTrue(row.contains("maxHeight: .infinity, alignment: alignment)"))
        XCTAssertTrue(row.contains("var alignment: Alignment = .bottomTrailing"))
    }

    func testTheLiveNumberStaysOnOneLineClearOfMyWeb() throws {
        let button = try read("TrustWeb/WotLiveButton.swift")
        XCTAssertTrue(button.contains("ViewThatFits(in: .horizontal)"))
        XCTAssertTrue(button.contains("WholePoints { counts(word: true) }"))
        XCTAssertTrue(button.contains(".lineLimit(1)\n            .foregroundStyle(.white)"))
        XCTAssertTrue(button.contains("myWebButton.hidden().layoutPriority(1)"))
    }

    func testTheFirstListIsRecentAndTheTabIsStillVault() throws {
        XCTAssertTrue(try read("Vault/VaultTabView.swift").contains("self == .activity ? \"Recent\" : rawValue.capitalized"))
        let bar = try MotionBarsSource.read("HavenApp-iOS/Shell/BottomTabBar.swift")
        XCTAssertTrue(bar.contains("tabItemLabel(index: 4, title: \"Vault\""))
    }

    /// Every page with the list has a way to the dashboard: its button, or the row.
    func testTheDashboardRowIsOnlyWhereThereIsNoButton() throws {
        let pill = try read("Vault/VaultTabView.swift")
        XCTAssertTrue(pill.contains("var listsDashboard = false"))
        XCTAssertTrue(pill.contains("if listsDashboard {\n                Divider()"))
        XCTAssertTrue(try read("Vault/VaultToolbar.swift").contains("listsDashboard: !showsFloatingVaultButton"))
        XCTAssertTrue(try read("MediaGallery/MediaGalleryView.swift").contains("listsDashboard: !showsDashboardButton"))
        XCTAssertTrue(try read("Vault/EmojiVaultView.swift").contains("listsDashboard: true"))
        let mac = try read("MacGlass/MacVaultFold.swift")
        XCTAssertFalse(mac.contains("listsDashboard"))
        XCTAssertTrue(mac.contains("post(name: .openRelayDashboard"))
    }
}
