import XCTest
@testable import MediaLogic

/// A post from the Relays feed goes to exactly the picked relays (plan §2e):
/// never the normal fan-out (`postEvent`: local relay, Vault, inboxes,
/// Blastr), and an empty set never falls back to it.
final class RelaysComposeTargetTests: XCTestCase {
    func testRouteFollowsTheTarget() {
        XCTAssertEqual(PostRoute.decide(targetRelays: nil), .normal)
        XCTAssertEqual(PostRoute.decide(targetRelays: ["wss://a.example.com"]), .only(["wss://a.example.com"]))
        XCTAssertEqual(PostRoute.decide(targetRelays: []), .only([]), "an empty set is refused, not the normal path")
    }

    private func source(_ path: String) throws -> String {
        let appRoot = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("HavenApp")
        return try String(contentsOf: appRoot.appendingPathComponent(path), encoding: .utf8)
    }

    /// The body of `func name` up to the next `func` at the same indent.
    private func body(of name: String, in text: String) -> String? {
        guard let start = text.range(of: "func \(name)(") else { return nil }
        let rest = text[start.upperBound...]
        let end = rest.range(of: "\n    func ") ?? rest.range(of: "\n    private func ") ?? rest.range(of: "\n    static func ")
        return String(rest[..<(end?.lowerBound ?? rest.endIndex)])
    }

    func testStrictSendNeverCallsPostEvent() throws {
        let strict = try source("Services/StrictRelayPost.swift")
        XCTAssertFalse(strict.contains("postEvent("), "StrictRelayPost must not use the normal fan-out")
        XCTAssertFalse(strict.contains("extraRelays"), "the defaults-adding broadcast adds the write relays")
        XCTAssertTrue(strict.contains("broadcastRawEvent(rawDict(event), to: relays)"))

        let manager = try source("Services/PendingPostManager.swift")
        let sendOnly = try XCTUnwrap(body(of: "sendOnly", in: manager))
        XCTAssertFalse(sendOnly.contains("postEvent"))
        XCTAssertTrue(sendOnly.contains("StrictRelayPost.send"))
        // The .only branch hands off before the normal branch's postEvent.
        let startPost = try XCTUnwrap(body(of: "startPost", in: manager))
        let only = try XCTUnwrap(startPost.range(of: "case .only(let relays):"))
        let normal = try XCTUnwrap(startPost.range(of: "case .normal:"))
        XCTAssertFalse(startPost[only.upperBound..<normal.lowerBound].contains("postEvent"))
    }

    /// The composer doesn't drop a Relays-feed post into the main feed, and
    /// an edit from the countdown pill keeps its relays.
    func testComposerAndEditKeepTheTarget() throws {
        let posting = try source("Views/Compose/ComposeView+Posting.swift")
        XCTAssertTrue(posting.contains("if self.effectiveTargetRelays == nil {\n                    FeedService.shared.addNote(feedNote)"))
        XCTAssertTrue(posting.contains("targetRelays: self.effectiveTargetRelays"))
        let manager = try source("Services/PendingPostManager.swift")
        XCTAssertTrue(manager.contains("targetRelays: pendingTargetRelays"))
    }
}
