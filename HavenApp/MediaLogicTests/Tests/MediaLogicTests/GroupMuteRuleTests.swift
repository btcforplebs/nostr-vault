import XCTest
@testable import MediaLogic

/// Per-group notification setting (Logen 2026-12-07): On / Mentions only /
/// Mute 1h / 8h / until turned back on, on this device only.
final class GroupMuteRuleTests: XCTestCase {
    private let me = String(repeating: "ab", count: 32)
    private let them = String(repeating: "cd", count: 32)
    private let now = 1_000_000

    private func npub(_ hex: String) -> String {
        Bech32.encode(hrp: "npub", data: Bech32.hexToData(hex)!)!
    }

    func testOnAlwaysAlertsAndIsNotQuiet() {
        XCTAssertTrue(GroupMuteRule.alerts(.on, now: now, mentionsMe: false))
        XCTAssertFalse(GroupMuteRule.isQuiet(.on, now: now))
        XCTAssertNil(GroupMuteRule.symbol(.on, now: now))
    }

    func testMentionsOnlyAlertsOnlyWhenMentionedAndStaysQuiet() {
        XCTAssertFalse(GroupMuteRule.alerts(.mentionsOnly, now: now, mentionsMe: false))
        XCTAssertTrue(GroupMuteRule.alerts(.mentionsOnly, now: now, mentionsMe: true))
        XCTAssertTrue(GroupMuteRule.isQuiet(.mentionsOnly, now: now))
        XCTAssertEqual(GroupMuteRule.symbol(.mentionsOnly, now: now), "at")
    }

    func testForeverMuteNeverAlertsEvenWhenMentioned() {
        XCTAssertFalse(GroupMuteRule.alerts(.forever, now: now, mentionsMe: true))
        XCTAssertTrue(GroupMuteRule.isQuiet(.forever, now: now))
        XCTAssertEqual(GroupMuteRule.symbol(.forever, now: now), "bell.slash.fill")
    }

    func testTimedMutesEndOnTheirOwn() {
        let hour = GroupMuteRule.setting(for: .hour, now: now)
        let eight = GroupMuteRule.setting(for: .eightHours, now: now)
        XCTAssertEqual(hour, .until(now + 3600))
        XCTAssertEqual(eight, .until(now + 8 * 3600))
        XCTAssertFalse(GroupMuteRule.alerts(hour, now: now + 3599, mentionsMe: true))
        XCTAssertTrue(GroupMuteRule.isQuiet(hour, now: now + 3599))
        // At the end second it lapses back to On.
        XCTAssertTrue(GroupMuteRule.alerts(hour, now: now + 3600, mentionsMe: false))
        XCTAssertFalse(GroupMuteRule.isQuiet(hour, now: now + 3600))
        XCTAssertEqual(GroupMuteRule.effective(hour, now: now + 3600), .on)
        XCTAssertTrue(GroupMuteRule.isQuiet(eight, now: now + 3600))
    }

    func testChoicesMapToSettings() {
        XCTAssertEqual(GroupMuteRule.setting(for: .on, now: now), .on)
        XCTAssertEqual(GroupMuteRule.setting(for: .mentionsOnly, now: now), .mentionsOnly)
        XCTAssertEqual(GroupMuteRule.setting(for: .forever, now: now), .forever)
        XCTAssertEqual(GroupMuteRule.Choice.allCases.count, 5)
    }

    func testStoredFormRoundTripsAndOnIsNoEntry() {
        for setting: GroupMuteRule.Setting in [.mentionsOnly, .until(now + 60), .forever] {
            XCTAssertEqual(GroupMuteRule.decode(GroupMuteRule.encode(setting)), setting)
        }
        XCTAssertNil(GroupMuteRule.encode(.on))
        XCTAssertEqual(GroupMuteRule.decode(nil), .on)
        XCTAssertEqual(GroupMuteRule.decode("until:junk"), .on)
        XCTAssertEqual(GroupMuteRule.decode("something-newer"), .on)
    }

    func testMentionIsMeOnlyAndCaseInsensitive() {
        XCTAssertTrue(GroupMuteRule.mentions("hey nostr:\(npub(me)) look", me: me))
        XCTAssertTrue(GroupMuteRule.mentions("hey nostr:\(npub(me))", me: me.uppercased()))
        XCTAssertFalse(GroupMuteRule.mentions("hey nostr:\(npub(them))", me: me))
        XCTAssertFalse(GroupMuteRule.mentions("hey everyone", me: me))
        XCTAssertFalse(GroupMuteRule.mentions("hey nostr:\(npub(me))", me: ""))
    }
}
