import XCTest
@testable import MediaLogic

/// A message's photos and videos go out from the account that tapped Send, or not at all.
final class ChatSendLockTests: XCTestCase {
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private struct Refused: Error {}

    func testHoldsOnlyWhileTheSendersAccountIsActiveAndLoaded() {
        let lock = ChatSendLock(account: alice, generation: 3)
        XCTAssertTrue(lock.holds(active: alice, loaded: alice, generation: 3))
        XCTAssertTrue(lock.holds(active: alice.uppercased(), loaded: alice, generation: 3))
        XCTAssertFalse(lock.holds(active: bob, loaded: alice, generation: 3), "the signer already follows the new account")
        XCTAssertFalse(lock.holds(active: alice, loaded: bob, generation: 3), "the chats are still the other account's")
        XCTAssertFalse(lock.holds(active: alice, loaded: alice, generation: 5), "switched away and back")
        XCTAssertFalse(ChatSendLock(account: "", generation: 0).holds(active: "", loaded: "", generation: 0))
    }

    @MainActor
    func testASwitchDuringAnUploadStopsThatItemAndTheRest() async {
        let lock = ChatSendLock(account: alice, generation: 0)
        var active = alice, sentAs: [String] = []
        let mayGo = { lock.holds(active: active, loaded: active, generation: 0) }
        let run = await ChatSendRun.each(["1", "2", "3"], mayGo: mayGo) { index, _ in
            if index == 1 { active = self.bob } // the account changes while the second one uploads
            guard mayGo() else { throw ChatAccountChanged() }
            sentAs.append(active)
        }
        XCTAssertEqual(sentAs, [alice])
        XCTAssertEqual(run.stoppedAt, 1)
        XCTAssertTrue(run.failed.isEmpty, "stopped, not failed")
    }

    @MainActor
    func testASwitchBetweenItemsStopsBeforeTheNext() async {
        var same = true, ran: [Int] = []
        let run = await ChatSendRun.each([10, 20], mayGo: { same }) { index, _ in
            ran.append(index)
            same = false
        }
        XCTAssertEqual(ran, [0])
        XCTAssertEqual(run.stoppedAt, 1)
    }

    @MainActor
    func testAnOrdinaryFailureStillSendsTheRest() async {
        var ran: [Int] = []
        let run = await ChatSendRun.each([10, 20, 30], mayGo: { true }) { index, _ in
            ran.append(index)
            if index == 0 { throw Refused() }
        }
        XCTAssertEqual(ran, [0, 1, 2])
        XCTAssertEqual(run.failed.map(\.index), [0])
        XCTAssertNil(run.stoppedAt)
    }

    func testTheNoticeSaysWhatIsKept() {
        XCTAssertEqual(ChatAccountChanged.notice(words: false, items: 1),
                       "You switched account, so a photo or video wasn't sent. It's kept in the chat for the account you sent from.")
        XCTAssertTrue(ChatAccountChanged.notice(words: false, items: 3).contains("3 photos or videos weren't sent. They're kept"))
        XCTAssertTrue(ChatAccountChanged.notice(words: true, items: 0).contains("your message wasn't sent. It's kept"))
    }

    // MARK: - Private messages

    func testEveryPrivateSendCarriesTheLockToTheSigner() throws {
        let view = try AppSource.read("Views/DMThreadView.swift")
        XCTAssertTrue(view.contains("lock: dmService.sendLock(as: openedAsAccount ?? \"\")"))
        XCTAssertTrue(view.contains("ChatSendRun.each(items, mayGo: { dmService.mayGo(sender.lock) })"))
        let media = try AppSource.part(of: "Views/DM/DMMediaSender.swift", from: "private func upload(", to: "\n    }\n")
        let check = try XCTUnwrap(media.range(of: "try dmService.check(lock)"))
        let upload = try XCTUnwrap(media.range(of: "DMFileTransfer.upload("))
        XCTAssertLessThan(check.lowerBound, upload.lowerBound, "asked before anything leaves")
        for (path, start) in [("Services/DM/DMService+Sending.swift", "private func sendNIP17DM("),
                              ("Services/DM/DMService+Sending.swift", "private func sendNIP04DM("),
                              ("Services/DM/DMService+RoomSending.swift", "func sendRoomDM(")] {
            let send = try AppSource.part(of: path, from: start, to: "addSentMessage(")
            XCTAssertEqual(send.components(separatedBy: "try check(lock)").count, 3, "\(start) asks before and after signing")
        }
    }

    // MARK: - Groups

    func testAGroupSendChecksTheSendersAccountNotOnlyMembership() throws {
        let media = try AppSource.read("Views/Groups/GroupMediaSender.swift")
        XCTAssertTrue(media.contains("ChatSendRun.each(items, mayGo: { groups.mayGo(lock) })"))
        XCTAssertTrue(media.contains("extraTags: imetas + extraTags, lock: lock)"))
        XCTAssertEqual(media.components(separatedBy: "try GroupService.shared.check(lock)").count, 3,
                       "a photo and a video each ask again before the upload")
        let send = try AppSource.part(of: "Services/Groups/GroupService+Sending.swift", from: "func send(_ text", to: "transmit(event.id)")
        let check = try XCTUnwrap(send.range(of: "guard mayGo(lock)")), sign = try XCTUnwrap(send.range(of: "await sign("))
        XCTAssertLessThan(check.lowerBound, sign.lowerBound)
        XCTAssertTrue(try AppSource.read("Views/Groups/GroupChatView.swift").contains("let lock = groups.sendLock()"))
    }

    /// A group stays listed across a switch when both accounts are in it:
    /// the first one's words, photos and reply used to stay for the second to send.
    func testAnOpenGroupChatKeepsNothingOfTheAccountYouLeft() throws {
        let view = "Views/Groups/GroupChatView.swift"
        XCTAssertTrue(try AppSource.read(view).contains("setAside(for: $0)\n            dismiss()"))
        let aside = try AppSource.part(of: view, from: "private func setAside(for old: String)", to: "\n    }\n")
        var from = aside.startIndex
        for step in ["ChatHeldMessages.shared.hold(", "items: sending ? [] : tray.takeAll(reason: nil), account: old,",
                     "draft = \"\"", "mentions.clear()", "replyingTo = nil"] {
            from = try XCTUnwrap(aside.range(of: step, range: from..<aside.endIndex), "\(step), in this order").upperBound
        }
        XCTAssertFalse(aside.contains("takeHeld()"), "the chat is closing: what the next account left stays held")
        for reads in ["private func attach(_ picked", "private func attachDropped("] {
            let body = try AppSource.part(of: view, from: reads, to: "\n    }\n")
            XCTAssertTrue(body.contains("let account = groups.account"))
            XCTAssertTrue(body.contains("add(media, for: account)"), "a photo still being read goes to the account that picked it")
        }
        let kept = try AppSource.part(of: view, from: "private func keepForSender(", to: "\n    }\n")
        XCTAssertFalse(kept.contains("draft"), "the box may be the other account's by now")
    }
}
