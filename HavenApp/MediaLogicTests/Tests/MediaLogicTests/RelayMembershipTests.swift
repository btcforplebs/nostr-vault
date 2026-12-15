import XCTest
import CryptoKit
@testable import MediaLogic

/// NIP-43 relay membership + invites (RESEARCH/NV_RELAY_INVITE_FLOW_2026_12_15.md).
final class RelayMembershipTests: XCTestCase {
    private let relay = String(repeating: "a", count: 64)
    private let other = String(repeating: "b", count: 64)
    private let me = String(repeating: "c", count: 64)
    private let friend = String(repeating: "d", count: 64)

    private func event(_ kind: Int, by pubkey: String, tags: [[String]], at: Int = 100) -> GroupWireEvent {
        GroupWireEvent(id: String(repeating: "e", count: 64), pubkey: pubkey, createdAt: at, kind: kind, tags: tags, content: "")
    }

    // MARK: - NIP-11

    func testSupportReadsNip43AndSelf() {
        let info = #"{"supported_nips":[1,11,29,43],"self":"\#(relay.uppercased())","pubkey":"\#(other)"}"#
        XCTAssertEqual(RelayMembership.support(fromInfo: Data(info.utf8)),
                       RelayMembership.Support(invites: true, relayKey: relay))
        let no43 = #"{"supported_nips":[1,11,29],"self":"\#(relay)"}"#
        XCTAssertFalse(RelayMembership.support(fromInfo: Data(no43.utf8)).invites)
        XCTAssertEqual(RelayMembership.support(fromInfo: nil), .none)
    }

    // MARK: - 13534

    func testMemberListFromRelayKey() {
        let list = event(13534, by: relay, tags: [["-"], ["member", me], ["member", friend.uppercased(), "role1"], ["member", "nothex"]])
        XCTAssertEqual(RelayMembership.members(from: list, relayKey: relay), [me, friend])
    }

    func testMemberListFromAnotherKeyIsRejected() {
        let forged = event(13534, by: other, tags: [["member", me]])
        XCTAssertNil(RelayMembership.members(from: forged, relayKey: relay))
        XCTAssertNil(RelayMembership.members(from: event(13535, by: relay, tags: []), relayKey: relay))
    }

    func testAddAndRemoveOnlyFromRelay() {
        let start: Set<String> = [me]
        XCTAssertEqual(RelayMembership.applying(event(8000, by: relay, tags: [["p", friend]]), to: start, relayKey: relay), [me, friend])
        XCTAssertEqual(RelayMembership.applying(event(8001, by: relay, tags: [["p", me]]), to: start, relayKey: relay), [])
        XCTAssertNil(RelayMembership.applying(event(8000, by: other, tags: [["p", friend]]), to: start, relayKey: relay))
    }

    func testNotFullyJoined() {
        XCTAssertEqual(RelayMembership.notFullyJoined(groupMembers: [me, friend, friend.uppercased(), other], relayMembers: [me]),
                       [friend, other])
    }

    // MARK: - 28935

    func testInviteFromRelay() {
        let now = Date(timeIntervalSince1970: 1_000)
        let code = String(repeating: "f", count: 32)
        let minted = event(28935, by: relay, tags: [["-"], ["claim", code], ["p", me], ["expiration", "260200"]])
        XCTAssertEqual(RelayMembership.invite(from: minted, relayKey: relay, account: me, now: now),
                       RelayMembership.Invite(code: code, expiresAt: 260_200))
        // Another signer, someone else's code, or an expired one: no.
        XCTAssertNil(RelayMembership.invite(from: event(28935, by: other, tags: [["claim", code]]), relayKey: relay, account: me, now: now))
        XCTAssertNil(RelayMembership.invite(from: event(28935, by: relay, tags: [["claim", code], ["p", friend]]), relayKey: relay, account: me, now: now))
        XCTAssertNil(RelayMembership.invite(from: event(28935, by: relay, tags: [["claim", code], ["expiration", "999"]]), relayKey: relay, account: me, now: now))
    }

    func testMintFailures() {
        XCTAssertEqual(RelayMembership.mintFailure("you've exhausted your invite quota"), .usedAll)
        XCTAssertEqual(RelayMembership.MintFailure.usedAll.message, "You've used all your invites.")
        XCTAssertEqual(RelayMembership.mintFailure("restricted: only members can request invite codes"), .notMember)
    }

    // MARK: - 28934

    func testClaimTagsAlwaysCarryClaim() {
        XCTAssertEqual(RelayMembership.claimTags("abc"), [["claim", "abc"], ["-"]])
    }

    func testClaimDuplicateIsSuccess() {
        XCTAssertEqual(RelayMembership.claimResult(accepted: true, message: "welcome to x.com"), .joined)
        XCTAssertEqual(RelayMembership.claimResult(accepted: false, message: "duplicate: you are already a member of this relay"), .joined)
        XCTAssertEqual(RelayMembership.claimResult(accepted: false, message: "restricted: invite code expired"), .failed("This invite has expired."))
        guard case .failed(let why) = RelayMembership.claimResult(accepted: false, message: "restricted: invalid invite code") else {
            return XCTFail("invalid code must fail")
        }
        XCTAssertFalse(why.lowercased().contains("relay"))
    }

    // MARK: - NIP-86

    func testManagementURL() {
        XCTAssertEqual(RelayMembership.managementURL(relayURL: "wss://gang.example.com")?.absoluteString, "https://gang.example.com/")
        XCTAssertEqual(RelayMembership.managementURL(relayURL: "ws://127.0.0.1:3334")?.absoluteString, "http://127.0.0.1:3334/")
        XCTAssertNil(RelayMembership.managementURL(relayURL: "https://x.com"))
    }

    func testAllowBodyAndPayloadHash() throws {
        let body = try XCTUnwrap(RelayMembership.allowBody(pubkey: friend.uppercased(), reason: "group g1"))
        let obj = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(obj["method"] as? String, "allowpubkey")
        XCTAssertEqual(obj["params"] as? [String], [friend, "group g1"])
        let hash = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let url = URL(string: "https://gang.example.com/")!
        XCTAssertEqual(RelayMembership.httpAuthTags(url: url, body: body),
                       [["u", "https://gang.example.com/"], ["method", "POST"], ["payload", hash]])
        XCTAssertEqual(RelayMembership.payloadHash(Data("abc".utf8)),
                       "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testAddResults() {
        XCTAssertEqual(RelayMembership.addResult(status: 200, body: Data(#"{"result":true}"#.utf8)), .added)
        XCTAssertEqual(RelayMembership.addResult(status: 200, body: Data(#"{"error":"already invited"}"#.utf8)), .added)
        XCTAssertEqual(RelayMembership.addResult(status: 200, body: Data(#"{"error":"cannot invite more than 2"}"#.utf8)),
                       .failed("You've used all your invites."))
    }

    // MARK: - rc in links

    func testRelayCodeRoundTrip() throws {
        let ref = try GroupRef.make(relay: "wss://gang.example.com", groupId: "g1").get()
        let link = GroupLink(ref: ref, code: "K7Q2", relayCode: "0123abcd")
        XCTAssertEqual(link.appLink, "nostrvault://group?ref=gang.example.com%27g1&code=K7Q2&rc=0123abcd")
        XCTAssertEqual(GroupLink.parse(urlString: link.appLink), link)
        XCTAssertEqual(GroupLink.parse(urlString: link.webLink(relayKey: nil)), link)
        let rcOnly = GroupLink(ref: ref, relayCode: "0123abcd")
        XCTAssertEqual(rcOnly.webLink(relayKey: nil), "https://nostrvault.app/g/gang.example.com%27g1?rc=0123abcd")
        XCTAssertEqual(GroupLink.parse(urlString: rcOnly.webLink(relayKey: nil)), rcOnly)
        let text = GroupLink.shareText(name: "Cafe", ref: ref, relayKey: nil, relayCode: "0123abcd")
        XCTAssertEqual(try GroupLink.parse(pasted: text).get(), rcOnly)
        // No rc: exactly as before.
        XCTAssertNil(GroupLink.parse(urlString: "nostrvault://group?ref=gang.example.com%27g1")?.relayCode)
    }
}
