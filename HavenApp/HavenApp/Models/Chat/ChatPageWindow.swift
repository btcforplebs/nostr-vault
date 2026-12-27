import Foundation

/// Which messages of a chat are drawn: the newest page when it opens, and one
/// page more each time the reader gets to the top. The same for private chats
/// and groups. Web and Android follow the same rules
/// (PLANS/NV_MESSAGES_FIX_ROUND_2026_12_27.md).
///
/// It remembers the oldest message drawn, not a number, so a message coming in
/// at the bottom never takes one away at the top.
struct ChatPageWindow: Equatable {
    static let page = 50
    /// Back at the end with more than this drawn, the chat goes back to one page.
    static let most = 3 * page

    /// The oldest message drawn; nil while everything fits in one page.
    private(set) var first: String?
    private var drawn = 0

    /// Where the drawn part of `items` (oldest first) starts.
    func start<T: Identifiable>(in items: [T]) -> Int where T.ID == String {
        if let first, let at = items.firstIndex(where: { $0.id == first }) { return at }
        // Nothing drawn yet, or the oldest one drawn was deleted.
        return max(0, items.count - max(Self.page, drawn - 1))
    }

    /// Call it after `items` changed. `atEnd`: the reader is at the bottom.
    mutating func settle<T: Identifiable>(_ items: [T], atEnd: Bool) where T.ID == String {
        var at = start(in: items)
        if atEnd, items.count - at > Self.most { at = items.count - Self.page }
        begin(at, in: items)
    }

    /// One page more at the top; false when all of `items` is drawn.
    mutating func older<T: Identifiable>(in items: [T]) -> Bool where T.ID == String {
        let at = start(in: items)
        guard at > 0 else { return false }
        begin(max(0, at - Self.page), in: items)
        return true
    }

    /// Draws `id` too, with a few before it, for a quote or a search result.
    /// False when it isn't in `items`.
    mutating func reach<T: Identifiable>(_ id: String, in items: [T]) -> Bool where T.ID == String {
        guard let place = items.firstIndex(where: { $0.id == id }) else { return false }
        begin(min(start(in: items), max(0, place - Self.page / 2)), in: items)
        return true
    }

    private mutating func begin<T: Identifiable>(_ at: Int, in items: [T]) where T.ID == String {
        // Under a page, all of it is drawn: older ones still coming in join it.
        guard items.count > Self.page else { first = nil; drawn = 0; return }
        first = items[at].id
        drawn = items.count - at
    }
}

/// What there is above the oldest message a chat has on this device.
enum ChatOlder: Equatable {
    /// Every relay answered, back to the first message.
    case nothing
    /// Not asked yet.
    case ask
    case loading
    /// A relay stayed silent or refused: it can be asked again.
    case retry
}
