import XCTest
@testable import MediaLogic

/// Room music with your voice off (RoomVoiceMix): the song keeps the track
/// live, the voice is only the mic button, and it never leaks.
final class RoomVoiceMixTests: XCTestCase {
    private let off = RoomVoiceMix(voiceOn: false, musicOn: false)
    private let voice = RoomVoiceMix(voiceOn: true, musicOn: false)
    private let music = RoomVoiceMix(voiceOn: false, musicOn: true)
    private let both = RoomVoiceMix(voiceOn: true, musicOn: true)

    func testTrackAndVolume() {
        XCTAssertFalse(off.trackOn)
        XCTAssertTrue(voice.trackOn)
        XCTAssertTrue(music.trackOn)
        XCTAssertEqual(music.micVolume, 0)
        XCTAssertEqual(both.micVolume, 1)
    }

    /// Starting a song muted: the voice goes silent BEFORE the track is live.
    func testSongWhileMutedSilencesVoiceFirst() {
        XCTAssertEqual(music.steps(from: off), [.micVolume(0), .track(true)])
    }

    /// Starting a song with the mic on: the track is already live, voice stays up.
    func testSongWithMicOnKeepsVoice() {
        XCTAssertEqual(both.steps(from: voice), [.micVolume(1)])
    }

    /// Muting or unmuting during the song never touches the track (so never the song).
    func testMuteAndUnmuteDuringSongOnlyMoveVolume() {
        XCTAssertEqual(music.steps(from: both), [.micVolume(0)])
        XCTAssertEqual(both.steps(from: music), [.micVolume(1)])
    }

    /// The song ends with the voice off: a real mute, track off, voice still silent.
    func testSongEndWhileMutedTurnsTrackOff() {
        XCTAssertEqual(off.steps(from: music), [.micVolume(0), .track(false)])
    }

    /// The song ends with the voice on: the track stays, voice stays.
    func testSongEndWithMicOnKeepsTrack() {
        XCTAssertEqual(voice.steps(from: both), [.micVolume(1)])
    }

    /// Plain unmute turns the track on first, then the voice up; plain mute
    /// silences the voice first, then the track.
    func testPlainMuteOrder() {
        XCTAssertEqual(voice.steps(from: off), [.track(true), .micVolume(1)])
        XCTAssertEqual(off.steps(from: voice), [.micVolume(0), .track(false)])
    }

    /// Whatever the change, the volume is never raised before the track is
    /// live, and a mix with the voice off always ends at volume 0.
    func testNoStepLeavesVoiceUpWhenOff() {
        let all = [off, voice, music, both]
        for from in all {
            for to in all {
                let steps = to.steps(from: from)
                if !to.voiceOn { XCTAssertEqual(steps.first, .micVolume(0), "\(from) -> \(to)") }
                if let up = steps.firstIndex(of: .micVolume(1)), let track = steps.firstIndex(of: .track(true)) {
                    XCTAssertLessThan(track, up, "\(from) -> \(to)")
                }
            }
        }
    }
}
