import Combine
import Foundation

/// Reads and writes comments and likes for one Audio item (plan B7). The
/// rules (what counts, who passes) live in `AudioComments`; this type only
/// asks relays, re-judges when the web changes, and publishes.
///
/// Relays, following the feed's rule (no relay the owner did not pick or the
/// author did not list): the owner's read relays, plus a song author's own
/// NIP-65 write relays.
///
/// Writing a comment or like signs with the open account, as every other
/// like and reply in the app does. Android twin: `service/audio/AudioCommentsLoader.kt`.
@MainActor
final class AudioCommentsLoader: ObservableObject {
    let target: AudioCommentTarget

    @Published private(set) var tally = AudioCommentTally()
    @Published private(set) var isLoading = false
    @Published private(set) var isPosting = false
    /// Set by your own like until the relays echo it back.
    @Published private(set) var likedLocally = false
    @Published var postError: String?

    private var events: [PodcastDiscoveryEvent] = []
    private var webWatch: AnyCancellable?

    init(target: AudioCommentTarget) {
        self.target = target
    }

    var me: String { ConfigService.shared.activeAccountHexPubkey.lowercased() }
    var liked: Bool { likedLocally || tally.likers.contains(me) }
    /// Your own like counts as soon as you tap.
    var likeCount: Int { tally.likers.count + (likedLocally && !tally.likers.contains(me) ? 1 : 0) }

    func load() async {
        if webWatch == nil {
            webWatch = TrustPathService.webChanged
                .receive(on: DispatchQueue.main)
                .sink { [weak self] in self?.rebuild() }
        }
        isLoading = true
        var relays = ConfigService.shared.config.readRelays
        if let author = target.author {
            FeedService.shared.requestRelayLists(for: [author])
            relays += NostrService.shared.outboxRelays[author] ?? []
        }
        let unique = Array(Set(relays))
        let nostr = NostrService.shared
        var fetched: [NostrEvent] = []
        await withTaskGroup(of: [NostrEvent].self) { group in
            for filter in target.filters() {
                group.addTask { await nostr.fetchEvents(filter: filter, from: unique) }
            }
            for await batch in group { fetched += batch }
        }
        events = Self.merge(events, fetched.map(Self.discoveryEvent))
        rebuild()
        isLoading = false
        let people = Set(tally.comments.map(\.pubkey) + tally.replies.values.flatMap { $0.map(\.pubkey) })
        let missing = people.filter { nostr.profiles[$0] == nil }
        if !missing.isEmpty { nostr.fetchMissingProfiles(for: Array(missing)) }
    }

    private func rebuild() {
        tally = AudioComments.tally(events, for: target, in: FeedService.shared.feedGate)
    }

    // MARK: Publishing

    func like() {
        guard !liked, !isPosting else { return }
        likedLocally = true
        let tags = target.likeTags(relayHint: ConfigService.shared.config.replyRelayHint)
        let isSong = target.likeKind == AudioCommentTarget.reactionKind
        let emoji = ConfigService.shared.config.defaultReactionEmoji
        Task {
            let pow = PowPreferences.snapshot()
            let difficulty = pow.reactionEnabled ? pow.reactionDifficulty : 0
            let nostr = NostrService.shared
            // Literal kinds: a like is never anything but a reaction.
            let signed = isSong
                ? await nostr.mineAndSignEventAsync(kind: 7, content: emoji, tags: tags, difficulty: difficulty)
                : await nostr.mineAndSignEventAsync(kind: 17, content: emoji, tags: tags, difficulty: difficulty)
            guard let signed else {
                likedLocally = false
                return
            }
            NostrService.shared.postEvent(signed)
            events = Self.merge(events, [Self.discoveryEvent(signed)])
            rebuild()
        }
    }

    /// Posts `text` on the item, or as a reply to `parent`. True once signed
    /// and sent, so the view can clear the box.
    func comment(_ text: String, replyingTo parent: AudioComment? = nil) async -> Bool {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty, !isPosting else { return false }
        isPosting = true
        defer { isPosting = false }
        let tags = target.commentTags(replyingTo: parent, relayHint: ConfigService.shared.config.replyRelayHint)
        let pow = PowPreferences.snapshot()
        let difficulty = pow.noteEnabled ? pow.noteDifficulty : 0
        guard let signed = await NostrService.shared.mineAndSignEventAsync(
            kind: 1111, content: body, tags: tags, difficulty: difficulty) else {
            postError = "Couldn't sign the comment."
            return false
        }
        NostrService.shared.postEvent(signed)
        events = Self.merge(events, [Self.discoveryEvent(signed)])
        rebuild()
        return true
    }

    // MARK: Helpers

    private static func discoveryEvent(_ e: NostrEvent) -> PodcastDiscoveryEvent {
        PodcastDiscoveryEvent(id: e.id, pubkey: e.pubkey, createdAt: e.created_at,
                              kind: e.kind, tags: e.tags, content: e.content)
    }

    private static func merge(_ old: [PodcastDiscoveryEvent], _ new: [PodcastDiscoveryEvent]) -> [PodcastDiscoveryEvent] {
        var seen = Set(old.map(\.id))
        return old + new.filter { seen.insert($0.id).inserted }
    }
}
