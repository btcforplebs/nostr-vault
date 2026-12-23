import SwiftUI

/// The talkers' faces at the start of the "in a room" bar (Logen 1ec19747),
/// overlapped, with the bar's "Alice is talking" line handed back through
/// `line`. `GroupVoiceTalkers` holds the rules (the SPEAKER pick leads, the
/// rest stay for its hold); this view only wakes up at its deadline. Nobody
/// talking: the green waveform the bar always had. Only people outside your
/// web talking: the group's picture, never theirs. Android twin:
/// ui/screens/groups/VoiceTalkingFaces.kt; web: GroupVoiceRoom.jsx talkers.
struct VoiceTalkingFaces: View {
    let ref: GroupRef
    /// The whole slot is this tall; one face fills it.
    var size: CGFloat = 40
    /// "Alice is talking", or nil when nobody (but maybe you) talks.
    @Binding var line: String?
    /// The narrow bar: three or more talkers read "Alice and 2 others".
    var short = false
    @ObservedObject private var voice = GroupVoiceService.shared
    @ObservedObject private var groups = GroupService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var talkers = GroupVoiceTalkers()

    var body: some View {
        let faces = talkers.faces(showsFace: showsFace)
        Group {
            if !faces.isEmpty {
                stack(faces)
            } else if !talkers.talkers.isEmpty {
                GroupPicture(url: groups.states[ref]?.info?.pictureURL, size: size)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.green, lineWidth: 2))
            } else {
                Image(systemName: "waveform")
                    .font(.appSystem(size: 16, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: size, height: size)
                    .background(Circle().fill(Color.green))
            }
        }
        .transition(Motion.travel(.opacity))
        // The faces shrink and slide over to make room for one more.
        .animation(Motion.moving(.easeInOut(duration: GroupVoiceSpeakerPick.fade)), value: faces)
        .accessibilityHidden(true)
        .onAppear { repick() }
        .onChange(of: voice.session) { _, _ in repick() }
        .onChange(of: nostrService.profiles.count) { _, _ in line = talkers.line(name: name, short: short) }
        .task(id: talkers.deadline) {
            guard let deadline = talkers.deadline else { return }
            let wait = deadline.timeIntervalSinceNow
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000) + 20_000_000) }
            guard !Task.isCancelled else { return }
            repick()
        }
    }

    /// Faces overlap by a third; two or more shrink so the slot keeps its width budget.
    private func stack(_ faces: [String]) -> some View {
        let face = faces.count == 1 ? size : size * 0.8
        let step = face * 0.62
        return ZStack(alignment: .leading) {
            ForEach(Array(faces.enumerated()), id: \.element) { i, pk in
                AvatarView(url: nostrService.profiles[pk]?.pictureURL, pubkey: pk, size: face)
                    .clipShape(Circle())
                    .overlay(Circle().stroke(Color.green, lineWidth: 2))
                    .background(Circle().fill(Color.platformWindowBackground).padding(-1.5))
                    .offset(x: CGFloat(i) * step)
                    .zIndex(Double(faces.count - i))
                    .transition(Motion.travel(.opacity))
            }
        }
        .frame(width: face + CGFloat(faces.count - 1) * step, height: size, alignment: .leading)
    }

    private func showsFace(_ pubkey: String) -> Bool {
        GroupVoiceSpeakerPick.showsFace(pubkey, in: FeedService.shared.feedGate, me: groups.account)
    }

    private func name(_ pubkey: String) -> String {
        groups.memberName(pubkey, profiles: nostrService.profiles)
    }

    private func repick() {
        let session = voice.session
        let speaking = session.phase == .live ? session.speakingOrder : []
        talkers = talkers.next(speaking: speaking, inRoom: Set(session.others), me: groups.account,
                               showsFace: showsFace, now: Date())
        let next = talkers.line(name: name, short: short)
        if next != line { line = next }
    }
}
