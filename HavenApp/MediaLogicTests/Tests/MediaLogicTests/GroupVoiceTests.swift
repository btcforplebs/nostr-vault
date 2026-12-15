import XCTest
@testable import MediaLogic

/// NIP-29 voice rooms (group audio G1): the relay's word on who has a room
/// and who is in it, the NIP-98 token request, and the token answer, shaped
/// like pyramid's groups/livekit.go and Nostrord's LiveKitTokenClient.kt.
final class GroupVoiceTests: XCTestCase {
    private let relayKey = String(repeating: "a", count: 64)
    private let stranger = String(repeating: "b", count: 64)
    private let me = String(repeating: "c", count: 64)
    private let meshKey = String(repeating: "d", count: 64)
    private let ref = GroupRef(relayURL: "wss://pyramid.example/groups", groupId: "Tnq7x2ZTgrPZWFrC")

    private func event(kind: Int, pubkey: String, tags: [[String]], createdAt: Int = 1) -> GroupWireEvent {
        GroupWireEvent(id: String(repeating: "e", count: 64), pubkey: pubkey, createdAt: createdAt,
                       kind: kind, tags: tags, content: "")
    }

    private func jwt(_ claims: [String: Any]) -> String {
        let payload = try! JSONSerialization.data(withJSONObject: claims)
        let b64url = payload.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        return "eyJhbGciOiJIUzI1NiJ9.\(b64url).sig"
    }

    private func body(_ obj: [String: Any]) -> Data { try! JSONSerialization.data(withJSONObject: obj) }

    // MARK: 39000

    func testLivekitTagMeansARoom() {
        let e = event(kind: 39000, pubkey: relayKey, tags: [["d", ref.groupId], ["name", "runners"], ["livekit"]])
        let s = GroupVoice.support(from: e, ref: ref, relayKey: .known(relayKey))
        XCTAssertEqual(s, GroupVoiceSupport(hasRoom: true, supportedKinds: nil))
        XCTAssertEqual(s?.isVoiceOnly, false)
    }

    func testNoLivekitTagMeansNoRoom() {
        let e = event(kind: 39000, pubkey: relayKey, tags: [["d", ref.groupId], ["name", "chat"]])
        XCTAssertEqual(GroupVoice.support(from: e, ref: ref, relayKey: .known(relayKey))?.hasRoom, false)
    }

    func testEmptySupportedKindsIsVoiceOnly() {
        let e = event(kind: 39000, pubkey: relayKey, tags: [["d", ref.groupId], ["livekit"], ["supported_kinds"]])
        let s = GroupVoice.support(from: e, ref: ref, relayKey: .known(relayKey))
        XCTAssertEqual(s?.supportedKinds, [])
        XCTAssertEqual(s?.isVoiceOnly, true)
    }

    func testSupportedKindsListed() {
        let e = event(kind: 39000, pubkey: relayKey, tags: [["d", ref.groupId], ["supported_kinds", "9", " 11", "x"]])
        let s = GroupVoice.support(from: e, ref: ref, relayKey: .known(relayKey))
        XCTAssertEqual(s?.supportedKinds, [9, 11])
        XCTAssertEqual(s?.isVoiceOnly, false)
    }

    func testMetadataNotSignedByTheRelayIsIgnored() {
        let e = event(kind: 39000, pubkey: stranger, tags: [["d", ref.groupId], ["livekit"]])
        XCTAssertNil(GroupVoice.support(from: e, ref: ref, relayKey: .known(relayKey)))
        XCTAssertNil(GroupVoice.support(from: e, ref: ref, relayKey: .unknown))
        XCTAssertNil(GroupVoice.support(from: e, ref: ref, relayKey: .none))
        let signed = event(kind: 39000, pubkey: relayKey, tags: [["d", ref.groupId], ["livekit"]])
        XCTAssertNil(GroupVoice.support(from: signed, ref: ref, relayKey: .unknown), "key not known yet: wait, don't show")
    }

    func testMetadataOfAnotherGroupIsIgnored() {
        let e = event(kind: 39000, pubkey: relayKey, tags: [["d", "other"], ["livekit"]])
        XCTAssertNil(GroupVoice.support(from: e, ref: ref, relayKey: .known(relayKey)))
    }

    // MARK: 39004

    func testParticipantsAreLowercaseHexOnceEach() {
        let upper = String(repeating: "F", count: 64)
        let e = event(kind: 39004, pubkey: relayKey, tags: [
            ["d", ref.groupId], ["participant", me], ["participant", upper], ["participant", me],
            ["participant", "npub1notahexkey"], ["participant"], ["p", stranger],
        ])
        XCTAssertEqual(GroupVoice.participants(from: e, ref: ref, relayKey: .known(relayKey)),
                       [me, String(repeating: "f", count: 64)])
    }

    func testNoParticipantTagsIsAnEmptyRoom() {
        let e = event(kind: 39004, pubkey: relayKey, tags: [["d", ref.groupId]])
        XCTAssertEqual(GroupVoice.participants(from: e, ref: ref, relayKey: .known(relayKey)), [])
    }

    func testParticipantsNotSignedByTheRelayAreIgnored() {
        let e = event(kind: 39004, pubkey: stranger, tags: [["d", ref.groupId], ["participant", stranger]])
        XCTAssertNil(GroupVoice.participants(from: e, ref: ref, relayKey: .known(relayKey)))
        XCTAssertNil(GroupVoice.participants(from: e, ref: ref, relayKey: .none))
        // The shared verdict now treats 39004 as relay state too.
        XCTAssertEqual(GroupRouting.verdict(for: e, relayKey: .known(relayKey)), .drop)
        XCTAssertEqual(GroupRouting.verdict(for: e, relayKey: .unknown), .wait)
    }

    func testParticipantsOfAnotherGroupOrKindAreIgnored() {
        let other = event(kind: 39004, pubkey: relayKey, tags: [["d", "other"], ["participant", me]])
        XCTAssertNil(GroupVoice.participants(from: other, ref: ref, relayKey: .known(relayKey)))
        let wrongKind = event(kind: 39002, pubkey: relayKey, tags: [["d", ref.groupId], ["participant", me]])
        XCTAssertNil(GroupVoice.participants(from: wrongKind, ref: ref, relayKey: .known(relayKey)))
    }

    func testParticipantsFilterUsesD() {
        let f = GroupVoice.participantsFilter(ref)
        XCTAssertEqual(f["kinds"] as? [Int], [39004])
        XCTAssertEqual(f["#d"] as? [String], [ref.groupId])
        XCTAssertNil(f["#h"])
    }

    func testIdentityMapsToItsFirst64Characters() {
        XCTAssertEqual(GroupVoice.pubkey(fromIdentity: me + ":x7"), me)
        XCTAssertEqual(GroupVoice.pubkey(fromIdentity: me.uppercased() + "ab"), me)
        XCTAssertNil(GroupVoice.pubkey(fromIdentity: "alice:x7"))
        XCTAssertNil(GroupVoice.pubkey(fromIdentity: String(me.prefix(63))))
    }

    // MARK: URLs

    func testTokenAndProbeURLsAreAtTheHostRoot() {
        XCTAssertEqual(GroupVoice.probeURL(ref)?.absoluteString, "https://pyramid.example/.well-known/nip29/livekit")
        XCTAssertEqual(GroupVoice.tokenURL(ref)?.absoluteString,
                       "https://pyramid.example/.well-known/nip29/livekit/Tnq7x2ZTgrPZWFrC")
        let ported = GroupRef(relayURL: "wss://relay.example:4443", groupId: "g")
        XCTAssertEqual(GroupVoice.tokenURL(ported)?.absoluteString, "https://relay.example:4443/.well-known/nip29/livekit/g")
        let loopback = GroupRef(relayURL: "ws://127.0.0.1:7777", groupId: "g")
        XCTAssertEqual(GroupVoice.probeURL(loopback)?.absoluteString, "http://127.0.0.1:7777/.well-known/nip29/livekit")
    }

    func testTokenURLRefusesABadIdOrScheme() {
        XCTAssertNil(GroupVoice.tokenURL(GroupRef(relayURL: "wss://r.example", groupId: "a/../b")))
        XCTAssertNil(GroupVoice.tokenURL(GroupRef(relayURL: "https://r.example", groupId: "g")))
    }

    func testProbeCountsOnlyNonHTML2xx() {
        XCTAssertTrue(GroupVoice.probeSupportsRooms(status: 204, contentType: nil))
        XCTAssertTrue(GroupVoice.probeSupportsRooms(status: 200, contentType: "text/plain"))
        XCTAssertFalse(GroupVoice.probeSupportsRooms(status: 200, contentType: "text/html; charset=utf-8"))
        XCTAssertFalse(GroupVoice.probeSupportsRooms(status: 404, contentType: nil))
    }

    func testProbeAnswerSaysWhyNot() {
        XCTAssertEqual(GroupVoice.probeAnswer(status: 204, contentType: nil), .rooms)
        XCTAssertNil(GroupVoice.ProbeAnswer.rooms.reason)
        XCTAssertEqual(GroupVoice.probeAnswer(status: 404, contentType: nil), .noRooms(status: 404))
        XCTAssertEqual(GroupVoice.ProbeAnswer.noRooms(status: 404).reason,
                       "The group's relay doesn't host voice rooms (it answered 404).")
        XCTAssertEqual(GroupVoice.probeAnswer(status: 200, contentType: "text/html"), .noRooms(status: 200))
        XCTAssertEqual(GroupVoice.ProbeAnswer.noRooms(status: 200).reason,
                       "The group's relay doesn't host voice rooms (it answered with a web page).")
        XCTAssertEqual(GroupVoice.probeAnswer(status: nil, contentType: nil), .unreachable)
        XCTAssertEqual(GroupVoice.ProbeAnswer.unreachable.reason,
                       "Couldn't reach the group's relay to check for voice rooms.")
    }

    // MARK: NIP-98 request

    func testAuthTagsAndHeader() throws {
        let url = try XCTUnwrap(GroupVoice.tokenURL(ref))
        XCTAssertEqual(GroupVoice.authTags(url), [["u", url.absoluteString], ["method", "GET"]])
        let json = Data(#"{"kind":27235}"#.utf8)
        let header = GroupVoice.authorizationHeader(signedEventJSON: json)
        XCTAssertTrue(header.hasPrefix("Nostr "))
        XCTAssertEqual(Data(base64Encoded: String(header.dropFirst(6))), json)
    }

    func testAuthSignedByTheAccountPasses() throws {
        let url = try XCTUnwrap(GroupVoice.tokenURL(ref))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let e = event(kind: 27235, pubkey: me, tags: GroupVoice.authTags(url), createdAt: 1_800_000_030)
        XCTAssertNil(GroupVoice.checkAuth(e, account: me.uppercased(), url: url, now: now))
    }

    func testAuthSignedByTheMeshKeyIsRefused() throws {
        let url = try XCTUnwrap(GroupVoice.tokenURL(ref))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let e = event(kind: 27235, pubkey: meshKey, tags: GroupVoice.authTags(url), createdAt: 1_800_000_000)
        XCTAssertEqual(GroupVoice.checkAuth(e, account: me, url: url, now: now), .wrongSigner)
        XCTAssertEqual(GroupVoice.checkAuth(e, account: "", url: url, now: now), .wrongSigner)
    }

    func testAuthWithWrongKindURLMethodOrTimeIsRefused() throws {
        let url = try XCTUnwrap(GroupVoice.tokenURL(ref))
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let t = 1_800_000_000
        XCTAssertEqual(GroupVoice.checkAuth(event(kind: 24242, pubkey: me, tags: GroupVoice.authTags(url), createdAt: t),
                                            account: me, url: url, now: now), .wrongKind)
        let otherURL = URL(string: "https://pyramid.example/.well-known/nip29/livekit/other")!
        XCTAssertEqual(GroupVoice.checkAuth(event(kind: 27235, pubkey: me, tags: GroupVoice.authTags(otherURL), createdAt: t),
                                            account: me, url: url, now: now), .wrongURL)
        XCTAssertEqual(GroupVoice.checkAuth(event(kind: 27235, pubkey: me, tags: [["u", url.absoluteString], ["method", "POST"]], createdAt: t),
                                            account: me, url: url, now: now), .wrongURL)
        XCTAssertEqual(GroupVoice.checkAuth(event(kind: 27235, pubkey: me, tags: GroupVoice.authTags(url), createdAt: t - 61),
                                            account: me, url: url, now: now), .stale)
    }

    // MARK: Token response

    func testPyramidResponseIsAFullPass() {
        let token = jwt(["sub": me + ":Qx", "video": ["roomJoin": true, "room": ref.groupId]])
        let r = GroupVoice.credentials(status: 200, body: body(["server_url": "wss://livekit.pyramid.example",
                                                                "participant_token": token]), account: me)
        XCTAssertEqual(r, .success(.init(serverURL: "wss://livekit.pyramid.example", token: token,
                                         identity: me + ":Qx", canPublish: true)))
    }

    func testListenOnlyPassIsFlagged() {
        let token = jwt(["sub": me + "zz", "video": ["roomJoin": true, "canPublish": false, "canPublishData": false]])
        let r = GroupVoice.credentials(status: 200, body: body(["url": "https://lk.example/", "token": token]), account: me)
        guard case .success(let c) = r else { return XCTFail("\(r)") }
        XCTAssertFalse(c.canPublish)
        XCTAssertEqual(c.serverURL, "wss://lk.example", "https becomes wss, trailing slash dropped")
    }

    func testServerUrlCamelCaseIsAccepted() {
        let token = jwt(["sub": me])
        let r = GroupVoice.credentials(status: 200, body: body(["serverUrl": "wss://lk.example", "token": token]), account: me)
        XCTAssertEqual(try? r.get().serverURL, "wss://lk.example")
    }

    func testPassForSomeoneElseIsRefused() {
        let token = jwt(["sub": stranger + ":ab"])
        let r = GroupVoice.credentials(status: 200, body: body(["server_url": "wss://lk.example", "participant_token": token]),
                                       account: me)
        XCTAssertEqual(r, .failure(.badResponse))
    }

    func testUnsafeServerURLIsRefused() {
        let token = jwt(["sub": me])
        for server in ["ws://lk.example", "wss://127.0.0.1:7880", "wss://abc.fips", "http://lk.example", "not a url"] {
            let r = GroupVoice.credentials(status: 200, body: body(["server_url": server, "participant_token": token]), account: me)
            XCTAssertEqual(r, .failure(.badResponse), server)
        }
        let debug = GroupVoice.credentials(status: 200, body: body(["server_url": "ws://127.0.0.1:7880", "participant_token": token]),
                                           account: me, allowLoopbackWS: true)
        XCTAssertEqual(try? debug.get().serverURL, "ws://127.0.0.1:7880")
    }

    func testMissingFieldsOrBadJWTAreBadResponses() {
        XCTAssertEqual(GroupVoice.credentials(status: 200, body: body(["server_url": "wss://lk.example"]), account: me),
                       .failure(.badResponse))
        XCTAssertEqual(GroupVoice.credentials(status: 200, body: body(["server_url": "wss://lk.example", "participant_token": "nope"]),
                                              account: me), .failure(.badResponse))
        XCTAssertEqual(GroupVoice.credentials(status: 200, body: Data("<html>".utf8), account: me), .failure(.badResponse))
    }

    func testRefusalsKeepTheRelaysWords() {
        XCTAssertEqual(GroupVoice.credentials(status: 403, body: Data("not allowed to access livekit for this group".utf8), account: me),
                       .failure(.refused("Not allowed to access livekit for this group")))
        XCTAssertEqual(GroupVoice.credentials(status: 403, body: Data("<!DOCTYPE html><html>nope</html>".utf8), account: me),
                       .failure(.refused("The relay turned it down.")))
        XCTAssertEqual(GroupVoice.credentials(status: 401, body: Data("invalid signature".utf8), account: me),
                       .failure(.authRejected("Invalid signature")))
        XCTAssertEqual(GroupVoice.credentials(status: 404, body: Data(), account: me), .failure(.noGroup))
        XCTAssertEqual(GroupVoice.credentials(status: 502, body: Data(), account: me), .failure(.server(502)))
    }
}
