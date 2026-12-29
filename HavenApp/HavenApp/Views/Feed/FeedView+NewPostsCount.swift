import SwiftUI

extension FeedView {
    /// The New Posts pill's number: what a tap adds to the feed and view
    /// showing now (`NewPostsCount`). Worked out as the feed draws, so
    /// another layout, By person or an opened person counts at once.
    var newPostsCount: Int {
        let waiting = feedService.waitingPosts
        guard !waiting.isEmpty else { return 0 }
        return NewPostsCount.count(waiting, in: newPostsView)
    }

    private var newPostsView: NewPostsCount.View {
        guard showsByPerson else {
            return isThreadedModeActive ? .threaded(cards: rowStore.cardIds) : .flat
        }
        let open = byPersonOpen
        return .byPerson(open: open, follows: Set(feedService.followedPubkeys),
                         me: configService.activeAccountHexPubkey,
                         cards: open.map(personCardIds) ?? [])
    }

    /// The cards on `pubkey`'s page: Following's own that hold a post of
    /// theirs the feed has (`ByPersonThreads`).
    private func personCardIds(_ pubkey: String) -> Set<String> {
        guard isThreadedModeActive else { return [] }
        return NewPostsCount.cardIds(feedThreads.filter { thread in
            thread.entries.contains {
                ByPersonFeed.owner(of: $0.note) == pubkey && feedService.noteIndex[$0.note.id] != nil
            }
        })
    }
}
