import XCTest
@testable import MediaLogic

/// Who invited whom, read-only (RelayMemberTree, pyramid listallowedpubkeys).
final class RelayMemberTreeTests: XCTestCase {
    private let root = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)
    private let carol = String(repeating: "c", count: 64)
    private let dan = String(repeating: "d", count: 64)
    private let carolNpub = "npub1enxvenxvenxvenxvenxvenxvenxvenxvenxvenxvenxvenxvenxqn2pktz"
    private let danNpub = "npub1mhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwamhwsgldmpv"
    private let byKey: (String, String) -> Bool = { $0 < $1 }

    func testListBodyIsTheReadMethod() throws {
        let body = try XCTUnwrap(RelayMemberTree.listBody())
        XCTAssertEqual(String(data: body, encoding: .utf8), #"{"method":"listallowedpubkeys","params":[]}"#)
    }

    func testReasonReadsRootAndNpubs() {
        XCTAssertEqual(RelayMemberTree.inviters(fromReason: "invited by root"), [])
        XCTAssertEqual(RelayMemberTree.inviters(fromReason: "invited by nostr:\(carolNpub)"), [carol])
        XCTAssertEqual(RelayMemberTree.inviters(fromReason: "invited by root, nostr:\(carolNpub), nostr:\(danNpub), nostr:\(carolNpub)"),
                       [carol, dan])
        XCTAssertEqual(RelayMemberTree.inviters(fromReason: "group nv-gang"), [])
    }

    func testResponseParsesAndRejectsErrors() {
        let ok = #"{"result":[{"pubkey":"\#(carol.uppercased())","reason":"invited by root"},{"pubkey":"\#(dan)","reason":"invited by nostr:\#(carolNpub)"},{"pubkey":"x","reason":""}]}"#
        XCTAssertEqual(RelayMemberTree.inviters(fromResponse: Data(ok.utf8)), [carol: [], dan: [carol]])
        XCTAssertNil(RelayMemberTree.inviters(fromResponse: Data(#"{"error":"missing auth"}"#.utf8)))
        XCTAssertNil(RelayMemberTree.inviters(fromResponse: nil))
    }

    func testRowsNestUnderFirstLiveInviter() {
        // root's pick carol invited dan; bob was invited by carol and dan.
        let rows = RelayMemberTree.rows(members: [carol, dan, bob],
                                        inviters: [carol: [], dan: [carol], bob: [dan, carol]], order: byKey)
        XCTAssertEqual(rows.map(\.pubkey), [carol, dan, bob])
        XCTAssertEqual(rows.map(\.depth), [0, 1, 2])
        XCTAssertEqual(rows[2].invitedBy, [dan, carol])
    }

    func testGoneInviterAndUnknownMemberSitAtTop() {
        // dan's inviter left; bob isn't in the answer at all.
        let rows = RelayMemberTree.rows(members: [dan, bob], inviters: [dan: [carol]], order: byKey)
        XCTAssertEqual(rows.map(\.pubkey), [bob, dan])
        XCTAssertEqual(rows.map(\.depth), [0, 0])
    }

    func testLoopStillShowsEveryoneOnce() {
        let rows = RelayMemberTree.rows(members: [bob, carol], inviters: [bob: [carol], carol: [bob]], order: byKey)
        XCTAssertEqual(Set(rows.map(\.pubkey)), [bob, carol])
        XCTAssertEqual(rows.count, 2)
    }

    func testFlatRows() {
        XCTAssertEqual(RelayMemberTree.flatRows(members: [dan, bob], order: byKey).map(\.pubkey), [bob, dan])
    }
}
