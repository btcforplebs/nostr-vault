import Foundation
import AVFoundation
import Combine
import LiveKit

/// The group voice room the app is in (group audio G2,
/// RESEARCH/NV_INTEROP_CALLS_2026_12_03.md §3), on the LiveKit Swift SDK.
///
/// - Audio only: no camera track is ever published, and other people's
///   video (Flotilla can share a camera or screen) is never subscribed.
/// - One room at a time: joining another group's room leaves this one first.
/// - A listen-only pass (pyramid gives one to a non-member of a public
///   group) joins muted and never asks for the microphone. A member joins
///   with the microphone on, asking for it the first time.
/// - The audio session is LiveKit's: playback only while nobody here talks,
///   play-and-record once the microphone is on, handed back on leave. The
///   app's own players pause on join and keep off the session until leave.
/// - Switching accounts leaves the room: the pass belongs to the account
///   that asked for it.
///
/// Screens read `session`. Android twin (G4): service/groups/GroupVoiceService.kt.
@MainActor
final class GroupVoiceService: ObservableObject {
    static let shared = GroupVoiceService()

    @Published private(set) var session = GroupVoiceSession() {
        // "Play in room" on song rows watches RoomMusic, not the session.
        didSet { if music.canPlay != session.canToggleMute { music.canPlay = session.canToggleMute } }
    }
    /// Emoji reactions on faces in the room now (Logen e11876a8): each one
    /// someone sends, and your own as you send it. Nothing is kept.
    let faceReactions = VoiceFaceReactions()
    /// Music played into the room and who is playing what (RoomMusic).
    let music = RoomMusic()

    private var room: Room?
    private var account = ""
    private var adapter: Adapter?
    private var lifecycle = Set<AnyCancellable>()

    private init() {
        ConfigService.shared.activeAccountSwitches
            .sink { [weak self] _ in
                guard let self, self.session.isActive,
                      ConfigService.shared.activeAccountHexPubkey != self.account else { return }
                Task { await self.leave() }
            }
            .store(in: &lifecycle)
        // Taken out by an admin, or the group deleted: the row stays, the room doesn't.
        GroupService.shared.removedFrom
            .sink { [weak self] ref in
                guard let self, self.session.isIn(ref) else { return }
                // Your own Leave needs no notice.
                if !GroupService.shared.pendingLeaves.values.contains(where: { $0.ref == ref }) {
                    ErrorNotificationManager.shared.show("You're no longer in this group, so you left its voice room.")
                }
                Task { await self.leave() }
            }
            .store(in: &lifecycle)
        // Leaving or deleting a group yourself takes its row away, and ends its voice room.
        GroupService.shared.$entries
            .map { Set($0.map(\.ref)) }
            .scan((before: Set<GroupRef>(), after: Set<GroupRef>())) { (before: $0.after, after: $1) }
            .sink { [weak self] change in
                guard let self, self.session.lostGroup(before: change.before, after: change.after) else { return }
                Task { await self.leave() }
            }
            .store(in: &lifecycle)
        music.publish = { [weak self] data, to in await self?.publishNowPlaying(data, to: to) ?? false }
        music.micOn = { [weak self] in
            guard let self else { return false }
            if self.session.muted { await self.setMuted(false) }
            return self.session.phase == .live && !self.session.muted
        }
    }

    // MARK: - Join and leave

    /// Joins `ref`'s room, leaving any other room first. The outcome is in
    /// `session`: live, or failed with a reason the bar can show.
    func join(_ ref: GroupRef) async {
        if session.isIn(ref) { return }
        if session.needsLeave(for: ref) { await leave() }
        let me = ConfigService.shared.activeAccountHexPubkey
        let attempt = session.beginJoin(ref)
        account = me

        let pass: GroupVoice.Credentials
        switch await GroupVoiceToken.fetch(ref, account: me) {
        case .success(let value): pass = value
        case .failure(let failure):
            session.failed(attempt: attempt, failure.message)
            return
        }
        guard attempt == session.attempt else { return }

        let room = Room()
        let adapter = Adapter(service: self, attempt: attempt)
        room.add(delegate: adapter)
        self.room = room
        self.adapter = adapter
        // Before connect, so no stream opened on arrival is missed.
        do {
            // autoSubscribe off: audio publications are subscribed one by
            // one (`subscribeAudio`), so no video ever comes down.
            try await room.connect(url: pass.serverURL, token: pass.token,
                                   connectOptions: ConnectOptions(autoSubscribe: false))
        } catch {
            guard attempt == session.attempt else { return }
            await drop(room)
            session.failed(attempt: attempt, "Couldn't connect to the voice room.")
            return
        }
        guard attempt == session.attempt, self.room === room else {
            await room.disconnect()
            return
        }

        Self.quietAppPlayers()
        await subscribeAudio(in: room)
        guard attempt == session.attempt else { return }
        // Joins muted: the microphone (and its permission prompt) waits for
        // the first Unmute (setMuted).
        session.connected(attempt: attempt, canPublish: pass.canPublish)
        refreshRoster()
    }

    /// Leaves the room (or stops a join in flight). Safe when not in one.
    func leave() async {
        let room = self.room
        session.left()
        if let room { await drop(room) }
    }

    /// Clears a failed join from the bar.
    func dismissFailure() { session.dismissFailure() }

    // MARK: - Microphone

    /// Turns the microphone on or off. Does nothing on a listen-only pass.
    func setMuted(_ muted: Bool) async {
        guard let room, session.phase == .live else { return }
        if !muted {
            guard session.canToggleMute else { return }
            guard await Self.microphoneAllowed() else {
                ErrorNotificationManager.shared.show("Microphone access is off. Turn it on for Nostr Vault in Settings to talk.")
                return
            }
        }
        // Music rides the microphone track: muting stops it.
        if muted { await music.stop() }
        let before = session.muted
        guard session.setMuted(muted) else { return }
        do {
            try await room.localParticipant.setMicrophone(enabled: !muted)
        } catch {
            session.setMuted(before)
        }
        refreshRoster()
    }

    func toggleMute() {
        Task { await setMuted(!session.muted) }
    }

    // MARK: - Reactions

    /// Sends `pick` to the people in the room now (one reliable LiveKit data
    /// message on `nostr.reaction`, NIP-29; nothing stored) and shows it on
    /// your face at once. A listen-only pass sends nothing (pyramid sets
    /// canPublishData false); past one per 300 ms or 5 in 2 s nothing goes. -> sent
    @discardableResult
    func react(_ pick: ReactionPick) async -> Bool {
        guard let room, session.canToggleMute, !account.isEmpty else { return false }
        let me = account.lowercased()
        guard let data = ReactionWire.encodeRoom(pick.content, custom: pick.custom),
              let wire = ReactionWire.decodeRoom(data, topic: ReactionWire.roomTopic),
              faceReactions.allowSend(from: me) else { return false }
        // The wire drops the shortcode; your own face keeps the one you picked.
        let sent = pick.custom.map { ReactionWire.RoomReaction(emoji: $0.content, custom: $0) } ?? wire
        faceReactions.add(from: me, sent, mine: true)
        do {
            try await room.localParticipant.publish(data: data,
                                                    options: DataPublishOptions(topic: ReactionWire.roomTopic, reliable: true))
            return true
        } catch {
            return false
        }
    }

    /// Sends `nv.nowplaying` bytes (RoomNowPlaying) to everyone, or only to
    /// `identities` (a newcomer). A listen-only pass sends nothing.
    private func publishNowPlaying(_ data: Data, to identities: [String]?) async -> Bool {
        guard let room, session.canToggleMute else { return false }
        let options = DataPublishOptions(destinationIdentities: (identities ?? []).map { Participant.Identity(from: $0) },
                                         topic: RoomNowPlaying.topic, reliable: true)
        do {
            try await room.localParticipant.publish(data: data, options: options)
            return true
        } catch {
            return false
        }
    }

    /// A reaction packet from someone in the room. The sender is its LiveKit
    /// identity (relay-signed token), its first 64 characters the pubkey, as
    /// the faces are; a packet with no participant identity (not known yet,
    /// or the server), a non-key identity, our own and anyone blocked are dropped.
    fileprivate func received(attempt: Int, identity: String?, data: Data, topic: String) {
        guard attempt == session.attempt, session.phase == .live,
              let identity, !identity.isEmpty,
              let from = GroupVoice.pubkey(fromIdentity: identity),
              from != account.lowercased(),
              !FeedService.shared.feedGate.blocked.contains(from) else { return }
        if let wire = RoomNowPlaying.decode(data, topic: topic) {
            music.received(wire, from: from)
        } else if let reaction = ReactionWire.decodeRoom(data, topic: topic) {
            faceReactions.add(from: from, reaction, mine: false)
        }
    }

    /// Whether `ref`'s relay hosts voice rooms (for the create/edit switch).
    func relaySupportsRooms(_ ref: GroupRef) async -> Bool {
        await GroupVoiceToken.relaySupportsRooms(ref)
    }

    // MARK: - Room events

    fileprivate func roomChanged(attempt: Int) {
        guard attempt == session.attempt, let room else { return }
        Task { await subscribeAudio(in: room) }
        refreshRoster()
    }

    /// Someone came in: if you are playing music, they are told what.
    fileprivate func arrived(attempt: Int, identity: String?) {
        guard attempt == session.attempt, session.phase == .live, let identity, !identity.isEmpty else { return }
        Task { await music.newcomer(identity) }
    }

    fileprivate func roomEnded(attempt: Int, error: LiveKitError?) {
        guard attempt == session.attempt, let room else { return }
        let wasLive = session.phase == .live
        Task { await drop(room) }
        if wasLive {
            session.failed(attempt: attempt, error == nil ? "The voice room ended." : "Lost the voice room.")
        }
    }

    private func refreshRoster() {
        guard let room else { return }
        let identities = room.remoteParticipants.values.compactMap { $0.identity?.stringValue }
        // Loudest first: LiveKit keeps activeSpeakers sorted by level. Anyone
        // still flagged as speaking but not in it goes after.
        var talking = room.activeSpeakers.filter(\.isSpeaking).compactMap { $0.identity?.stringValue }
        talking += room.remoteParticipants.values.filter(\.isSpeaking).compactMap { $0.identity?.stringValue }
        if room.localParticipant.isSpeaking, let mine = room.localParticipant.identity?.stringValue {
            talking.append(mine)
        }
        // Android's test: a microphone track published and not muted.
        let micOn = room.remoteParticipants.values.filter { $0.isMicrophoneEnabled() }
            .compactMap { $0.identity?.stringValue }
        session.roster(identities: identities, speakingIdentities: talking, micOnIdentities: micOn, me: account)
        music.roster(Set(session.others), me: account)
    }

    /// Subscribes every audio track not yet subscribed; video stays off.
    private func subscribeAudio(in room: Room) async {
        for participant in room.remoteParticipants.values {
            for case let pub as RemoteTrackPublication in participant.trackPublications.values
            where pub.kind == .audio && !pub.isSubscribed {
                try? await pub.set(subscribed: true)
            }
        }
    }

    private func drop(_ room: Room) async {
        if self.room === room {
            self.room = nil
            adapter = nil
            faceReactions.clear()
            Task { await music.roomGone() }
            AudioSessionManager.shared.callIsActive = false
        }
        await room.disconnect()
    }

    // MARK: - Helpers

    /// The app's own players pause (through their own pause, so buttons and
    /// the lock screen stay true) and keep off the audio session: a video
    /// taking it for `.playback` would cut the microphone.
    private static func quietAppPlayers() {
        AudioSessionManager.shared.callIsActive = true
        MusicPlayerService.shared.pause()
        PiPManager.shared.pausePlayer()
        if let url = VideoPlayerCache.shared.activeFullScreenURL {
            VideoPlayerCache.shared.storedPlayer(for: url)?.pause()
        }
    }

    /// Asks for the microphone the first time; false when refused.
    private static func microphoneAllowed() async -> Bool {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return true
        case .denied: return false
        default: return await AVAudioApplication.requestRecordPermission()
        }
    }

    /// LiveKit calls its delegate off the main thread; this hops each event
    /// to the service, tagged with the join it belongs to.
    private final class Adapter: NSObject, RoomDelegate, @unchecked Sendable {
        weak var service: GroupVoiceService?
        let attempt: Int

        init(service: GroupVoiceService, attempt: Int) {
            self.service = service
            self.attempt = attempt
        }

        private func changed() {
            Task { @MainActor [weak service, attempt] in service?.roomChanged(attempt: attempt) }
        }

        func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
            changed()
            let identity = participant.identity?.stringValue
            Task { @MainActor [weak service, attempt] in service?.arrived(attempt: attempt, identity: identity) }
        }
        func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) { changed() }
        func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) { changed() }
        func room(_ room: Room, participant: RemoteParticipant, didPublishTrack publication: RemoteTrackPublication) { changed() }
        // Someone else's microphone going off or on moves their muted mark.
        func room(_ room: Room, participant: RemoteParticipant, didUnpublishTrack publication: RemoteTrackPublication) { changed() }
        func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) { changed() }

        func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String,
                  encryptionType: EncryptionType) {
            let identity = participant?.identity?.stringValue
            Task { @MainActor [weak service, attempt] in
                service?.received(attempt: attempt, identity: identity, data: data, topic: topic)
            }
        }

        func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
            Task { @MainActor [weak service, attempt] in service?.roomEnded(attempt: attempt, error: error) }
        }
    }
}
