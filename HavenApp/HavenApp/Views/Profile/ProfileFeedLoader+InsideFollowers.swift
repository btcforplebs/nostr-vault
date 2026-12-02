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

    /// Followers inside your web known now (`WebGate.isInside`, the one
    /// gate the Vault and lists use): the number shown while Follower
    /// Counts from Vertex is off (Logen 8bc5402e).
    var insideFollowers: Set<String> {
        let gate = feedService.feedGate
        return listedFollowers.filter { WebGate.isInside($0, in: gate) }
    }

    /// "103", "40+" or "—": "N in web of trust". Someone else's count shows
    /// "+" until their follower list has been read to the end; your own
    /// comes whole from your relay's ledger, the relays' sample with "+"
    /// while it is still opening.
    var webOfTrustText: String {
        if usesOwnLedger, let ownInsideCount { return ProfileFormat.shortInt(ownInsideCount) }
        let count = insideFollowers.count
        if count == 0 && listedFollowers.isEmpty { return "—" }
        return ProfileFormat.shortInt(count) + (followersExhausted && !usesOwnLedger ? "" : "+")
    }

    /// Your own ledger, less followers outside your web. Runs off main.
    static func insideLedgerCount(owner: String, gate: WebGate.Web) async -> Int? {
        await Task.detached(priority: .userInitiated) {
            FollowerSnapshot.load(owner: owner)?.current.filter { WebGate.isInside($0.pubkey, in: gate) }.count
        }.value
    }

    /// Your own ledger, less spam: the rows your Followers list shows. Runs
    /// off main.
    static func ledgerCount(owner: String) async -> Int? {
        await Task.detached(priority: .userInitiated) {
            FollowerSnapshot.load(owner: owner)?.current.filter { !$0.isSpam }.count
        }.value
    }
}
