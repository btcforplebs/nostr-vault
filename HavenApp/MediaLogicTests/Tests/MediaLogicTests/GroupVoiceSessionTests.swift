import XCTest
@testable import MediaLogic

/// The voice room session (group audio G2): one room at a time, listen-only
/// stays muted, and an old join's answer never changes a newer one.
final class GroupVoiceSessionTests: XCTestCase {
    private let a = GroupRef(relayURL: "wss://pyramid.fiatjaf.com", groupId: "Tnq7x2ZTgrPZWFrC")
    private let b = GroupRef(relayURL: "wss://pyramid.fiatjaf.com", groupId: "OtherGroup1")
    private let me = String(repeating: "c", count: 64)
    private let alice = String(repeating: "a", count: 64)
    private let bob = String(repeating: "b", count: 64)

    func testStartsIdle() {
        let s = GroupVoiceSession()
        XCTAssertEqual(s.phase, .idle)
        XCTAssertFalse(s.isActive)
        XCTAssertTrue(s.muted)
        XCTAssertFalse(s.canToggleMute)
    }

    func testMemberJoinsMutedThenUnmutesToTalk() {
        // Logen 1ec19747: walking into a room never puts your voice in it.
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        XCTAssertEqual(s.phase, .joining)
        XCTAssertTrue(s.isIn(a))
        s.connected(attempt: n, canPublish: true)
        XCTAssertEqual(s.phase, .live)
        XCTAssertTrue(s.muted)
        XCTAssertEqual(s.micSymbol, "mic.slash.fill")
        XCTAssertEqual(s.collapsedLabel, "Unmute")
        XCTAssertTrue(s.canToggleMute)
        XCTAssertFalse(s.isListenOnly)
        XCTAssertTrue(s.setMuted(false))
        XCTAssertFalse(s.muted)
    }

    func testMutedJoinLeavesUsOutOfSpeaking() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.roster(identities: [me, alice], speakingIdentities: [me, alice], micOnIdentities: [alice], me: me)
        XCTAssertEqual(s.speakingOrder, [alice])
        XCTAssertTrue(s.isMicOff(me, me: me))
    }

    func testListenOnlyJoinsMutedAndStaysMuted() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: false)
        XCTAssertTrue(s.muted)
        XCTAssertTrue(s.isListenOnly)
        XCTAssertFalse(s.canToggleMute)
        XCTAssertFalse(s.setMuted(false))
        XCTAssertTrue(s.muted)
    }

    func testMuteToggle() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertTrue(s.setMuted(true))
        XCTAssertTrue(s.muted)
        XCTAssertTrue(s.setMuted(false))
        XCTAssertFalse(s.muted)
    }

    func testCantUnmuteOutsideARoom() {
        var s = GroupVoiceSession()
        XCTAssertFalse(s.setMuted(false))
        _ = s.beginJoin(a)
        XCTAssertFalse(s.setMuted(false))
    }

    func testOneRoomAtATime() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertFalse(s.needsLeave(for: a))
        XCTAssertTrue(s.needsLeave(for: b))
        _ = s.beginJoin(b)
        XCTAssertTrue(s.isIn(b))
        XCTAssertFalse(s.isIn(a))
    }

    func testOldJoinAnswerIsIgnored() {
        var s = GroupVoiceSession()
        let first = s.beginJoin(a)
        let second = s.beginJoin(b)
        s.connected(attempt: first, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertEqual(s.phase, .joining)
        s.failed(attempt: first, "late")
        XCTAssertEqual(s.phase, .joining)
        s.connected(attempt: second, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertEqual(s.phase, .live)
        XCTAssertEqual(s.ref, b)
    }

    func testLeaveMakesAJoinInFlightOld() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.left()
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertEqual(s.phase, .idle)
        XCTAssertNil(s.ref)
    }

    func testFailureKeepsGroupAndDismisses() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.failed(attempt: n, "Not allowed")
        XCTAssertEqual(s.phase, .failed("Not allowed"))
        XCTAssertEqual(s.ref, a)
        XCTAssertFalse(s.isActive)
        s.dismissFailure()
        XCTAssertEqual(s.phase, .idle)
        XCTAssertNil(s.ref)
    }

    func testRosterDropsSelfRepeatsAndBadIdentities() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [alice + ":x1", me + ":q2", alice + ":z9", "not-a-key", bob.uppercased() + "ab"],
                 speakingIdentities: [bob + "ab", me + ":q2"], micOnIdentities: [], me: me)
        XCTAssertEqual(s.others, [alice, bob])
        XCTAssertEqual(s.speaking, [bob, me])
    }

    func testMutedSelfIsNotSpeaking() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [], speakingIdentities: [me + "xx"], micOnIdentities: [], me: me)
        XCTAssertTrue(s.speaking.contains(me))
        s.setMuted(true)
        XCTAssertFalse(s.speaking.contains(me))
    }

    func testRosterIgnoredUnlessLive() {
        var s = GroupVoiceSession()
        _ = s.beginJoin(a)
        s.roster(identities: [alice + "xx"], speakingIdentities: [], micOnIdentities: [alice + "xx"], me: me)
        XCTAssertEqual(s.others, [])
        XCTAssertEqual(s.micOn, [])
    }

    // MARK: - Muted marks (everyone's tile, Android's micOn signal)

    func testOthersWithoutAnUnmutedMicShowMuted() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        // alice talks, bob has no microphone track (or a muted one).
        s.roster(identities: [alice + ":x1", bob + ":y2"], speakingIdentities: [],
                 micOnIdentities: [alice.uppercased() + ":x1"], me: me)
        XCTAssertEqual(s.micOn, [alice])
        XCTAssertFalse(s.isMicOff(alice, me: me))
        XCTAssertTrue(s.isMicOff(bob, me: me))
        // bob unmutes, alice mutes: the next roster moves both marks.
        s.roster(identities: [alice + ":x1", bob + ":y2"], speakingIdentities: [],
                 micOnIdentities: [bob + ":y2"], me: me)
        XCTAssertTrue(s.isMicOff(alice, me: me))
        XCTAssertFalse(s.isMicOff(bob, me: me))
    }

    func testOwnMarkFollowsOwnSwitchNotTheRoster() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [], speakingIdentities: [], micOnIdentities: [me + "xx"], me: me)
        XCTAssertFalse(s.micOn.contains(me))
        XCTAssertFalse(s.isMicOff(me, me: me))
        s.setMuted(true)
        XCTAssertTrue(s.isMicOff(me.uppercased(), me: me))
    }

    func testListenOnlySelfAlwaysShowsMuted() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: false)
        XCTAssertTrue(s.isMicOff(me, me: me))
    }

    func testLeavingClearsMicMarks() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [alice + "x"], speakingIdentities: [], micOnIdentities: [alice + "x"], me: me)
        s.left()
        XCTAssertEqual(s.micOn, [])
    }

    // MARK: - Folded bar (room minimised, mic from the collapsed tab bar)

    func testFoldedBarHasNoVoiceButtonOutsideARoom() {
        var s = GroupVoiceSession()
        XCTAssertNil(s.collapsedTap)
        let n = s.beginJoin(a)
        s.failed(attempt: n, "Gone")
        XCTAssertNil(s.collapsedTap)
    }

    func testFoldedBarMutesAndUnmutesAMember() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        XCTAssertEqual(s.collapsedTap, .openRoom, "still joining: no mic yet")
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        XCTAssertEqual(s.collapsedTap, .toggleMute)
        XCTAssertEqual(s.micSymbol, "mic.fill")
        XCTAssertEqual(s.collapsedLabel, "Mute")
        XCTAssertTrue(s.setMuted(true))
        XCTAssertEqual(s.micSymbol, "mic.slash.fill")
        XCTAssertEqual(s.collapsedLabel, "Unmute")
        XCTAssertTrue(s.setMuted(false))
        XCTAssertEqual(s.collapsedLabel, "Mute")
        s.left()
        XCTAssertNil(s.collapsedTap)
    }

    func testFoldedBarOpensTheRoomForListenOnly() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: false)
        XCTAssertEqual(s.collapsedTap, .openRoom)
        XCTAssertEqual(s.micSymbol, "headphones")
        XCTAssertEqual(s.collapsedLabel, "Open the voice room")
    }

    // MARK: - Tapping a member (RESEARCH/NV_VOICE_ROOM_WHO_BEFORE_JOIN_2026_12_08.md §4)

    func testTappingSomeoneInTheRoomOpensTheirProfile() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [alice.uppercased() + ":x1", bob + ":x2"], speakingIdentities: [], micOnIdentities: [], me: me)
        XCTAssertEqual(s.profileTarget(alice.uppercased(), me: me), alice)
        XCTAssertEqual(s.profileTarget(bob, me: me), bob)
        // Our own tile opens our own profile (how others see us).
        XCTAssertEqual(s.profileTarget(me, me: me), me)
    }

    func testTappingSomeoneWhoLeftOrOutsideARoomOpensNothing() {
        var s = GroupVoiceSession()
        XCTAssertNil(s.profileTarget(alice, me: me), "idle")
        let n = s.beginJoin(a)
        XCTAssertNil(s.profileTarget(me, me: me), "still joining")
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [alice + ":x1"], speakingIdentities: [], micOnIdentities: [], me: me)
        s.roster(identities: [], speakingIdentities: [], micOnIdentities: [], me: me)
        XCTAssertNil(s.profileTarget(alice, me: me), "left the room")
        s.left()
        XCTAssertNil(s.profileTarget(me, me: me), "we left")
    }

    func testSpeakingOrderKeepsLoudestFirstAndDropsUsWhenMuted() {
        var s = GroupVoiceSession()
        let n = s.beginJoin(a)
        s.connected(attempt: n, canPublish: true)
        s.setMuted(false) // joins muted; unmute to talk
        s.roster(identities: [alice + ":1", bob + ":2"],
                 speakingIdentities: [bob + ":2", me + ":0", alice + ":1", bob + ":2"], micOnIdentities: [], me: me)
        XCTAssertEqual(s.speakingOrder, [bob, me, alice], "loudest first, each once")
        XCTAssertEqual(s.speaking, [bob, me, alice])
        s.setMuted(true)
        XCTAssertEqual(s.speakingOrder, [bob, alice])
        s.roster(identities: [alice + ":1", bob + ":2"],
                 speakingIdentities: [me + ":0", alice + ":1"], micOnIdentities: [], me: me)
        XCTAssertEqual(s.speakingOrder, [alice], "muted: never us")
    }
}
