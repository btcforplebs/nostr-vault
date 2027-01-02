import SwiftUI

/// The voice room itself (group audio G3): everyone in it, a ring on whoever
/// is talking, the microphone switch and Leave. A listen-only pass says so
/// and has no microphone switch. Closing this view keeps you in the room
/// (the "in a room" bar brings it back). Android twin (G4):
/// ui/screens/groups/GroupVoiceRoomScreen.kt.
struct GroupVoiceRoomView: View {
    /// iPhone and iPad match Android; the Mac says click.
    #if os(macOS)
    static let joinedMutedLine = "You joined muted. Click the microphone to talk."
    #else
    static let joinedMutedLine = "You joined muted. Tap the microphone to talk."
    #endif
    /// Your song plays into the room with your voice off (RoomVoiceMix).
    static let musicMutedLine = "Your song is playing. Your mic is muted."

    let ref: GroupRef
    @ObservedObject private var groups = GroupService.shared
    @ObservedObject private var voice = GroupVoiceService.shared
    @EnvironmentObject var nostrService: NostrService
    @Environment(\.dismiss) private var dismiss
    /// The member whose profile is open over the room (the room keeps going).
    @State private var showingProfile: IdentifiableString?
    /// Emoji reactions on faces (Logen e11876a8); nothing is kept.
    @ObservedObject private var reactions = GroupVoiceService.shared.faceReactions
    /// Music played into the room (RoomMusic): who is playing what.
    @ObservedObject private var music = GroupVoiceService.shared.music
    /// "Alice is talking" under the header (Logen 1ec19747), or nil.
    @State private var talkingLine: String?

    private var session: GroupVoiceSession { voice.session }
    private var inThisRoom: Bool { session.ref == ref }
    private var people: [String] {
        session.phase == .live && inThisRoom ? [groups.account] + session.others : []
    }

    private let columns = [GridItem(.adaptive(minimum: 88, maximum: 120), spacing: 16)]

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 20) {
                    header
                    content
                }
                .padding(20)
                .frame(maxWidth: .infinity)
            }
            controls
        }
        .background(Color.platformWindowBackground.ignoresSafeArea())
        .navigationTitle(groups.displayName(ref))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                // In the room, closing minimises it: the room keeps going and
                // the "in a room" capsule (or the folded bar's microphone)
                // mutes and brings it back.
                if session.isIn(ref) {
                    Button { dismiss() } label: { Label("Minimize", systemImage: "chevron.down") }
                        .labelStyle(.titleAndIcon)
                        .accessibilityIdentifier("voiceRoomMinimize")
                        .help("Keep the room going and close this")
                } else {
                    Button("Done") { dismiss() }
                }
            }
        }
        .onAppear { nostrService.fetchMissingProfiles(for: people) }
        .onChange(of: people) { _, list in nostrService.fetchMissingProfiles(for: list) }
        // Left from elsewhere (the "in a room" bar, an account switch): nothing to show.
        .onChange(of: session.phase) { _, phase in if phase == .idle { dismiss() } }
        .sheet(item: $showingProfile) { p in
            ProfileView(pubkey: p.id, onDismiss: { showingProfile = nil })
                .environmentObject(nostrService)
                .environmentObject(ConfigService.shared)
                #if os(macOS)
                .frame(minWidth: 420, minHeight: 520)
                #endif
        }
    }

    /// The header line while nobody is talking.
    private var idleLine: String {
        guard session.muted && session.canToggleMute else { return "Nobody is talking" }
        return music.isPlayingMine ? Self.musicMutedLine : Self.joinedMutedLine
    }

    private var header: some View {
        VStack(spacing: 6) {
            Label("Voice room", systemImage: "waveform")
                .font(.appSystem(size: 13, weight: .semibold))
                .foregroundColor(.accentText)
            if session.phase == .live && inThisRoom {
                // The same faces and line as the "in a room" bar.
                HStack(spacing: 8) {
                    VoiceTalkingFaces(ref: ref, size: 28, line: $talkingLine)
                    Text(talkingLine ?? idleLine)
                        .font(.appSystem(size: 13, weight: talkingLine == nil ? .regular : .semibold))
                        .foregroundColor(talkingLine == nil ? .secondary : .green)
                        .lineLimit(2)
                        .accessibilityIdentifier("voiceRoomTalking")
                }
                .frame(minHeight: 28)
            }
            if session.isListenOnly && inThisRoom {
                Text("You're listening. Only members can talk.")
                    .font(.appSystem(size: 13))
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
            }
            Text("The group's relay runs this room, and its server can hear the audio.")
                .font(.appSystem(size: 12))
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
        }
    }

    @ViewBuilder
    private var content: some View {
        switch inThisRoom ? session.phase : .idle {
        case .joining:
            ProgressView("Joining…").padding(.top, 40)
        case .failed(let why):
            VStack(spacing: 12) {
                Label(why, systemImage: "exclamationmark.triangle.fill")
                    .font(.appSystem(size: 14))
                    .multilineTextAlignment(.center)
                Button("Try again") { Task { await voice.join(ref) } }
                    .buttonStyle(.borderedProminent)
                    .tint(.havenPurple)
            }
            .padding(.top, 40)
        case .live:
            VStack(spacing: 18) {
                LazyVGrid(columns: columns, spacing: 18) {
                    ForEach(people, id: \.self) { person($0) }
                }
                .frame(minHeight: 160, alignment: .top)
                if let playing = music.room.current {
                    RoomNowPlayingRow(entry: playing, me: groups.account) { dismiss() }
                } else if case .loading(let song) = music.mine {
                    Label("Getting \(song.title)…", systemImage: "music.note").font(.appSystem(size: 13)).foregroundColor(.secondary)
                }
                if let why = music.failure {
                    Text(why).font(.appSystem(size: 13)).foregroundColor(.red).multilineTextAlignment(.center)
                }
                // Members only: a listen-only pass can't send data.
                if session.canToggleMute {
                    VoiceRoomReactionBar { pick in Task { await voice.react(pick) } }
                }
            }
        case .idle:
            Button {
                Task { await voice.join(ref) }
            } label: {
                Label("Join", systemImage: "headphones")
            }
            .buttonStyle(.borderedProminent)
            .tint(.havenPurple)
            .disabled(!groups.canSign)
            .padding(.top, 40)
        }
    }

    private func person(_ pubkey: String) -> some View {
        let me = pubkey == groups.account
        let talking = session.speaking.contains(pubkey)
        let micOff = session.isMicOff(pubkey, me: groups.account)
        let name = me ? "You" : groups.memberName(pubkey, profiles: nostrService.profiles)
        let target = session.profileTarget(pubkey, me: groups.account)
        return Button {
            if let target { showingProfile = IdentifiableString(id: target) }
        } label: { tile(pubkey, me: me, name: name, talking: talking, micOff: micOff) }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name + (talking ? ", talking" : "") + (micOff ? ", muted" : "")
                            + (reactions.faces[pubkey].map { r in ", reacted " + (r.custom?.content ?? r.emoji) } ?? ""))
        .accessibilityHint("Opens the profile")
        .accessibilityIdentifier("voiceRoomPerson")
    }

    private func tile(_ pubkey: String, me: Bool, name: String, talking: Bool, micOff: Bool) -> some View {
        VStack(spacing: 6) {
            face(pubkey)
                .clipShape(Circle())
                .overlay(Circle().stroke(Color.green, lineWidth: 3).padding(-3).opacity(talking ? 1 : 0))
                .overlay(alignment: .bottomTrailing) {
                    // A reaction sits where the mute mark does, then fades
                    // and the mark comes back.
                    ZStack {
                        if let r = reactions.faces[pubkey] {
                            VoiceFaceReactionMark(face: r, imageOk: Self.showsFace(pubkey, me: groups.account))
                                .id(r.key)
                                .offset(x: 6, y: 6)
                                .transition(.asymmetric(insertion: .identity, removal: .opacity))
                        } else {
                            muteMark(me: me, micOff: micOff)
                        }
                    }
                    .animation(Motion.fade, value: reactions.faces[pubkey]?.key)
                }
                .animation(Motion.control, value: talking)
            Text(name)
                .font(.appSystem(size: 12, weight: me ? .semibold : .regular))
                .lineLimit(1)
        }
        .contentShape(Rectangle())
    }

    private static func showsFace(_ pubkey: String, me: String) -> Bool {
        GroupVoiceSpeakerPick.showsFace(pubkey, in: FeedService.shared.feedGate, me: me)
    }

    @ViewBuilder
    private func muteMark(me: Bool, micOff: Bool) -> some View {
        // Everyone's microphone, like Android's tiles: ours red (it's the
        // switch below), others quieter.
        if micOff {
            Image(systemName: "mic.slash.fill")
                .font(.appSystem(size: 11, weight: .bold))
                .padding(5)
                .foregroundColor(me ? .white : .secondary)
                .background(Circle().fill(me ? Color.red : Color.platformSecondaryGroupedBackground))
        }
    }

    /// Someone outside your web (or blocked) gets the group's picture, never
    /// their own: its host would learn your IP the moment you open the room.
    /// The same rule as the folded circle (GroupVoiceSpeakerPick.showsFace).
    @ViewBuilder
    private func face(_ pubkey: String) -> some View {
        if GroupVoiceSpeakerPick.showsFace(pubkey, in: FeedService.shared.feedGate, me: groups.account) {
            AvatarView(url: nostrService.profiles[pubkey]?.pictureURL, pubkey: pubkey, size: 64)
        } else {
            GroupPicture(url: groups.states[ref]?.info?.pictureURL, size: 64)
        }
    }

    private var controls: some View {
        HStack(spacing: 28) {
            if inThisRoom && session.canToggleMute {
                Button { voice.toggleMute() } label: {
                    Image(systemName: session.muted ? "mic.slash.fill" : "mic.fill")
                        .font(.appSystem(size: 20, weight: .semibold))
                        .foregroundColor(session.muted ? .white : .primary)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(session.muted ? Color.red : Color.platformSecondaryGroupedBackground))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(session.muted ? "Unmute" : "Mute")
                .keyboardShortcut("m", modifiers: [.command, .shift])
                RoomMusicButton { dismiss() }
            }
            if inThisRoom && session.isActive {
                Button {
                    Task { await voice.leave() }
                } label: {
                    Image(systemName: "phone.down.fill")
                        .font(.appSystem(size: 20, weight: .semibold))
                        .foregroundColor(.white)
                        .frame(width: 56, height: 56)
                        .background(Circle().fill(Color.red))
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Leave the voice room")
            }
        }
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }
}
