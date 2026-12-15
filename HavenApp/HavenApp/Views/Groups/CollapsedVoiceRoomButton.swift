import SwiftUI

/// The folded tab bar's stand-in for the "in a room" capsule
/// (GroupVoiceInRoomBar): a small circle with whoever is talking (else the
/// group's picture, VoiceSpeakerFace) and the microphone as a corner badge,
/// left of the now-playing disc. Tap mutes and unmutes, so the room keeps going in
/// the background while you scroll; hold opens the emoji bar to react, with
/// Open room at its end (Logen e11876a8: no Leave here, that's in the room).
/// A listen-only pass (or a join still connecting) opens the room instead.
/// Nothing at all when not in a room, so the folded bar is unchanged.
struct CollapsedVoiceRoomButton: View {
    @ObservedObject private var voice = GroupVoiceService.shared
    @EnvironmentObject var nostrService: NostrService
    @State private var showingRoom = false
    /// The hold's emoji bar is up.
    @State private var showingBar = false
    /// Whose face the circle shows, for the spoken label.
    @State private var speaker: String?

    private static let size: CGFloat = 36
    private static let badge: CGFloat = 14

    /// Green live microphone, red muted, grey headphones for a listen-only pass.
    private static func badgeColor(_ session: GroupVoiceSession, tap: GroupVoiceSession.CollapsedTap) -> Color {
        if tap == .openRoom { return .gray }
        return session.muted ? .red : .green
    }

    /// ", Alice talking" while the circle shows someone.
    private var talkingSuffix: String {
        guard let speaker else { return "" }
        return ", " + GroupService.shared.memberName(speaker, profiles: nostrService.profiles) + " talking"
    }

    private func press(_ tap: GroupVoiceSession.CollapsedTap) {
        switch tap {
        case .toggleMute: voice.toggleMute()
        case .openRoom: showingRoom = true
        }
    }

    var body: some View {
        let session = voice.session
        if let ref = session.ref, let tap = session.collapsedTap {
            let canReact = tap == .toggleMute && session.canToggleMute && session.phase == .live
            Group {
                let mutedMember = session.muted && tap == .toggleMute
                ZStack {
                    VoiceSpeakerFace(ref: ref, size: Self.size, speaker: $speaker)
                    if session.phase == .joining {
                        Circle().fill(Color.black.opacity(0.35))
                        ProgressView().controlSize(.mini).tint(.white)
                    }
                }
                .frame(width: Self.size, height: Self.size)
                .overlay {
                    // Red while muted, so mute still reads at a glance; else
                    // brighter while someone talks, like the room's avatars.
                    Circle()
                        .stroke(mutedMember ? Color.red : Color.green.opacity(session.speaking.isEmpty ? 0.35 : 0.9),
                                lineWidth: 2)
                        .padding(-3)
                }
                .overlay(alignment: .bottomTrailing) {
                    if session.phase != .joining {
                        Image(systemName: session.micSymbol)
                            .font(.appSystem(size: 8, weight: .bold))
                            .foregroundColor(.white)
                            .frame(width: Self.badge, height: Self.badge)
                            .background(Circle().fill(Self.badgeColor(session, tap: tap)))
                            .overlay(Circle().stroke(Color.platformWindowBackground, lineWidth: 1.5))
                            .offset(x: 3, y: 3)
                    }
                }
                .contentShape(Circle())
            }
            .onTapGesture { press(tap) }
            .onLongPressGesture(minimumDuration: 0.35) {
                if canReact { showingBar = true } else { showingRoom = true }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityAddTraits(.isButton)
            .accessibilityIdentifier("collapsedVoiceRoom")
            .accessibilityLabel(session.collapsedLabel + talkingSuffix)
            .accessibilityValue(GroupService.shared.displayName(ref))
            .accessibilityAction { press(tap) }
            .accessibilityAction(named: "React") { if canReact { showingBar = true } }
            .accessibilityAction(named: "Open the voice room") { showingRoom = true }
            .popover(isPresented: $showingBar) {
                VoiceRoomReactionBar(onPick: { pick in
                    Task { await voice.react(pick) }
                }, onOpenRoom: {
                    showingBar = false
                    showingRoom = true
                })
                .padding(10)
                #if os(iOS)
                .presentationCompactAdaptation(.popover)
                #endif
            }
            .sheet(isPresented: $showingRoom) {
                NavigationStack { GroupVoiceRoomView(ref: ref) }
                    .environmentObject(nostrService)
            }
        }
    }
}
