import XCTest
@testable import MediaLogic

final class CondensedMentionLinksTests: XCTestCase {
    private let npub = "npub180cvv07tjdrrgpa0j7j7tmnyl2yr6yr7l8j4s3evf6u64th6gkwsyjh6w6"

    func testMentionBecomesNamedLink() {
        let out = CondensedMentionLinks.linked("hi nostr:\(npub) there") { _ in "@alice" }
        XCTAssertEqual(String(out.characters), "hi @alice there")
        let links = out.runs.compactMap { run in run.link.map { (String(out[run.range].characters), $0) } }
        XCTAssertEqual(links.count, 1)
        XCTAssertEqual(links.first?.0, "@alice")
        XCTAssertEqual(links.first?.1.absoluteString, "nostr:\(npub)")
    }

    func testUndecodableMentionStaysPlain() {
        let out = CondensedMentionLinks.linked("x nostr:npub1qqqq y") { "@" + $0 }
        XCTAssertEqual(String(out.characters), "x @npub1qqqq y")
        XCTAssertTrue(out.runs.allSatisfy { $0.link == nil })
    }

    func testTextWithoutMentionsIsUnchanged() {
        let out = CondensedMentionLinks.linked("plain\ntext") { _ in "never" }
        XCTAssertEqual(String(out.characters), "plain\ntext")
        XCTAssertTrue(out.runs.allSatisfy { $0.link == nil })
    }
}
