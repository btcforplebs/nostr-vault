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
    /// Counts joins, so the answer to an old join can't change a newer one.
    private(set) var attempt = 0

    var isActive: Bool { phase == .joining || phase == .live }
    var isListenOnly: Bool { phase == .live && !canPublish }
    /// The microphone switch does anything.
    var canToggleMute: Bool { phase == .live && canPublish }

    /// Whether `ref`'s room is the one we are in or joining.
    func isIn(_ ref: GroupRef) -> Bool { isActive && self.ref == ref }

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

    /// Connected with a pass. A listen-only pass joins muted; a member joins
    /// with the microphone on, unless the microphone is refused (`micAllowed`).
    /// Ignored for an old attempt.
    mutating func connected(attempt: Int, canPublish: Bool, micAllowed: Bool) {
        guard attempt == self.attempt, phase == .joining else { return }
        phase = .live
        self.canPublish = canPublish
        muted = !(canPublish && micAllowed)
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
        if value, let me = speakingSelf { speaking.remove(me) }
        return true
    }

    /// Who is in the room and who is talking, from LiveKit identities
    /// (`<pubkey><suffix>`). `me` is left out of `others`; identities that
    /// don't start with 64 hex are dropped. Ignored unless live.
    mutating func roster(identities: [String], speakingIdentities: [String], me: String) {
        guard phase == .live else { return }
        let self64 = me.lowercased()
        var seen = Set<String>()
        others = identities.compactMap(GroupVoice.pubkey(fromIdentity:)).filter {
            $0 != self64 && seen.insert($0).inserted
        }
        speaking = Set(speakingIdentities.compactMap(GroupVoice.pubkey(fromIdentity:)))
        if muted { speaking.remove(self64) }
        speakingSelf = self64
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
