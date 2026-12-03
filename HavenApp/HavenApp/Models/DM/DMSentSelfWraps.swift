import Foundation

/// The self-copy wraps this device sent: which bubble each was sent for
/// (until its echo lands and replaces that bubble), and that it is ours (so
/// its relay notification never announces your own message).
///
/// Bounded, oldest first. It used to be cleared whole at 500, which could
/// drop the entry of a send still on its way: its echo then took no bubble
/// and showed as a second copy next to the one sending (Tron, #2948 LOW).
/// Now an entry gives up its bubble once its echo lands, and at the cap the
/// oldest landed ids go first; a send still waiting goes only when every
/// other entry is newer. Android twin: data/model/dm/DMSentSelfWraps.kt.
struct DMSentSelfWraps {
    static let cap = 500

    /// Wrap id → bubble id, for copies whose echo hasn't come back yet.
    private var waiting: [String: String] = [:]
    /// Every id kept, oldest first (waiting and landed alike).
    private var order: [String] = []
    private let cap: Int

    init(cap: Int = Self.cap) { self.cap = cap }

    var count: Int { order.count }

    /// A self copy wrapped for bubble `bubble`.
    mutating func record(wrap: String, bubble: String) {
        if waiting[wrap] == nil, !order.contains(wrap) { order.append(wrap) }
        waiting[wrap] = bubble
        evict()
    }

    /// The bubble wrap `wrap` was sent for, while its echo is still due.
    func bubble(for wrap: String) -> String? { waiting[wrap] }

    /// Whether this device sent wrap `wrap` (waiting or landed).
    func contains(_ wrap: String) -> Bool { waiting[wrap] != nil || order.contains(wrap) }

    /// Its echo replaced the bubble: the id stays known as ours, the bubble link goes.
    mutating func landed(_ wrap: String) { waiting[wrap] = nil }

    private mutating func evict() {
        while order.count > cap {
            // The oldest landed id; only when none has landed, the oldest waiting one.
            let index = order.firstIndex { waiting[$0] == nil } ?? 0
            waiting[order.remove(at: index)] = nil
        }
    }
}
