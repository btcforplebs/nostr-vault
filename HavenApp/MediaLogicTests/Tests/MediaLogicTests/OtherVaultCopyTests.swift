import XCTest
@testable import MediaLogic

/// Setup's "Copy from my other vault", the No answer to "New to Nostr
/// Vault?": copied or not, the relay import runs after it.
final class OtherVaultCopyTests: XCTestCase {
    private let paths: [OtherVaultCopy.Path] = [.useNostr, .browse, .full]

    /// The copy is reached from the import choice only: no new dot.
    func testNoNewStepInTheDots() {
        for path in paths {
            for isIOS in [true, false] {
                XCTAssertFalse(NewToVaultQuestion.steps(path: path, isIOS: isIOS).contains(OtherVaultCopy.step))
            }
        }
        XCTAssertEqual(OtherVaultCopy.dotStep(OtherVaultCopy.step), NewToVaultQuestion.step)
        XCTAssertEqual(OtherVaultCopy.dotStep(14), 14)
        XCTAssertEqual(OtherVaultCopy.backStep, NewToVaultQuestion.step)
    }

    func testStartDate() {
        XCTAssertEqual(OtherVaultCopy.startDate, "2020-11-01")
    }

    /// A failure lands where "No, import from my relays" goes.
    func testFallbackIsTheRelayImport() {
        XCTAssertEqual(OtherVaultCopy.afterFallback(path: .useNostr), 14)
        XCTAssertEqual(OtherVaultCopy.afterFallback(path: .full), 4)
        XCTAssertEqual(OtherVaultCopy.afterFallback(path: .browse), 4)
        for path in paths {
            XCTAssertEqual(OtherVaultCopy.afterFallback(path: path), NewToVaultQuestion.relayImportStep(path: path))
        }
    }

    func testTimeouts() {
        XCTAssertFalse(OtherVaultCopy.linkTimedOut(startedAt: 1000, now: 1179))
        XCTAssertTrue(OtherVaultCopy.linkTimedOut(startedAt: 1000, now: 1180))
        XCTAssertFalse(OtherVaultCopy.isStalled(lastProgressAt: 1000, now: 1119))
        XCTAssertTrue(OtherVaultCopy.isStalled(lastProgressAt: 1000, now: 1120))
    }

    /// Logen's wording, and no other mesh, address or role words on the
    /// copy screens (the small print is the one approved mention).
    func testWords() {
        XCTAssertEqual(OtherVaultCopy.button, "Copy from my other vault")
        XCTAssertEqual(OtherVaultCopy.smallPrint, "Links your devices, then brings your notes from your relays")
        XCTAssertEqual(OtherVaultCopy.fallbackLine, "Your other vault was not reached; getting your notes from your relays instead")
        let texts = [OtherVaultCopy.button, OtherVaultCopy.fallbackLine, OtherVaultCopy.smallPrint,
                     ImportResult.otherVaultNotReachedLine,
                     OtherVaultCopy.copyingLine(""), OtherVaultCopy.copyingLine("Logen's iPhone"),
                     MeshPairing.roleConfirmText(role: .mac, name: "Mac", setup: true),
                     MeshPairing.roleConfirmText(role: .phone, name: "", setup: true),
                     OtherVaultCopy.scanLine]
        for text in texts {
            // The page's name is the one mesh word allowed (Logen 2026-12-12).
            let plain = text.replacingOccurrences(of: "Vault Mesh Devices", with: "")
            for word in ["mesh", "fips", "npub", "address", "home vault", "role"] {
                XCTAssertFalse(plain.lowercased().contains(word), "\(word) in: \(text)")
            }
        }
        XCTAssertEqual(OtherVaultCopy.scanLine, "On your other device, open Vault Mesh Devices on its dashboard, tap Add and then Show my code.")
        XCTAssertEqual(MeshPairing.linkedDotText, "It shows a green dot under Vault Mesh Devices once both are on the mesh.")
        XCTAssertEqual(OtherVaultCopy.copyingLine(""), "Copying from your other device…")
        XCTAssertEqual(OtherVaultCopy.copyingLine("Logen's iPhone"), "Copying from Logen's iPhone…")
    }

    // MARK: Reaching the other vault (Logen 2026-11-05)

    func testBDialsAgainForAboutAMinuteBeforeFallingBack() {
        XCTAssertTrue(OtherVaultCopy.dialsAgain(startedAt: 0, now: 0))
        XCTAssertTrue(OtherVaultCopy.dialsAgain(startedAt: 0, now: 45))
        // The next dial would start past the window: fall back now.
        XCTAssertFalse(OtherVaultCopy.dialsAgain(startedAt: 0, now: 50))
        XCTAssertFalse(OtherVaultCopy.dialsAgain(startedAt: 0, now: 90))
        XCTAssertEqual(OtherVaultCopy.dialWindow, 60)
    }

    func testOnlyAWithTheMeshOnStartsSharingForTheCopy() {
        XCTAssertTrue(OtherVaultCopy.sharesAfterLink(wasA: true, meshOn: true, alreadySharing: false))
        XCTAssertFalse(OtherVaultCopy.sharesAfterLink(wasA: false, meshOn: true, alreadySharing: false), "B reads, it doesn't share")
        XCTAssertFalse(OtherVaultCopy.sharesAfterLink(wasA: true, meshOn: false, alreadySharing: false), "the Mesh switch is off")
        XCTAssertFalse(OtherVaultCopy.sharesAfterLink(wasA: true, meshOn: true, alreadySharing: true), "kiosk already on: leave it be")
    }

    func testTheCopyWindowOutlastsTheBDial() {
        XCTAssertGreaterThan(OtherVaultCopy.shareWindow, OtherVaultCopy.dialWindow + OtherVaultCopy.linkTimeout)
        XCTAssertTrue(OtherVaultCopy.keepOpenLine.hasPrefix("Keep Nostr Vault open on this device"))
    }
}
