import XCTest
@testable import MediaLogic

/// One-tap join part 1: every way a group reaches the app (`GroupLink`), the
/// Share group text, and the Requested rows' store.
final class GroupLinkTests: XCTestCase {
    private let relayKey = String(repeating: "ab", count: 32)
    private var ref: GroupRef { try! GroupRef.make(relay: "wss://groups.example.com", groupId: "cafe-1").get() }

    func testAppLinkWithAndWithoutCode() {
        XCTAssertEqual(GroupLink(ref: ref).appLink, "nostrvault://group?ref=groups.example.com%27cafe-1")
        XCTAssertEqual(GroupLink(ref: ref, code: "x y").appLink, "nostrvault://group?ref=groups.example.com%27cafe-1",
                       "a code with a space is dropped, not sent")
        XCTAssertEqual(GroupLink(ref: ref, code: "K7Q2").appLink, "nostrvault://group?ref=groups.example.com%27cafe-1&code=K7Q2")
        XCTAssertEqual(GroupAdmin.inviteLink(ref: ref, code: "K7Q2"), GroupLink(ref: ref, code: "K7Q2").appLink)
    }

    func testParsesAppLinks() {
        let link = GroupLink.parse(url: URL(string: "nostrvault://group?ref=groups.example.com%27cafe-1&code=K7Q2")!)
        XCTAssertEqual(link, GroupLink(ref: ref, code: "K7Q2"))
        XCTAssertEqual(GroupLink.parse(urlString: "nostrvault:///group?ref=groups.example.com'cafe-1"), GroupLink(ref: ref))
        let naddr = GroupLink.naddr(ref, relayKey: relayKey)!
        XCTAssertEqual(GroupLink.parse(urlString: "nostrvault://group?ref=\(naddr)"), GroupLink(ref: ref))
    }

    func testNaddrOfKind39000IsAGroupAndOthersAreNot() {
        let naddr = GroupLink.naddr(ref, relayKey: relayKey)!
        XCTAssertEqual(GroupLink.parse(urlString: "nostr:" + naddr), GroupLink(ref: ref))
        let article = NostrWebLink.naddr(kind: 30023, pubkey: relayKey, identifier: "cafe-1", relays: ["wss://groups.example.com"])!
        XCTAssertNil(GroupLink.parse(urlString: "nostr:" + article))
        XCTAssertNil(GroupLink.parse(urlString: "nostr:npub1" + String(repeating: "q", count: 58)))
        XCTAssertNil(GroupLink.naddr(ref, relayKey: "not-hex"))
    }

    func testOtherLinksAreNotGroups() {
        XCTAssertNil(GroupLink.parse(urlString: "nostrvault://feed"))
        XCTAssertNil(GroupLink.parse(urlString: "nostrvault://group"))
        XCTAssertNil(GroupLink.parse(urlString: "https://nostrvault.app/g/x"))
    }

    func testRelayRulesStillApply() {
        XCTAssertNil(GroupLink.parse(urlString: "nostrvault://group?ref=" + "box.fips'g".addingPercentEncoding(withAllowedCharacters: .alphanumerics)!))
        XCTAssertNil(GroupLink.parse(urlString: "nostrvault://group?ref=127.0.0.1'g"))
        XCTAssertEqual(GroupLink.parse(pasted: "localhost'g"), .failure(.loopbackRelay))
    }

    func testPastedWholeInvite() {
        let invite = GroupAdmin.inviteText(name: "Bob's cafe", ref: ref, code: "K7Q2")
        XCTAssertEqual(GroupLink.parse(pasted: invite), .success(GroupLink(ref: ref, code: "K7Q2")))
        // The link line lost (copied from the middle): the address line and the code line still do it.
        let partial = "Join Bob's cafe in Nostr Vault:\ngroups.example.com'cafe-1\nInvite code: K7Q2\n"
        XCTAssertEqual(GroupLink.parse(pasted: partial), .success(GroupLink(ref: ref, code: "K7Q2")))
        XCTAssertEqual(GroupLink.parse(pasted: "Bob's cafe is great"), .failure(.notAGroup))
    }

    func testPastedSingleThings() {
        XCTAssertEqual(GroupLink.parse(pasted: "  groups.example.com'cafe-1 "), .success(GroupLink(ref: ref)))
        XCTAssertEqual(GroupLink.parse(pasted: "nostrvault://group?ref=groups.example.com%27cafe-1&code=AB"),
                       .success(GroupLink(ref: ref, code: "AB")))
        XCTAssertEqual(GroupLink.parse(pasted: "groups.example.com'bad!"), .failure(.badId))
    }

    func testShareTextForMembers() {
        let withKey = GroupLink.shareText(name: "Cafe", ref: ref, relayKey: relayKey)
        let lines = withKey.components(separatedBy: "\n")
        XCTAssertEqual(lines.first, "Join Cafe in Nostr Vault:")
        XCTAssertEqual(lines[1], GroupLink(ref: ref).appLink)
        XCTAssertTrue(lines[2].hasPrefix("nostr:naddr1"))
        XCTAssertEqual(lines.last, ref.canonicalId)
        XCTAssertFalse(withKey.contains("code"), "Share group never carries an invite code")
        XCTAssertEqual(GroupLink.shareText(name: "Cafe", ref: ref, relayKey: nil).components(separatedBy: "\n").count, 3)
        // What a member shares is what Join a group reads back.
        XCTAssertEqual(GroupLink.parse(pasted: withKey), .success(GroupLink(ref: ref)))
    }

    func testRequestStoreKeepsOneRowPerGroupAndCaps() {
        var store = GroupRequestStore()
        store.add(ref, at: 100, name: "Cafe")
        store.add(ref, at: 200, name: "Cafe")
        XCTAssertEqual(store.requests.count, 1)
        XCTAssertEqual(store.requests.first?.requestedAt, 200)
        for i in 0..<(GroupRequestStore.cap + 5) {
            store.add(try! GroupRef.make(relay: "wss://r.example.com", groupId: "g\(i)").get(), at: i, name: nil)
        }
        XCTAssertEqual(store.requests.count, GroupRequestStore.cap)
        XCTAssertFalse(store.contains(ref), "the oldest go first")
        let last = store.refs.last!
        store.remove(last)
        XCTAssertFalse(store.contains(last))
        let data = try! JSONEncoder().encode(store)
        XCTAssertEqual(try! JSONDecoder().decode(GroupRequestStore.self, from: data), store)
    }
}
