import XCTest
@testable import MediaLogic

/// The admin's voice-room switch (group audio G3): a 9002 replaces every
/// field on relay29/pyramid, so it must carry the group's current 39000
/// with only `livekit` changed.
final class GroupVoiceEditTests: XCTestCase {
    private let ref = GroupRef(relayURL: "wss://pyramid.fiatjaf.com", groupId: "Tnq7x2ZTgrPZWFrC")
    private let current: [[String]] = [
        ["d", "Tnq7x2ZTgrPZWFrC"], ["name", "Test"], ["about", "hi"], ["picture", "https://x/p.png"],
        ["private"], ["closed"], ["restricted"], ["supported_kinds", "9", "11"],
    ]

    func testTurningOnKeepsEveryFieldAndAddsLivekit() {
        let tags = GroupVoiceEdit.tags(current: current, ref: ref, on: true)
        XCTAssertEqual(tags, [
            ["h", "Tnq7x2ZTgrPZWFrC"], ["name", "Test"], ["about", "hi"], ["picture", "https://x/p.png"],
            ["private"], ["closed"], ["restricted"], ["supported_kinds", "9", "11"], ["livekit"],
        ])
    }

    func testTurningOffDropsOnlyLivekit() {
        let tags = GroupVoiceEdit.tags(current: current + [["livekit"]], ref: ref, on: false)
        XCTAssertEqual(tags?.contains(["livekit"]), false)
        XCTAssertEqual(tags?.count, current.count)
        XCTAssertEqual(tags?.first, ["h", "Tnq7x2ZTgrPZWFrC"])
        XCTAssertEqual(tags?.contains(["closed"]), true)
    }

    func testEmptySupportedKindsStaysEmpty() {
        // A voice-only group: an empty supported_kinds must not become "every kind".
        let tags = GroupVoiceEdit.tags(current: [["d", ref.groupId], ["name", "Talk"], ["supported_kinds"], ["livekit"]],
                                       ref: ref, on: true)
        XCTAssertEqual(tags, [["h", ref.groupId], ["name", "Talk"], ["supported_kinds"], ["livekit"]])
    }

    func testNoDuplicateLivekitAndNoDTag() {
        let tags = GroupVoiceEdit.tags(current: [["d", ref.groupId], ["livekit"], ["livekit"]], ref: ref, on: true)
        XCTAssertEqual(tags, [["h", ref.groupId], ["livekit"]])
    }

    func testAnotherGroupsMetadataIsRefused() {
        XCTAssertNil(GroupVoiceEdit.tags(current: [["d", "other"], ["name", "x"]], ref: ref, on: true))
        XCTAssertNil(GroupVoiceEdit.tags(current: [["name", "x"]], ref: ref, on: true))
    }
}
