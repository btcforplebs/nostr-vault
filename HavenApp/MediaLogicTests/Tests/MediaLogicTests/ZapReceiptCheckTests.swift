import XCTest
@testable import MediaLogic

/// Anyone can publish a zap receipt. One the payee's wallet service isn't
/// known to have signed is shown, marked "not checked", never hidden.
final class ZapReceiptCheckTests: XCTestCase {
    private let me = String(repeating: "a", count: 64)
    private let ann = String(repeating: "b", count: 64)
    private let service = String(repeating: "c", count: 64)
    private let forger = String(repeating: "d", count: 64)

    func testOnlyTheirWalletServicesSignatureCounts() {
        func checked(_ signer: String, _ service: String?, _ holds: Bool = true) -> Bool {
            ZapReceiptCheck.isChecked(signedBy: signer, service: service, signaturesHold: holds)
        }
        XCTAssertTrue(checked(service, service))
        XCTAssertTrue(checked(service.uppercased(), service))
        XCTAssertFalse(checked(forger, service), "somebody else, or a wallet they used before")
        XCTAssertFalse(checked(service, nil), "the service couldn't be asked")
        XCTAssertFalse(checked("", ""), "the service names no key")
        XCTAssertFalse(checked(service, service, false), "its key, not its signature")
    }

    /// A receipt for the forger's own wallet, pointed at my note, is signed by
    /// the right service for the wrong person.
    func testAReceiptForSomeoneElseIsNotAZapOnThisNote() {
        let mine = ZapReceiptCheck.recipients(author: me, tags: [])
        XCTAssertEqual(ZapReceiptCheck.payee(of: tags(paid: me), recipients: mine), me)
        XCTAssertNil(ZapReceiptCheck.payee(of: tags(paid: forger), recipients: mine))
        XCTAssertNil(ZapReceiptCheck.payee(of: tags(paid: me, requestFor: forger), recipients: mine))
        XCTAssertNil(ZapReceiptCheck.payee(of: [["p", me]], recipients: mine), "no zap request inside")
    }

    func testASplitZapMayPayThePeopleTheNoteNames() {
        let split = ZapReceiptCheck.recipients(author: me, tags: [["zap", ann.uppercased(), "wss://r", "1"], ["p", forger]])
        XCTAssertEqual(split, [me, ann])
        XCTAssertEqual(ZapReceiptCheck.payee(of: tags(paid: ann), recipients: split), ann)
        XCTAssertNil(ZapReceiptCheck.payee(of: tags(paid: forger), recipients: split))
    }

    /// A relay can send anything under a real receipt's id (Tron, #4321).
    func testAnAnswerIsForTheWholeReceiptNotItsId() {
        let mine = ZapReceiptCheck.recipients(author: me, tags: [])
        let real = receipt("z", at: 1, on: "post"), forged = receipt("z", at: 1, on: "other", sig: "f")
        func notChecked(_ r: NostrEvent, _ answers: [ZapReceiptCheck.Key: Bool]) -> Int {
            ZapReceiptCheck.notChecked([r], recipients: mine, answers: answers)
        }
        let realFirst = [ZapReceiptCheck.Key(real): true]
        XCTAssertNil(realFirst[ZapReceiptCheck.Key(forged)], "the real one's answer says nothing about the copy: it is checked itself")
        XCTAssertEqual(notChecked(forged, realFirst.merging([ZapReceiptCheck.Key(forged): false]) { a, _ in a }), 1)
        XCTAssertEqual(notChecked(real, [ZapReceiptCheck.Key(forged): false]), 0, "nor the copy's about the real one")
        XCTAssertEqual(notChecked(real, [ZapReceiptCheck.Key(real): false]), 1)
    }

    func testEveryPartOfAReceiptCounts() {
        func key(id: String = "z", pubkey: String = "p", at: Int64 = 1, kind: Int = 9735, tags: [[String]] = [["a"]],
                 content: String = "", sig: String = "s") -> ZapReceiptCheck.Key {
            .init(NostrEvent(id: id, pubkey: pubkey, created_at: at, kind: kind, tags: tags, content: content, sig: sig))
        }
        XCTAssertEqual(key(), key())
        for other in [key(id: "y"), key(pubkey: "q"), key(at: 2), key(kind: 1), key(tags: [["b"]]), key(content: "x"), key(sig: "t")] {
            XCTAssertNotEqual(key(), other)
        }
    }

    func testTheRealOneStaysWhicheverCopyCameFirst() {
        let real = receipt("z", at: 1, on: "post", sig: "good"), forged = receipt("z", at: 1, on: "post", comment: "x", sig: "bad")
        let other = receipt("y", at: 1, on: "post", sig: "good")
        var asked = 0
        func add(_ r: NostrEvent, _ held: [NostrEvent]) -> [NostrEvent] {
            ZapReceiptCheck.adding(r, to: held) { asked += 1; return $0.sig == "good" } ?? held
        }
        XCTAssertEqual(add(forged, add(other, add(real, []))).map(\.sig), ["good", "good"])
        XCTAssertEqual(add(real, add(other, add(forged, []))).map(\.sig), ["good", "good"])
        XCTAssertEqual(add(forged, []).count, 1, "alone it is shown, marked")
        asked = 0
        XCTAssertEqual(add(real, [real]).count, 1)
        XCTAssertEqual(asked, 0, "the same receipt from another relay costs no check")
    }

    /// The request says what was asked for, the invoice what was paid.
    func testAnAmountTheInvoiceDoesNotSayIsNotChecked() {
        let mine = ZapReceiptCheck.recipients(author: me, tags: [])
        func notChecked(_ r: NostrEvent) -> Int {
            ZapReceiptCheck.notChecked([r], recipients: mine, answers: [ZapReceiptCheck.Key(r): true])
        }
        XCTAssertEqual(notChecked(receipt("z", at: 1, on: "post")), 0, "21 sats, both")
        XCTAssertEqual(notChecked(receipt("z", at: 1, on: "post", invoice: "lnbc10n1qqq")), 1, "1 sat paid, 21 shown")
        XCTAssertEqual(notChecked(receipt("z", at: 1, on: "post", invoice: nil)), 1, "no invoice")
    }

    func testAMadeUpCopyNeverEntersTheVaultsList() throws {
        for path in ["Services/Feed/FeedService+NoteBatching.swift", "Services/Nostr/NostrService+MessageProcessing.swift"] {
            XCTAssertTrue(try source(path).contains("!ZapReceiptChecks.ownSignatureHolds(event) { return }"), path)
        }
        for path in ["Views/NoteDetail/NoteDetailView+Replies.swift", "Views/NoteDetail/NoteDetailView+ThreadEngagement.swift"] {
            XCTAssertTrue(try source(path).contains("ZapReceiptCheck.adding(event, to: "), path)
        }
        XCTAssertFalse(try source("Services/ZapReceiptChecks.swift").contains("receipt.id"), "answers are never kept by id")
    }

    func testTheLabel() {
        XCTAssertNil(ZapReceiptCheck.label(notChecked: 0, of: 3))
        XCTAssertNil(ZapReceiptCheck.label(notChecked: 0, of: 0))
        XCTAssertEqual(ZapReceiptCheck.label(notChecked: 1, of: 1), "not checked")
        XCTAssertEqual(ZapReceiptCheck.label(notChecked: 3, of: 3), "not checked")
        XCTAssertEqual(ZapReceiptCheck.label(notChecked: 2, of: 3), "2 not checked")
    }

    /// Both kinds of Vault line carry the receipts the label needs, and lose no zap.
    func testVaultLinesCarryTheirReceipts() {
        let events = [receipt("z1", at: 100, on: "post"), receipt("z2", at: 110, on: "post"),
                      receipt("z3", at: 120, on: nil, comment: "thanks")].map { VaultActivity.Event(note: $0) }
        let lines = VaultActivity.build(events: events, owner: me, noteKinds: [1], now: 200)
        XCTAssertEqual(lines.map { $0.receipts.map(\.id) }, [["z3"], ["z2", "z1"]])
        XCTAssertEqual(lines.map(\.sats), [21, 42])
        XCTAssertEqual(lines.map(\.imagesAuthor), [me, me], "who they were paid to")
    }

    func testZapsOnPostsKeepReceiptsButNotABlockedZappers() {
        let zaps = [VaultActivity.Zap(sender: ann, target: "p", sats: 1, at: 1, receipt: receipt("z1", at: 1, on: "p")),
                    VaultActivity.Zap(sender: forger, target: "p", sats: 1, at: 2, receipt: receipt("z2", at: 2, on: "p"))]
        let shown = VaultActivity.zapsOnPosts(zaps, targets: ["p"], owner: me, excludeOwner: false, isBlocked: { $0 == self.forger })
        XCTAssertEqual(shown.receipts["p"]?.map(\.id), ["z1"])
    }

    func testNoReceiptIsLeftOutForItsSigner() throws {
        for path in ["Services/Feed/FeedService+NoteBatching.swift", "Views/NoteDetail/NoteDetailView+ThreadEngagement.swift"] {
            XCTAssertFalse(try source(path).contains("isValidReceipt"), path)
        }
        for path in ["Views/Vault/VaultActivityList.swift", "Views/Vault/NoteRow+EngagementBar.swift",
                     "Views/NoteDetail/NoteDetailView+EngagementPanel.swift", "Views/NoteDetail/ThreadNoteEngagementRow.swift"] {
            let src = try source(path)
            XCTAssertTrue(src.contains("ZapNotCheckedLabel(receipts: "), path)
            XCTAssertTrue(src.contains(".checksZapReceipts("), path)
        }
        XCTAssertTrue(try source("Views/NoteDetail/ZappersListView.swift").contains("ZapNotCheckedLabel(receipts: [zap.receipt]"))
    }

    // MARK: Helpers

    private func tags(paid payee: String, requestFor: String? = nil, on note: String? = nil, comment: String = "") -> [[String]] {
        let target = note.map { ",[\"e\",\"\($0)\"]" } ?? ""
        let request = "{\"kind\":9734,\"pubkey\":\"\(ann)\",\"content\":\"\(comment)\",\"tags\":[[\"p\",\"\(requestFor ?? payee)\"],[\"amount\",\"21000\"]\(target)]}"
        return [["p", payee], ["description", request]] + (note.map { [["e", $0]] } ?? [])
    }

    private func receipt(_ id: String, at: Int64, on note: String?, comment: String = "", invoice: String? = "lnbc210n1qqq",
                         sig: String = "") -> NostrEvent {
        NostrEvent(id: id, pubkey: service, created_at: at, kind: 9735,
                   tags: tags(paid: me, on: note, comment: comment) + (invoice.map { [["bolt11", $0]] } ?? []), content: "", sig: sig)
    }

    private func source(_ path: String) throws -> String {
        let app = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: app.appendingPathComponent(path), encoding: .utf8)
    }
}
