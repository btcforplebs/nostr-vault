import Foundation

/// Your voice and your room music on one microphone track (Logen, via Tod
/// d1da76f5: "room music plays with your voice off"). The song rides the
/// microphone track (RoomMusic), so the track has to be live while it plays,
/// but your voice is its own switch: LiveKit's mixer `micVolume` is 0 while
/// your voice is off, so only the song goes out.
///
/// - `voiceOn` is what the mic button shows (GroupVoiceSession.muted is its
///   opposite). Talking or muting never touches the song.
/// - The track is live while your voice is on or your song loads or plays;
///   when the song ends or is stopped with your voice off, it goes off too.
/// - Order matters: the voice goes silent BEFORE the track goes live, and
///   the track goes off before the voice is turned back up, so no sound of
///   your voice leaks into the room.
///
/// The steps run in GroupVoiceService. Android/web twins: not built yet.
struct RoomVoiceMix: Equatable {
    /// Your voice goes into the room (the mic button reads "on").
    var voiceOn = false
    /// Your own song is loading or playing into the room.
    var musicOn = false

    /// The LiveKit microphone track is live (published, not muted).
    var trackOn: Bool { voiceOn || musicOn }
    /// LiveKit's `AudioManager.shared.mixer.micVolume`: your voice only.
    var micVolume: Float { voiceOn ? 1 : 0 }

    enum Step: Equatable {
        case micVolume(Float)
        case track(Bool)
    }

    /// The steps from `old` to this mix, in a safe order. The volume is
    /// always set (it is shared by the whole app and cheap to set again):
    /// down before the track goes on, up only after the track is on.
    func steps(from old: RoomVoiceMix) -> [Step] {
        var out: [Step] = []
        if micVolume == 0 { out.append(.micVolume(0)) }
        if trackOn != old.trackOn { out.append(.track(trackOn)) }
        if micVolume > 0 { out.append(.micVolume(micVolume)) }
        return out
    }
}
