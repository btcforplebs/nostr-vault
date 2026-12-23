import XCTest
@testable import MediaLogic

/// Two topics followed quickly: both used to be built on the same list, so the
/// one signed last dropped the other while both said saved.
@MainActor
final class InterestListEditsTests: XCTestCase {
    /// The service's side: the list on the relays, and signing that takes a while.
    @MainActor private final class Relay {
        var list = InterestList(tags: [["t", "art"]], content: "private", createdAt: 10)
        var refuses: Set<String> = []
        var shown: [[String]] = []
        let edits = InterestListEdits()

        func save(_ name: String, _ followed: Bool = true) async -> Bool {
            await edits.save([name], followed: followed, changed: { self.shown.append(self.edits.shown(on: self.list).hashtags) },
                             newest: {
                                 try? await Task.sleep(nanoseconds: 5_000_000)
                                 return self.list
                             },
                             publish: { next, base in
                                 try? await Task.sleep(nanoseconds: 20_000_000)
                                 if self.refuses.contains(name) { return false }
                                 self.list = next
                                 self.list.createdAt = base.createdAt + 1
                                 return true
                             })
        }
    }

    func testTwoQuickFollowsBothStick() async {
        let relay = Relay()
        async let first = relay.save("bitcoin")
        async let second = relay.save("nostr")
        let saved = await [first, second]
        XCTAssertEqual(saved, [true, true])
        XCTAssertEqual(Set(relay.list.hashtags), ["art", "bitcoin", "nostr"])
        XCTAssertEqual(relay.list.content, "private")
        XCTAssertTrue(relay.shown.contains { Set($0) == ["art", "bitcoin", "nostr"] }, "both show while on their way")
    }

    func testTheNextGoesOutWhenOneFails() async {
        let relay = Relay()
        relay.refuses = ["bitcoin"]
        async let first = relay.save("bitcoin")
        async let second = relay.save("nostr")
        let saved = await [first, second]
        XCTAssertEqual(Set(saved), [false, true])
        XCTAssertEqual(relay.list.hashtags, ["art", "nostr"])
        XCTAssertEqual(relay.shown.last, ["art", "nostr"], "the failed one no longer shows")
    }

    func testFollowThenUnfollowEndsUnfollowed() async {
        let relay = Relay()
        let follow = Task { await relay.save("nostr") }
        while relay.shown.isEmpty { await Task.yield() }
        let unfollow = Task { await relay.save("nostr", false) }
        _ = await (follow.value, unfollow.value)
        XCTAssertEqual(relay.list.hashtags, ["art"])
    }

    func testAnotherAccountShowsNoneOfThem() async {
        let relay = Relay()
        let save = Task { await relay.save("nostr") }
        while relay.shown.isEmpty { await Task.yield() }
        relay.edits.forget()
        XCTAssertEqual(relay.edits.shown(on: InterestList()).hashtags, [])
        _ = await save.value
    }

    func testTheServiceSavesThroughIt() throws {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("HavenApp/Services/InterestListService.swift")
        let service = try String(contentsOf: url, encoding: .utf8)
        XCTAssertTrue(service.contains("await edits.save(names, followed: followed"))
        XCTAssertEqual(service.components(separatedBy: "signEventAsync(").count, 2, "the one place that signs is inside it")
    }
}
