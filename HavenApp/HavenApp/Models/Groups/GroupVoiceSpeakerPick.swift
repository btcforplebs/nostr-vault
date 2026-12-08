import Foundation

/// Whose face the folded tab bar's voice circle shows (plan §6,
/// RESEARCH/NV_VOICE_ROOM_WHO_BEFORE_JOIN_2026_12_08.md): whoever is talking,
/// or the group picture when nobody is, without flicking between faces on a
/// quick back-and-forth. Pure, and takes `now`, so the view only wakes up at
/// `deadline`. Android twin: data/model/groups/GroupVoiceSpeakerPick.kt;
/// web: net/voice-minimise.js speakerPick. All three use the same numbers.
struct GroupVoiceSpeakerPick: Equatable {
    /// A new face stays at least this long, even if they go quiet sooner.
    static let dwell: TimeInterval = 1.5
    /// The shown face went quiet and someone else talks: switch after this
    /// much quiet (LiveKit's speaking flag drops on breaths between words).
    static let handOver: TimeInterval = 0.6
    /// Nobody talks: keep the last face this long, then the group picture.
    static let hold: TimeInterval = 2.0
    /// The crossfade once the new picture has loaded.
    static let fade: TimeInterval = 0.2

    /// The pubkey shown, or nil for the group picture.
    private(set) var shown: String?
    /// When `shown` came up.
    private(set) var since: Date = .distantPast
    /// When `shown` stopped talking; nil while they still talk.
    private(set) var quietSince: Date?
    /// Someone else who may be shown talks: a quiet face hands over rather than holds.
    private(set) var othersTalking = false

    init() {}

    /// The next pick. `speaking` is who talks now, loudest first (LiveKit's
    /// active speakers). `inRoom` is everyone else in the room. `me` is never
    /// shown: you know when you talk, and your own face there reads like a
    /// mirror. `showsFace` says who may be shown at all (inside your web, not
    /// blocked); anyone else talking leaves the group picture up, so a
    /// stranger's picture host never learns your IP from this circle.
    func next(speaking: [String], inRoom: Set<String>, me: String,
              showsFace: (String) -> Bool, now: Date) -> GroupVoiceSpeakerPick {
        let self64 = me.lowercased()
        let room = Set(inRoom.map { $0.lowercased() })
        var seen = Set<String>()
        let candidates = speaking.map { $0.lowercased() }.filter {
            $0 != self64 && room.contains($0) && seen.insert($0).inserted && showsFace($0)
        }
        var out = self
        // Left the room (or now blocked): drop them at once.
        if let pk = shown, !room.contains(pk) || !showsFace(pk) || pk == self64 {
            out = GroupVoiceSpeakerPick()
        }
        guard let pk = out.shown else {
            if let first = candidates.first { out.show(first, now: now) }
            return out
        }
        // Sticky: still talking, stays, even if someone louder starts.
        if candidates.contains(pk) {
            out.quietSince = nil
            out.othersTalking = false
            return out
        }
        let quiet = out.quietSince ?? now
        out.quietSince = quiet
        out.othersTalking = !candidates.isEmpty
        guard now.timeIntervalSince(out.since) >= Self.dwell else { return out }
        if let first = candidates.first {
            if now.timeIntervalSince(quiet) >= Self.handOver { out.show(first, now: now) }
        } else if now.timeIntervalSince(quiet) >= Self.hold {
            out = GroupVoiceSpeakerPick()
        }
        return out
    }

    /// When `next` could change its answer with nothing else changing, or nil
    /// when only a new speaker list can.
    var deadline: Date? {
        guard shown != nil, let quiet = quietSince else { return nil }
        let wait = quiet.addingTimeInterval(othersTalking ? Self.handOver : Self.hold)
        return max(since.addingTimeInterval(Self.dwell), wait)
    }

    private mutating func show(_ pk: String, now: Date) {
        shown = pk
        since = now
        quietSince = nil
        othersTalking = false
    }

    /// Whether `pubkey`'s own picture may be drawn in a voice room (the
    /// folded circle and the room grid): you, or someone the gate calls
    /// inside your web. Outside, loose or blocked people get the group
    /// picture, the same rule the group chat's fold uses (GroupWebFold).
    static func showsFace(_ pubkey: String, in web: WebGate.Web, me: String) -> Bool {
        let key = pubkey.lowercased()
        if !me.isEmpty && key == me.lowercased() { return true }
        return WebGate.judge(WebGate.Subject(signer: key), in: web, reach: .web,
                             always: me.isEmpty ? [] : [me]) == .inside
    }
}
