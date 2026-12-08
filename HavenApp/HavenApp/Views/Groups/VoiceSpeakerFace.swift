import SwiftUI

/// The folded voice circle's picture (plan §6,
/// RESEARCH/NV_VOICE_ROOM_WHO_BEFORE_JOIN_2026_12_08.md): whoever is talking,
/// or the group's picture when nobody is, you are the only one talking, or
/// the speaker is outside your web. `GroupVoiceSpeakerPick` holds the rules;
/// this view only wakes up at its deadline. A new face crossfades in once its
/// picture has loaded, so the circle never blinks through a placeholder.
/// Android twin: ui/screens/groups/CollapsedVoiceRoomButton.kt.
struct VoiceSpeakerFace: View {
    let ref: GroupRef
    let size: CGFloat
    /// Who is drawn (nil: the group picture), for the button's spoken label.
    @Binding var speaker: String?
    @ObservedObject private var voice = GroupVoiceService.shared
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var pick = GroupVoiceSpeakerPick()

    var body: some View {
        ZStack {
            if let pk = speaker {
                AvatarView(url: nostrService.profiles[pk]?.pictureURL, pubkey: pk, size: size)
                    .id(pk)
                    .transition(.opacity)
            } else {
                GroupPicture(url: groups.states[ref]?.info?.pictureURL, size: size)
                    .transition(.opacity)
            }
        }
        .frame(width: size, height: size)
        .clipShape(Circle())
        .onAppear { repick(); warm(voice.session.others) }
        .onChange(of: voice.session) { _, _ in repick() }
        .onChange(of: voice.session.others) { _, others in warm(others) }
        .task(id: pick.deadline) {
            guard let deadline = pick.deadline else { return }
            let wait = deadline.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000) + 20_000_000) }
            guard !Task.isCancelled else { return }
            repick()
        }
        .task(id: pick.shown) { await draw(pick.shown) }
    }

    private func showsFace(_ pubkey: String) -> Bool {
        GroupVoiceSpeakerPick.showsFace(pubkey, in: FeedService.shared.feedGate, me: groups.account)
    }

    private func repick() {
        let session = voice.session
        let speaking = session.phase == .live ? session.speakingOrder : []
        pick = pick.next(speaking: speaking, inRoom: Set(session.others), me: groups.account,
                         showsFace: showsFace, now: Date())
    }

    /// Swaps the drawn picture once the new one is in memory.
    private func draw(_ pubkey: String?) async {
        if let pubkey, let url = nostrService.profiles[pubkey]?.pictureURL,
           AvatarImageCache.shared.image(for: url) == nil {
            _ = await AvatarImageCache.shared.load(url: url)
            guard !Task.isCancelled, pick.shown == pubkey else { return }
        }
        withAnimation(.easeInOut(duration: GroupVoiceSpeakerPick.fade)) { speaker = pubkey }
    }

    /// Loads the faces of everyone in the room who may be shown, so the first
    /// time someone talks the circle has their picture ready (joining from
    /// the bar never draws the room grid). Never fetches a stranger's picture.
    private func warm(_ others: [String]) {
        nostrService.fetchMissingProfiles(for: others)
        for pk in others where showsFace(pk) {
            guard let url = nostrService.profiles[pk]?.pictureURL,
                  AvatarImageCache.shared.image(for: url) == nil else { continue }
            AvatarImageCache.shared.load(url: url) { _ in }
        }
    }
}
