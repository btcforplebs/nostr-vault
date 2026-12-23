import XCTest
@testable import MediaLogic

/// Group refs, names and the 10009's private part.
final class GroupHardeningTests: XCTestCase {
    // MARK: Hosts

    func testGroupRelayRefusesLoopbackSpellingsAndTheLocalNetwork() {
        for relay in ["wss://localhost.", "wss://[::ffff:127.0.0.1]", "wss://127.0.0.2", "wss://app.localhost"] {
            XCTAssertEqual(GroupRef.make(relay: relay, groupId: "g"), .failure(.loopbackRelay), relay)
        }
        for relay in ["wss://192.168.1.20", "wss://10.1.1.1", "wss://nas.local", "wss://[fd00::1]"] {
            XCTAssertEqual(GroupRef.make(relay: relay, groupId: "g"), .failure(.privateRelay), relay)
        }
    }

    func testTrailingDotIsTheSameRelay() throws {
        XCTAssertEqual(try GroupRef.make(relay: "wss://Groups.Example.com./", groupId: "g").get().relayURL,
                       "wss://groups.example.com")
    }

    func testVoiceServerUsesTheSameRefusals() {
        XCTAssertNil(GroupVoice.serverURL("https://localhost."))
        XCTAssertNil(GroupVoice.serverURL("wss://[::ffff:127.0.0.1]:7880"))
        XCTAssertNil(GroupVoice.serverURL("https://192.168.0.9"))
        XCTAssertEqual(GroupVoice.serverURL("https://lk.example.com"), "wss://lk.example.com")
    }

    func testDebugLoopbackStillAllowedForTheTestRelay() throws {
        XCTAssertEqual(try GroupRef.make(relay: "ws://localhost:3334", groupId: "g", allowLoopbackWS: true).get().relayURL,
                       "ws://localhost:3334")
    }

    // MARK: Share token and keys

    func testRelayWithAPathKeepsItInTheToken() throws {
        let a = try GroupRef.make(relay: "wss://relay.example.com/a", groupId: "g").get()
        let b = try GroupRef.make(relay: "wss://relay.example.com/b", groupId: "g").get()
        XCTAssertNotEqual(a.canonicalId, b.canonicalId)
        XCTAssertEqual(a.canonicalId, "wss://relay.example.com/a'g")
        XCTAssertEqual(try GroupRef.parse(a.canonicalId).get(), a)
        XCTAssertTrue(GroupLink.shareText(name: "G", ref: a, relayKey: nil).contains("wss://relay.example.com/a'g"))
    }

    func testRootRelayKeepsHostQuoteId() throws {
        let ref = try GroupRef.make(relay: "wss://relay.example.com:444/", groupId: "g").get()
        XCTAssertEqual(ref.canonicalId, "relay.example.com:444'g")
        XCTAssertEqual(try GroupRef.parse(ref.canonicalId).get(), ref)
    }

    // MARK: Names

    func testNameIsCappedAndControlCharactersDropped() {
        XCTAssertEqual(GroupInfo.cleanName("  Book\nclub\u{0007}\u{202E} \t"), "Bookclub")
        XCTAssertEqual(GroupInfo.cleanName(String(repeating: "x", count: 500)).count, GroupInfo.maxNameLength)
        XCTAssertEqual(GroupInfo.cleanName("👩‍👩‍👧 Family"), "👩‍👩‍👧 Family")
    }

    func testListNamesAreCleanedBothWays() throws {
        let ref = try GroupRef.make(relay: "wss://r.example.com", groupId: "g").get()
        let long = String(repeating: "n", count: 300)
        let read = GroupList10009.entries(tags: [["group", "g", "wss://r.example.com", "a\nb" + long]])
        XCTAssertEqual(read.first?.name?.count, GroupInfo.maxNameLength)
        XCTAssertFalse(read.first?.name?.contains("\n") ?? true)
        let tags = GroupList10009.tags([.init(ref: ref, name: long)])
        XCTAssertEqual(tags.first?.last?.count, GroupInfo.maxNameLength)
    }

    // MARK: Private part

    private func ref(_ id: String) -> GroupRef { try! GroupRef.make(relay: "wss://r.example.com", groupId: id).get() }

    func testPrivateJoinGoesInThePrivatePartOnly() {
        let secret = ref("secret"), open = ref("open")
        let out = GroupList10009.edit(tags: [["r", "x"]], privateTags: [["e", "other"]],
                                      joins: [.init(ref: secret, name: "S"), .init(ref: open, name: "O")],
                                      leaves: [], hidden: { $0 == secret })
        XCTAssertEqual(out.tags, [["r", "x"], ["group", "open", "wss://r.example.com", "O"]])
        XCTAssertEqual(out.privateTags, [["e", "other"], ["group", "secret", "wss://r.example.com", "S"]])
    }

    func testPublicEntryForAHiddenGroupMovesToThePrivatePart() {
        let secret = ref("secret")
        let tags = [["group", "secret", "wss://r.example.com", "S"], ["group", "open", "wss://r.example.com"]]
        XCTAssertTrue(GroupList10009.listsHidden(tags, hidden: { $0 == secret }))
        let out = GroupList10009.edit(tags: tags, privateTags: [], joins: [], leaves: [], hidden: { $0 == secret })
        XCTAssertEqual(out.tags, [["group", "open", "wss://r.example.com"]])
        XCTAssertEqual(out.privateTags, [["group", "secret", "wss://r.example.com", "S"]])
    }

    func testUnreadablePrivatePartMovesNothingAndNeverPublishesAHiddenJoin() {
        let secret = ref("secret")
        let tags = [["group", "secret", "wss://r.example.com"]]
        let out = GroupList10009.edit(tags: tags, privateTags: [], joins: [.init(ref: ref("new"), name: nil)],
                                      leaves: [], move: false, hidden: { $0 == secret || $0.groupId == "new" })
        XCTAssertEqual(out.tags, tags)
    }

    func testLeaveRemovesFromBothParts() {
        let g = ref("g")
        let out = GroupList10009.edit(tags: [["group", "g", "wss://r.example.com"]],
                                      privateTags: [["group", "g", "wss://r.example.com"]],
                                      joins: [], leaves: [g], hidden: { _ in true })
        XCTAssertEqual(out.tags, [])
        XCTAssertEqual(out.privateTags, [])
    }

    func testPrivatePlaintext() {
        XCTAssertEqual(GroupList10009.privateTags(plaintext: "[]"), [])
        XCTAssertNil(GroupList10009.privateTags(plaintext: " "), "blank is a signer that didn't answer")
        XCTAssertEqual(GroupList10009.privateTags(plaintext: #"[["group","g","wss://r.example.com"]]"#),
                       [["group", "g", "wss://r.example.com"]])
        XCTAssertNil(GroupList10009.privateTags(plaintext: "garbage"))
    }
}
