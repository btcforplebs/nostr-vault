import XCTest
@testable import MediaLogic

/// Posts parsed for one feed must not land in the next one after a tab or
/// account switch, and nothing may be lost while the feed stays the same.
/// A post can be in three places when the switch comes: parsed but not added,
/// waiting in the accumulator, or drained and on its way to main.
final class FeedBatchGenerationTests: XCTestCase {
    private func note(_ id: String, by author: String = "author") -> FeedNote {
        FeedNote(id: id, pubkey: author, content: "hello \(id)",
                 createdAt: Date(timeIntervalSince1970: 1_800_000_000), tags: [], kind: 1)
    }

    private func add(_ id: String, to acc: BackgroundAccumulator, generation: Int) {
        acc.addPost(note(id), sender: "author", rawEntries: [(id: id, json: "{}")], generation: generation)
    }

    private func assertNoPosts(_ snap: BackgroundAccumulator.Snapshot, line: UInt = #line) {
        XCTAssertEqual(snap.notes.map(\.id), [], line: line)
        XCTAssertEqual(snap.profiles, [], line: line)
        XCTAssertEqual(snap.rawEventEntries.map(\.id), [], line: line)
    }

    func testSwitchDropsPostsWaitingInTheAccumulator() {
        let acc = BackgroundAccumulator()
        add("a", to: acc, generation: 0)
        acc.beginGeneration(1)
        assertNoPosts(acc.drain().applicable(to: 1))
    }

    func testSwitchDropsPostParsedButNotYetAdded() {
        let acc = BackgroundAccumulator()
        let parsedIn = acc.feedSubGeneration
        acc.beginGeneration(1)
        add("a", to: acc, generation: parsedIn)
        assertNoPosts(acc.drain().applicable(to: 1))
    }

    func testSwitchDropsPostsAlreadyOnTheirWayToMain() {
        let acc = BackgroundAccumulator()
        add("a", to: acc, generation: 0)
        let onItsWay = acc.drain()
        assertNoPosts(onItsWay.applicable(to: 1))
    }

    /// Main moves on first; the accumulator hears of it a queue hop later.
    func testDrainBetweenTheTwoHalvesOfASwitchIsDropped() {
        let acc = BackgroundAccumulator()
        add("a", to: acc, generation: 0)
        let drained = acc.drain()
        acc.beginGeneration(1)
        add("b", to: acc, generation: 1)
        assertNoPosts(drained.applicable(to: 1))
        XCTAssertEqual(acc.drain().applicable(to: 1).notes.map(\.id), ["b"])
    }

    func testSameFeedLosesNothing() {
        let acc = BackgroundAccumulator()
        acc.beginGeneration(3)
        add("a", to: acc, generation: 3)
        acc.beginGeneration(3)
        add("b", to: acc, generation: 3)
        let first = acc.drain().applicable(to: 3)
        XCTAssertEqual(first.notes.map(\.id), ["a", "b"])
        XCTAssertEqual(first.profiles, ["author", "author"])
        XCTAssertEqual(first.rawEventEntries.map(\.id), ["a", "b"])
        add("c", to: acc, generation: 3)
        XCTAssertEqual(acc.drain().applicable(to: 3).notes.map(\.id), ["c"])
    }

    /// The dedup set refuses a reaction or repost sent again, so dropping a
    /// waiting one would lose its count for good.
    func testCountsSurviveASwitch() {
        let acc = BackgroundAccumulator()
        let reaction = EngagementTracker.ReactionEvent(targetId: "n", pubkey: "p", eventId: "r", content: "+")
        acc.reactionEvents.append(reaction)
        acc.repostTargets.append("n")
        acc.beginGeneration(1)
        let waiting = acc.drain()
        XCTAssertEqual(waiting.applicable(to: 1).reactionEvents.map(\.eventId), ["r"])
        let late = waiting.applicable(to: 2)
        XCTAssertEqual(late.reactionEvents.map(\.eventId), ["r"])
        XCTAssertEqual(late.repostTargets, ["n"])
    }

    func testRepostAlsoFetchesTheOriginalAuthor() {
        let acc = BackgroundAccumulator()
        acc.addPost(note("a", by: "original"), sender: "reposter", rawEntries: [], generation: 0)
        XCTAssertEqual(acc.drain().profiles, ["reposter", "original"])
    }

    // MARK: - Wiring (source): FeedService is not in this package.

    private func src(_ path: String) throws -> String {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .appendingPathComponent("../../../HavenApp/Services").standardized
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }

    func testFeedServiceUsesTheGeneration() throws {
        let batching = try src("Feed/FeedService+NoteBatching.swift")
        XCTAssertFalse(batching.contains("acc.notes.append"))
        let read = try XCTUnwrap(batching.range(of: "let generation = acc.feedSubGeneration"))
        let hop = try XCTUnwrap(batching.range(of: "acc.addPost(note, sender: pubkey, rawEntries: rawEntries, generation: generation)"))
        XCTAssertTrue(batching[read.upperBound..<hop.lowerBound].contains("processingQueue.async"),
                      "the generation is read when the frame is parsed, not when it is added")
        XCTAssertTrue(batching.contains("let snap = drained.applicable(to: feedSubGeneration)"))
        let lifecycle = try src("Feed/FeedService+Lifecycle.swift")
        XCTAssertTrue(lifecycle.contains("bgAccumulator.beginGeneration(generation)"))
    }

    /// Only a change of account or feed starts a generation. A refresh of the
    /// same feed must not, or it would drop posts it still needs.
    func testOnlySwitchesAndResetStartAGeneration() throws {
        let lifecycle = try src("Feed/FeedService+Lifecycle.swift")
        var callers: [String] = []
        var current = ""
        for line in lifecycle.components(separatedBy: "\n") {
            if let f = line.range(of: "func ") {
                current = String(line[f.upperBound...].prefix { $0 != "(" })
            } else if line.trimmingCharacters(in: .whitespaces) == "beginFeedSubGeneration()" {
                callers.append(current)
            }
        }
        XCTAssertEqual(callers, ["handleAccountSwitch", "switchMode", "forgetForFactoryReset"])
        XCTAssertTrue(lifecycle.contains("guard previousKey != newKey else { return }"))
        XCTAssertTrue(lifecycle.contains("guard mode != feedMode else { return }"))
    }
}
