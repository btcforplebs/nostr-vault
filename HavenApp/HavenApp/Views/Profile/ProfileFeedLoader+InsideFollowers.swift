import Foundation

/// The profile's Following and Followers numbers (Logen 2026-12-02): one
/// each, from Vertex when it answers, which the header shows and the list
/// repeats.
///
/// - Your own: your relay's ledger, less spam, is what the list shows.
/// - Anyone else: the follower lists loaded so far, plus your follows that
///   follow them (the relay's links file, no fetch needed).
extension ProfileFeedLoader {
    /// Your follows that follow this profile, from the links file.
    var followsWhoFollow: Set<String> {
        feedService.trustedWebMemo.followers(of: pubkey, among: Set(feedService.followedPubkeys))
    }

    /// The people the Followers list holds for someone else's profile.
    var listedFollowers: Set<String> {
        followerPubkeys.union(followerSeenAt.keys).union(followsWhoFollow)
    }

    /// How many rows the Followers list holds.
    var listedFollowersCount: Int {
        usesOwnLedger ? (ownLedgerCount ?? 0) : listedFollowers.count
    }

    /// The one Followers number. Nil while nothing is known.
    var followersTotal: FollowerTotal? {
        FollowerTotal.pick(vertex: vertexFollowerCount, relayCount: relayFollowerCount,
                           ledger: usesOwnLedger ? ownLedgerCount : nil,
                           streamed: followersCount, listed: listedFollowersCount)
    }

    /// "1.3k", "900+" or "—": the header's and the list's Followers text.
    var followersText: String { followersTotal?.text ?? "—" }

    /// The one Following number: Vertex's `follows` when it answers, else
    /// the contact list's length.
    var followingTotal: FollowerTotal? {
        FollowerTotal.following(vertex: vertexFollowsCount, listed: followingCountShown)
    }

    /// "123" or "—": the header's and the list's Following text.
    var followingText: String { followingTotal?.text ?? "—" }

    /// Your own ledger, less spam: the rows your Followers list shows. Runs
    /// off main.
    static func ledgerCount(owner: String) async -> Int? {
        await Task.detached(priority: .userInitiated) {
            FollowerSnapshot.load(owner: owner)?.current.filter { !$0.isSpam }.count
        }.value
    }
}
