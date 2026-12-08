import SwiftUI

/// Who is around in a group chat, in one slim row under the title: "In
/// voice" (faces from the relay's 39004, or LiveKit once you're in the room;
/// tap to open it) and "Active recently" (posted in the last 10 minutes,
/// GroupActivity). Hidden when both are empty. A failed voice join shows
/// its reason here until dismissed. Join itself is in the header
/// (GroupVoiceJoinButton). Names only from the profile cache. Faces of
/// people outside your web show the group's picture instead.
/// Android twin: ui/screens/groups/GroupVoiceBar.kt.
struct GroupPresenceStrip: View {
    let ref: GroupRef
    @Binding var showingRoom: Bool
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var voice = GroupVoiceService.shared
    @EnvironmentObject var nostrService: NostrService
    /// Re-read once a minute, so someone drops off when their 10 minutes pass.
    @State private var now = Date()
    private let tick = Timer.publish(every: 60, on: .main, in: .common).autoconnect()

    private static let maxFaces = 4

    private var inVoice: [String] {
        guard groups.voiceSupport(ref)?.hasRoom == true else { return [] }
        // In the room: LiveKit knows first; the 39004 can lag a few seconds.
        if voice.session.isIn(ref), voice.session.phase == .live {
            return [groups.account] + voice.session.others
        }
        return groups.voiceParticipants(ref)
    }

    private var active: [String] {
        let posts = (groups.states[ref]?.timeline.messages ?? []).map { (pubkey: $0.senderPubkey, createdAt: $0.createdAt) }
        return GroupActivity.activeRecently(posts, me: groups.account, now: now)
    }

    private var failure: String? {
        if case .failed(let why) = voice.session.phase, voice.session.ref == ref { return why }
        return nil
    }

    var body: some View {
        let voicePeople = inVoice
        let activePeople = active
        VStack(spacing: 0) {
            if !voicePeople.isEmpty || !activePeople.isEmpty {
                HStack(spacing: 14) {
                    if !voicePeople.isEmpty {
                        Button { showingRoom = true } label: {
                            group(title: "In voice", icon: "waveform", tint: .accentText, people: voicePeople)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Opens the voice room")
                    }
                    if !activePeople.isEmpty {
                        group(title: "Active recently", icon: "circle.fill", tint: .green, people: activePeople)
                    }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            if let failure {
                HStack(spacing: 8) {
                    Label(failure, systemImage: "exclamationmark.triangle.fill")
                        .font(.appSystem(size: 12))
                        .lineLimit(2)
                    Spacer()
                    Button("Dismiss") { voice.dismissFailure() }
                        .font(.appSystem(size: 12, weight: .semibold))
                        .buttonStyle(.plain)
                        .foregroundColor(.accentText)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 6)
            }
            if !voicePeople.isEmpty || !activePeople.isEmpty || failure != nil { Divider() }
        }
        .onReceive(tick) { now = $0 }
        .onAppear { nostrService.fetchMissingProfiles(for: inVoice) }
        .onChange(of: inVoice) { _, list in nostrService.fetchMissingProfiles(for: list) }
    }

    /// Someone outside your web (or blocked) gets the group's picture, never
    /// their own: its host would learn your IP as soon as this header shows.
    /// The same rule as the voice room grid and the folded voice circle.
    @ViewBuilder
    private func face(_ pubkey: String) -> some View {
        if GroupVoiceSpeakerPick.showsFace(pubkey, in: FeedService.shared.feedGate, me: groups.account) {
            AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 22)
        } else {
            GroupPicture(url: groups.states[ref]?.info?.pictureURL, size: 22)
        }
    }

    private func group(title: String, icon: String, tint: Color, people: [String]) -> some View {
        HStack(spacing: 6) {
            Image(systemName: icon)
                .font(.appSystem(size: icon == "circle.fill" ? 7 : 11, weight: .semibold))
                .foregroundColor(tint)
                .accessibilityHidden(true)
            Text(title)
                .font(.appSystem(size: 12, weight: .semibold))
                .foregroundColor(.secondary)
            HStack(spacing: -6) {
                ForEach(people.prefix(Self.maxFaces), id: \.self) { pubkey in
                    face(pubkey)
                        .clipShape(Circle())
                        .overlay(Circle().stroke(Color.platformWindowBackground, lineWidth: 1.5))
                }
                if people.count > Self.maxFaces {
                    Text("+\(people.count - Self.maxFaces)")
                        .font(.appSystem(size: 10, weight: .semibold))
                        .frame(width: 22, height: 22)
                        .background(Circle().fill(Color.platformSecondaryGroupedBackground))
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(title): " + people.prefix(Self.maxFaces)
            .map { CleanMode.shown(groups.memberName($0, profiles: nostrService.profiles)) }
            .joined(separator: ", "))
    }
}
