import XCTest

/// Lane A-W2 (RESEARCH/NV_WALLET_ZAP_SETUP_PLAN_2026_12_10.md §2c/§2d): every
/// zap bolt and every "has a wallet" check reads `WalletState`, so a
/// Cashu-only account can zap, the article and live-stream bolts no longer
/// show and then fail with no wallet, and with no wallet the bolt is hidden
/// everywhere (§4 Q3). The views are SwiftUI and not in this package, so
/// this reads their source.
final class BoltGateWiringTests: XCTestCase {
    private static let appRoot = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        .deletingLastPathComponent().appendingPathComponent("HavenApp")

    private func source(_ path: String) throws -> String {
        try String(contentsOf: Self.appRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// The bolt gates: each must ask `canZap` (wallet + switch + signer).
    private static let zapGates: [String: String] = [
        "Views/Feed/FeedNoteRow.swift": "if walletState.canZap,",
        "Views/Feed/FeedNoteRow+NoteBody.swift": "if walletState.canZap {",
        "Views/Articles/ArticleReaderView.swift": "if walletState.canZap {",
        "Views/Live/LiveStreamPlayerView.swift": "if walletState.canZap {",
        "Views/Profile/PersonProfileView.swift": "if walletState.canZap, lightningAddress != nil {",
    ]

    /// Paying an invoice or a shared link needs a wallet, not the zap switch.
    private static let payGates = [
        "Views/Components/LightningInvoiceCard.swift",
        "Views/SharePortal/PayReviewView.swift",
    ]

    private static var all: [String] { Array(zapGates.keys) + payGates + ["Views/Profile/ProfileNoteRowHost.swift"] }

    func testEveryBoltAsksCanZap() throws {
        for (path, gate) in Self.zapGates {
            XCTAssertTrue(try source(path).contains(gate), "\(path) should gate its bolt on canZap")
        }
    }

    func testPayPathsAcceptEitherWallet() throws {
        for path in Self.payGates {
            XCTAssertTrue(try source(path).contains("private var hasWallet: Bool { walletState.hasWallet }"),
                          "\(path) should treat the built-in wallet as a wallet")
        }
    }

    /// The old gates checked the NWC link only (Cashu-only accounts got no
    /// bolt) or the post-buttons string only (bolts with no wallet).
    func testNoGateReadsTheNWCLinkOrTheOldPostButtonsString() throws {
        for path in Self.all {
            let text = try source(path)
            XCTAssertFalse(text.contains("nwcURI"), "\(path) still reads the NWC link directly")
            XCTAssertFalse(text.contains("PostButtons.showsZap"), "\(path) still reads the old post-buttons string")
            XCTAssertFalse(text.contains("rowData.hasNWC"), "\(path) still gates on NWC alone")
        }
    }

    /// Profile rows skip unchanged redraws, so they must re-resolve when
    /// the zap answer changes (wallet added or removed, switch flipped).
    func testProfileRowsFollowCanZap() throws {
        XCTAssertTrue(try source("Views/Profile/ProfileNoteRowHost.swift").contains("WalletState.shared.$canZap"))
    }
}

extension BoltGateWiringTests {
    /// Feed rows skip redraws while their data is unchanged, and flipping the
    /// zap switch changes no row data, so the row observes WalletState itself.
    func testFeedRowsObserveWalletStateLive() throws {
        XCTAssertTrue(try source("Views/Feed/FeedNoteRow.swift")
            .contains("@ObservedObject var walletState = WalletState.shared"))
    }
}
