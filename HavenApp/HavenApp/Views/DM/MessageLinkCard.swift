import SwiftUI

/// The card under a message for each post it links to. Drawing it asks no
/// relay (MessageLinkLoader); a tap loads the post, and a tap on a loaded one
/// opens its screen; a song or podcast episode plays, and one that isn't here yet
/// loads and then plays. A post by someone you blocked, or one your mute list
/// hides, shows nothing of itself and doesn't open. A group link opens the group's preview, as before.
/// Android and web twins: the same card, words and steps.
struct MessageLinkCard: View {
    let ref: MessageLinks.Ref
    /// Names already known (`MessageMentions.known`).
    let names: [String: String]

    @ObservedObject private var entry: MessageLinkLoader.Entry
    @State private var opened: MessageLinkPost?
    @State private var blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
    @State private var mutes = MuteListStore.shared.active
    @State private var playing = false
    @State private var playWhenHere = PlayWhenHere()

    init(ref: MessageLinks.Ref, names: [String: String]) {
        self.ref = ref
        self.names = names
        _entry = ObservedObject(wrappedValue: MessageLinkLoader.shared.entry(for: ref))
    }

    private var hidden: String? {
        MessageLinkHide.words(ref: ref, post: entry.post, blocked: blocked, mutes: mutes) { mutes.hides($0.note) }
    }

    private var show: String? { entry.author.flatMap { names[$0] ?? NostrService.shared.profiles[$0]?.bestName } }

    /// The player's id for this post's song or episode, once it is here.
    private var playerID: String? {
        guard let post = entry.post else { return nil }
        return NostrSongQuoteCard.track(of: post.note).map(PlayerTrack.nostrID) ?? post.episode(show: nil)?.playerID
    }

    private var hasPlayButton: Bool {
        if entry.state == .deleted { return false }
        return entry.post == nil ? MessageLinks.plays(label: ref.label) : playerID != nil
    }

    private func reloadHides() {
        blocked = ConfigService.shared.activeAccountBlockedHexPubkeys
        mutes = MuteListStore.shared.active
    }

    private var group: GroupLink? {
        guard ref.kind == 39000 else { return nil }
        return GroupLink.parse(urlString: "nostr:" + ref.bech32, allowLoopbackWS: GroupService.allowLoopback)
    }

    private var groupName: String? {
        guard let group else { return nil }
        let name = GroupService.shared.displayName(group.ref)
        return name == group.ref.groupId ? nil : name
    }

    private var author: String? {
        guard ref.kind != 39000, let key = entry.author else { return nil }
        return names[key] ?? NostrService.shared.profiles[key]?.bestName
    }

    /// From the picture cache in memory; never loaded for the card.
    private var cover: Image? {
        guard case .filled(let post) = entry.state, let url = post.cover else { return nil }
        return MediaCacheService.shared.cachedImage(for: url).map { Image(platformImage: $0) }
    }

    var body: some View {
        let hidden = hidden
        // The link's own label when hidden: the post's kind is the post's.
        MessageLinkCardFace(label: hidden == nil ? entry.label : ref.label, author: author, state: entry.state,
                            hidden: hidden, knownTitle: groupName, names: names, cover: cover,
                            playing: hasPlayButton ? playing : nil,
                            onAskAuthor: entry.canAskAuthor ? askAuthor : nil,
                            clean: { CleanMode.shown($0) }, tint: .accentText,
                            font: { .appSystem(size: $0, weight: $1) })
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.platformTertiaryGroupedBackground))
            .contentShape(RoundedRectangle(cornerRadius: 12))
            .onTapGesture(perform: tap)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
            .accessibilityAddTraits(hidden == nil ? .isButton : [])
            .accessibilityAction(.default, tap)
            .accessibilityActions {
                if hidden == nil, entry.canAskAuthor { Button("Look on the author's relays", action: askAuthor) }
            }
            .onAppear {
                reloadHides()
                if group == nil, self.hidden == nil { MessageLinkLoader.shared.drawn(entry) }
            }
            .onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("BlockedAccountsUpdated"))) { _ in
                reloadHides()
            }
            .followsPlayer(id: playerID, $playing)
            .onChange(of: entry.state) { playIfWanted() }
            .onDisappear { playWhenHere.leave() }
            .sheet(item: $opened) { MessageLinkScreen(post: $0) }
    }

    private var spoken: String {
        if let hidden { return ref.label + ", " + hidden }
        let words = MessageLinkCardFace.words(entry.state, names: names)
        return CleanMode.shown([entry.label, author, groupName ?? words.title, words.detail].compactMap { $0 }.joined(separator: ", "))
    }

    private func askAuthor() {
        playWhenHere.tapped(plays: MessageLinks.plays(label: ref.label))
        MessageLinkLoader.shared.lookOnAuthorRelays(entry)
        // Nobody to ask: it never went to loading.
        playIfWanted()
    }

    private func playIfWanted() {
        guard playWhenHere.isWaiting else { return }
        if let post = playWhenHere.settle(entry.state, hidden: hidden != nil) { play(post) }
    }

    /// Plays, pauses or resumes a song or episode; false for any other post.
    @discardableResult
    private func play(_ post: MessageLinkPost) -> Bool {
        if let song = NostrSongQuoteCard.track(of: post.note) {
            let player = MusicPlayerService.shared
            guard player.current?.id != PlayerTrack.nostrID(song) else { player.togglePlayPause(); return true }
            NostrSongZapTags.remember([song])
            let artist = song.artist ?? NostrService.shared.profiles[song.pubkey]?.bestName ?? "Nostr"
            player.play(tracks: [PlayerTrack(song, artistName: artist)], startAt: 0)
            return true
        }
        guard let episode = post.episode(show: show) else { return false }
        PodcastPlayback.toggle(episode)
        return true
    }

    private func tap() {
        guard hidden == nil else { return }
        if let group { return GroupPreviewInbox.shared.open(group) }
        guard case .filled(let post) = entry.state else {
            playWhenHere.tapped(plays: MessageLinks.plays(label: ref.label))
            MessageLinkLoader.shared.load(entry)
            return playIfWanted()
        }
        if !play(post) { opened = post }
    }
}
