import Foundation

/// Who the "in a room" bar names as talking, with their faces (Logen
/// 1ec19747): "Alice is talking", "Alice and Bob are talking", "Alice, Bob
/// and 2 others are talking". It builds on the SPEAKER helper
/// (GroupVoiceSpeakerPick, #3301/#3305/#3306): the pick's face leads, so the
/// bar and the folded circle always agree. Everyone else who talked stays
/// listed for the pick's `hold` after their last word, because LiveKit's
/// speaking flag drops on every breath and the line must not flicker. Pure,
/// and takes `now`, so the view only wakes up at `deadline`. Web twin:
/// net/voice-minimise.js talkersPick.
struct GroupVoiceTalkers: Equatable {
    /// At most this many faces in the bar; the rest are counted in the line.
    static let maxFaces = 3

    /// The folded circle's pick: whose face leads.
    private(set) var pick = GroupVoiceSpeakerPick()
    /// Others in the room by when they last talked.
    private(set) var lastHeard: [String: Date] = [:]
    /// Others in the order they started talking, so the list never reorders
    /// while people take turns.
    private(set) var order: [String] = []

    init() {}

    /// The next state. Same inputs as `GroupVoiceSpeakerPick.next`. `me` is
    /// never listed: you know when you talk. Anyone in the room may be named
    /// (a name loads nothing from a stranger's host); `showsFace` only
    /// decides whose picture may be drawn, in `faces`.
    func next(speaking: [String], inRoom: Set<String>, me: String,
              showsFace: (String) -> Bool, now: Date) -> GroupVoiceTalkers {
        var out = self
        out.pick = pick.next(speaking: speaking, inRoom: inRoom, me: me, showsFace: showsFace, now: now)
        let self64 = me.lowercased()
        let room = Set(inRoom.map { $0.lowercased() })
        for pk in speaking.map({ $0.lowercased() }) where pk != self64 && room.contains(pk) {
            out.lastHeard[pk] = now
            if !out.order.contains(pk) { out.order.append(pk) }
        }
        // Left the room, or quiet longer than the hold: off the list.
        out.lastHeard = out.lastHeard.filter { pk, at in
            room.contains(pk) && now.timeIntervalSince(at) < GroupVoiceSpeakerPick.hold
        }
        out.order.removeAll { out.lastHeard[$0] == nil }
        return out
    }

    /// Who is named, lead first (the pick's face), then by who started first.
    var talkers: [String] {
        guard let lead = pick.shown else { return order }
        return [lead] + order.filter { $0 != lead }
    }

    /// The faces the bar draws, at most `maxFaces`: talkers whose picture may
    /// be shown. Someone outside your web is named in the line but gets no
    /// face of their own (the room grid shows them the group picture).
    func faces(showsFace: (String) -> Bool) -> [String] {
        Array(talkers.filter(showsFace).prefix(Self.maxFaces))
    }

    /// When `next` could change its answer with nothing else changing, or nil.
    var deadline: Date? {
        let expiries = lastHeard.values.map { $0.addingTimeInterval(GroupVoiceSpeakerPick.hold) }
        return ([pick.deadline].compactMap { $0 } + expiries).min()
    }

    /// The bar's line for these talkers, or nil when nobody (but maybe you) talks.
    /// `name` turns a pubkey into the name to show. `short` (the narrow bar):
    /// three or more read "Alice and 2 others are talking".
    func line(name: (String) -> String, short: Bool = false) -> String? {
        let names = talkers.map(name)
        if short && names.count >= 3 { return "\(names[0]) and \(names.count - 1) others are talking" }
        switch names.count {
        case 0: return nil
        case 1: return "\(names[0]) is talking"
        case 2: return "\(names[0]) and \(names[1]) are talking"
        case 3: return "\(names[0]), \(names[1]) and \(names[2]) are talking"
        default:
            let rest = names.count - 2
            return "\(names[0]), \(names[1]) and \(rest) others are talking"
        }
    }
}
