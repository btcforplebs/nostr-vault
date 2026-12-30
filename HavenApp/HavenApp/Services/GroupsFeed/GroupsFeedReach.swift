import Foundation

/// How far back one relay's posts have been read, for the Groups feed. Counted
/// in everything a page brought, not in the posts it shows: a page of nothing
/// but group messages is a step back too, not the end. Seconds, as in events.
/// Pure, so `MediaLogicTests` compiles it. Android twin: `GroupsFeedBook.floor`.
struct GroupsFeedReach: Equatable {
    /// Nothing is missing at or after this moment. Pictures are asked for
    /// apart and can be older; Notes leaves those out, they would hide a gap.
    /// nil: nothing was read yet.
    private(set) var floor: Int?
    /// Everything the relay keeps has been read.
    private(set) var reachedEnd = false

    /// The newest moment read without a gap down to `floor`.
    private var top: Int?
    private var topBefore: Int?
    private var readsNewest = false
    private var newestOldest: Int?
    private var olderSub: String?
    private var olderOldest: Int?

    /// Where notes stop being whole; while the first page comes in, how far it got.
    var wholeFrom: Int { floor ?? newestOldest ?? .max }

    /// Before the newest page is asked for, on every connect.
    mutating func beginNewest() {
        readsNewest = true
        newestOldest = nil
        topBefore = top
    }

    /// An event of the newest page, or a new one after it. Usable or not.
    mutating func newest(at seconds: Int, now: Int) {
        // One dated ahead mustn't pass for having read up to there.
        let at = min(seconds, now)
        top = max(at, top ?? at)
        if readsNewest { newestOldest = min(at, newestOldest ?? at) }
    }

    mutating func endNewest() {
        guard readsNewest else { return }
        readsNewest = false
        guard let oldest = newestOldest else {
            (floor, reachedEnd) = (0, true)
            return
        }
        if let old = floor, let topBefore, oldest <= topBefore {
            // It reaches what was here before, so that still stands.
            floor = min(old, oldest)
        } else {
            (floor, reachedEnd) = (oldest, false)
        }
    }

    mutating func beginOlder(_ sub: String) {
        olderSub = sub
        olderOldest = nil
    }

    mutating func older(at seconds: Int, sub: String) {
        guard sub == olderSub else { return }
        olderOldest = min(seconds, olderOldest ?? seconds)
    }

    /// The page is in whole. An empty one is the end, and so is one that
    /// brought nothing from further back (a relay that ignores `until`).
    mutating func endOlder(_ sub: String) {
        guard sub == olderSub else { return }
        olderSub = nil
        guard let oldest = olderOldest, oldest < floor ?? .max else {
            reachedEnd = true
            return
        }
        floor = oldest
    }

    /// The posts saved last time were loaded: whole between these two.
    mutating func loaded(newest: Int, oldest: Int) {
        guard floor == nil else { return }
        (top, floor) = (newest, oldest)
    }

    /// The oldest post fell off a full list: read from there again.
    mutating func dropped(to seconds: Int) {
        guard let old = floor, old < seconds else { return }
        (floor, reachedEnd) = (seconds, false)
    }
}

extension GroupsFeedRules {
    /// relay29: "blocked: invalid query, must have 'h', 'e' or 'a' tag". It
    /// keeps group chats and nothing else.
    static func keepsOnlyChats(refused reason: String) -> Bool {
        reason.lowercased().contains("must have 'h'")
    }

    /// Pages read one after another, unasked.
    static let autoPages = 5

    /// Whether to read on without being asked: the page brought nothing to
    /// show, or there is too little to scroll (Media on a chatty relay, or
    /// your web hides most).
    static func readsOn(shown: Int, before: Int?, media: Bool, pages: Int) -> Bool {
        pages < autoPages && (shown == before || shown < (media ? 12 : 10))
    }
}
