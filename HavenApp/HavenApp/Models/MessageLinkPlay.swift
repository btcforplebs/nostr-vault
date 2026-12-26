import Foundation

/// The play button on a song's or podcast's card in a message.
extension MessageLinks {
    /// Whether a card has one before its post is here, by what the link says it is.
    static func plays(label: String) -> Bool { label == "Song" || label == "Podcast" }
}

/// One tap on a song that isn't on this device loads it, then plays it. Only
/// that tap: a post that comes in later by itself, or turns out hidden,
/// doesn't start playing.
struct PlayWhenHere: Equatable {
    private(set) var isWaiting = false

    mutating func tapped(plays: Bool) { isWaiting = plays }

    mutating func leave() { isWaiting = false }

    /// The post to play now. Loading keeps the wish; any other state ends it.
    mutating func settle(_ state: MessageLinkLoader.State, hidden: Bool) -> MessageLinkPost? {
        guard state != .loading else { return nil }
        defer { isWaiting = false }
        guard isWaiting, !hidden, case .filled(let post) = state else { return nil }
        return post
    }
}

extension MessageLinkPost {
    /// This podcast episode as the player takes it, so its place is kept as
    /// from the feed; nil for any other post, or one without its sound.
    func episode(show: String?) -> PodcastEpisodeRef? {
        guard [PodcastDiscoveryKind.podstrEpisode, PodcastDiscoveryKind.nativeEpisode].contains(kind) else { return nil }
        let event = PodcastDiscoveryEvent(id: id, pubkey: pubkey, createdAt: createdAt, kind: kind, tags: tags, content: content)
        return PodcastDiscoveryIndex.episode(event)
            .flatMap { PodcastEpisodeRef(nostr: $0, show: DiscoveredNostrShow(pubkey: pubkey, title: show)) }
    }
}
