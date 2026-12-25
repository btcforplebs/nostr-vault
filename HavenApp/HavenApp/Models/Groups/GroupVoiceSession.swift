import Foundation

/// The voice room the app is in, as screens see it (group audio G2,
/// RESEARCH/NV_INTEROP_CALLS_2026_12_03.md §3). One room at a time: joining
/// another group's room leaves this one first. `GroupVoiceService` drives it
/// with the LiveKit SDK; the rules live here so `MediaLogicTests` can check
/// them without a socket. Android twin (G4): data/model/groups/GroupVoiceSession.kt.
struct GroupVoiceSession: Equatable {
    enum Phase: Equatable {
        /// Not in a room.
        case idle
        /// Asking the group's relay for a pass, then connecting to LiveKit.
        case joining
        /// In the room.
        case live
        /// The join or the room ended with a reason a person can read.
        case failed(String)
    }

    /// The room's group; nil when idle and nothing failed.
    private(set) var ref: GroupRef?
    private(set) var phase: Phase = .idle
    /// false: a listen-only pass (the relay gave a non-member of a public
    /// group one). Listen-only never asks for the microphone.
    private(set) var canPublish = false
    /// The microphone is off. Always true for a listen-only pass.
    private(set) var muted = true
    /// Who else is in the room: lowercase 64-hex pubkeys, each once, in join order.
    private(set) var others: [String] = []
    /// Who is talking right now (us included), by pubkey.
    private(set) var speaking: Set<String> = []
    /// The same people as `speaking`, loudest first (LiveKit's active
    /// speakers order), for the folded circle's face (GroupVoiceSpeakerPick).
    private(set) var speakingOrder: [String] = []
    /// Who else in the room has the microphone on (a published, unmuted
    /// microphone track). Everyone else in `others` shows a muted mark,
    /// listen-only passes included. Android reads the same signal
    /// (GroupVoiceService.people: micOn).
    private(set) var micOn: Set<String> = []
    /// Counts joins, so the answer to an old join can't change a newer one.
    private(set) var attempt = 0

    var isActive: Bool { phase == .joining || phase == .live }
    var isListenOnly: Bool { phase == .live && !canPublish }
    /// The microphone switch does anything.
    var canToggleMute: Bool { phase == .live && canPublish }

    /// Whether `ref`'s room is the one we are in or joining.
    func isIn(_ ref: GroupRef) -> Bool { isActive && self.ref == ref }

    /// Whether the room's group just left the list (left, deleted or removed),
    /// so the room, and an open microphone, has to go too. A public group
    /// listened to without joining was never in the list, and stays.
    func lostGroup(before: Set<GroupRef>, after: Set<GroupRef>) -> Bool {
        guard isActive, let ref else { return false }
        return before.contains(ref) && !after.contains(ref)
    }

    // MARK: - Steps

    /// Starts a join; returns its attempt number. The caller leaves the old
    /// room first when `needsLeave(for:)` says so.
    mutating func beginJoin(_ ref: GroupRef) -> Int {
        attempt &+= 1
        self = GroupVoiceSession(ref: ref, phase: .joining, attempt: attempt)
        return attempt
    }

    /// The room before joining `ref` has to be left first (one room at a time).
    func needsLeave(for ref: GroupRef) -> Bool { isActive && self.ref != ref }

    /// Connected with a pass. Everyone joins muted (Logen 1ec19747): walking
    /// into a room never puts your voice in it before you choose to talk. A
    /// member unmutes with the switch, which is when the microphone is first
    /// asked for; a listen-only pass stays muted. Ignored for an old attempt.
    /// Web: GroupVoiceRoom.jsx; Android: GroupVoiceSession.kt.
    mutating func connected(attempt: Int, canPublish: Bool) {
        guard attempt == self.attempt, phase == .joining else { return }
        phase = .live
        self.canPublish = canPublish
        muted = true
    }

    /// The join or the room ended badly. Ignored for an old attempt.
    mutating func failed(attempt: Int, _ reason: String) {
        guard attempt == self.attempt, isActive else { return }
        let ref = self.ref
        self = GroupVoiceSession(ref: ref, phase: .failed(reason), attempt: attempt)
    }

    /// Left on purpose (or the account changed): back to idle, and any join
    /// still in flight is now old.
    mutating func left() {
        attempt &+= 1
        self = GroupVoiceSession(attempt: attempt)
    }

    /// Clears a failure once it has been shown.
    mutating func dismissFailure() {
        guard case .failed = phase else { return }
        self = GroupVoiceSession(attempt: attempt)
    }

    /// The microphone switched. Refused (no change, false) on a listen-only
    /// pass or outside a room.
    @discardableResult
    mutating func setMuted(_ value: Bool) -> Bool {
        guard canToggleMute || value else { return false }
        guard phase == .live else { return false }
        muted = value
        if value, let me = speakingSelf {
            speaking.remove(me)
            speakingOrder.removeAll { $0 == me }
        }
        return true
    }

    /// Who is in the room, who is talking (`speakingIdentities` loudest
    /// first) and whose microphone is on, from LiveKit identities (`<pubkey><suffix>`). `me` is left out of `others`
    /// and `micOn` (our own microphone is `muted`); identities that don't
    /// start with 64 hex are dropped. Ignored unless live.
    mutating func roster(identities: [String], speakingIdentities: [String], micOnIdentities: [String], me: String) {
        guard phase == .live else { return }
        let self64 = me.lowercased()
        var seen = Set<String>()
        others = identities.compactMap(GroupVoice.pubkey(fromIdentity:)).filter {
            $0 != self64 && seen.insert($0).inserted
        }
        var heard = Set<String>()
        speakingOrder = speakingIdentities.compactMap(GroupVoice.pubkey(fromIdentity:)).filter {
            !(muted && $0 == self64) && heard.insert($0).inserted
        }
        speaking = heard
        micOn = Set(micOnIdentities.compactMap(GroupVoice.pubkey(fromIdentity:))).subtracting([self64])
        speakingSelf = self64
    }

    /// Whether `pubkey`'s tile shows the muted mark: our own microphone is
    /// off, or someone else has no unmuted microphone track.
    func isMicOff(_ pubkey: String, me: String) -> Bool {
        pubkey.lowercased() == me.lowercased() ? muted : !micOn.contains(pubkey.lowercased())
    }

    /// The profile a tap on `pubkey`'s tile opens, over the room (the call
    /// keeps going): the lowercase pubkey while live and that person is in
    /// the room, us included (our own profile shows how others see us).
    /// nil for anyone not in the room, so a stale tile opens nothing.
    /// Android: GroupVoiceRoomScreen onProfileClick; web: GroupVoiceRoom.jsx.
    func profileTarget(_ pubkey: String, me: String) -> String? {
        guard phase == .live else { return nil }
        let pk = pubkey.lowercased()
        return pk == me.lowercased() || others.contains(pk) ? pk : nil
    }

    /// The account last passed to `roster`, so muting drops it from `speaking`.
    private var speakingSelf: String?

    private init(ref: GroupRef? = nil, phase: Phase = .idle, attempt: Int) {
        self.ref = ref
        self.phase = phase
        self.attempt = attempt
    }

    init() {}
}

extension GroupVoiceSession {
    /// The second line under "Voice room" on a group chat's Join bar, or nil
    /// for none. `people` is who the bar shows (LiveKit's list in the room,
    /// else the relay's 39004). Outside the room, no 39004 (or an empty one)
    /// says nothing about who is talking: pyramid on LiveKit Cloud never
    /// publishes one (G6 check with Flotilla, 12-03), so the bar reads just
    /// "Voice room" instead of claiming nobody is there. Web twin: #2982.
    func barLine(for ref: GroupRef, people: [String]) -> String? {
        if isIn(ref) {
            if phase == .joining { return "Joining…" }
            return isListenOnly ? "You're listening" : "You're in · \(people.count) here"
        }
        return people.isEmpty ? nil : "\(people.count) in the room"
    }
}

extension GroupVoiceSession {
    /// What a tap on the folded tab bar's voice button does (the room kept
    /// live in the background while you use the app).
    enum CollapsedTap: Equatable {
        /// Switch the microphone: a member, in the room.
        case toggleMute
        /// Open the room: still joining, or a listen-only pass (no microphone).
        case openRoom
    }

    /// nil: not in a room, so the folded bar shows no voice button.
    var collapsedTap: CollapsedTap? {
        guard isActive else { return nil }
        return canToggleMute ? .toggleMute : .openRoom
    }

    /// The microphone symbol for this state; a listen-only pass shows headphones.
    var micSymbol: String {
        if phase == .live && !canPublish { return "headphones" }
        return muted ? "mic.slash.fill" : "mic.fill"
    }

    /// The spoken name of the folded bar's voice button.
    var collapsedLabel: String {
        switch collapsedTap {
        case .toggleMute: return muted ? "Unmute" : "Mute"
        case .openRoom: return "Open the voice room"
        case nil: return ""
        }
    }
}
