import XCTest
@testable import MediaLogic

/// Settings › Send feedback: what goes into the private message, who gets it,
/// and what the form says about how far it got.
final class FeedbackFormTests: XCTestCase {
    private let device = FeedbackForm.deviceLine(version: "3.5.4", build: "168", device: "iPhone")

    func testItGoesToTheNostrVaultAccountNotTheDevelopersOwn() throws {
        let npub = try XCTUnwrap(Bech32.decode("npub1fa05cayzx9xze32d2nhxnp7vhf42mkvpf9zr8xa9keq35tlrps5q7k0z97"))
        XCTAssertEqual(FeedbackForm.recipient, npub.hexString)
        let settings = try AppSource.read("Views/Settings/SettingsView.swift")
        let shown = try XCTUnwrap(settings.range(of: "npub1[a-z0-9]{58}", options: .regularExpression))
        XCTAssertNotEqual(FeedbackForm.recipient, Bech32.decode(String(settings[shown]))?.hexString)
    }

    func testOneAnswerIsEnoughAndNoneOrBlanksIsNot() {
        var form = FeedbackForm(device: device)
        XCTAssertNil(form.message)
        form.answers[.worked] = "  \n "
        XCTAssertFalse(form.isAnswered)
        XCTAssertNil(form.message)
        form.answers[.next] = "Folders"
        XCTAssertTrue(form.isAnswered)
    }

    func testTheMessageIsTheAnswersInOrderAndTheDeviceLineOnly() {
        var form = FeedbackForm(device: device)
        form.answers[.next] = "Folders\n"
        form.answers[.tried] = " Backup, iPhone 15"
        XCTAssertEqual(form.message, """
        Nostr Vault feedback

        What did you try, and on which device?
        Backup, iPhone 15

        One thing you'd want next.
        Folders

        Nostr Vault 3.5.4 (168), iPhone
        """)
    }

    func testTheDeviceLineCanBeTakenOut() {
        var form = FeedbackForm(device: device)
        form.answers[.worked] = "Search"
        form.addsDevice = false
        XCTAssertEqual(form.message, "Nostr Vault feedback\n\nWhat worked well?\nSearch")
    }

    private func bubble(_ id: String, _ state: DMSendState?, _ why: String? = nil) -> DMMessage {
        DMMessage(id: id, senderPubkey: "me", content: "hi", timestamp: Date(timeIntervalSince1970: 1),
                  isFromMe: true, sendState: state, sendFailure: why)
    }

    func testProgressFollowsItsOwnBubble() {
        let other = bubble("other", .failed, "no")
        XCTAssertEqual(FeedbackProgress.of("a", in: [other, bubble("a", .sending)]), .sending)
        XCTAssertEqual(FeedbackProgress.of("a", in: [other, bubble("a", nil)]), .sent)
        XCTAssertEqual(FeedbackProgress.of("a", in: [other, bubble("a", .failed, "Not delivered: x")]), .failed("Not delivered: x"))
        XCTAssertEqual(FeedbackProgress.of("a", in: [bubble(String(repeating: "f", count: 64), nil)]), .sent,
                       "your relay's copy took the bubble's place")
    }
}
