import Foundation

/// The active account's podcast subscriptions (Audio plan B6): one NIP-51
/// kind 10054. Private by default: the shows sit NIP-44-encrypted to the
/// account's own key in `content`, so only its devices can read them, and the
/// list syncs through the vault and the account's own relays like the other
/// lists. "Share my shows" (off by default, Logen 2026-12-01, call C) moves
/// them into public `url` / `p` tags other apps and B5's discovery read.
///
/// Every write goes through `NostrService.publishMergedList`, built on the
/// newest list the account's relays agree on, so a show added on another
/// device stays. A write never goes out when the private part of that list
/// can't be decrypted here: it would replace shows it couldn't see.
/// Android twin: `service/podcast/PodcastSubscriptionStore.kt`.
@MainActor
final class PodcastSubscriptionStore: ObservableObject {
    static let shared = PodcastSubscriptionStore()

    /// The opened list; empty until read.
    @Published private(set) var list = PodcastSubscriptionList()
    /// "Share my shows" as it stands for the list held.
    @Published private(set) var isShared = false
    @Published private(set) var isSaving = false
    /// The private part of the list held couldn't be opened here (no key,
    /// signer away): shows the user that some are missing, and blocks writes.
    @Published private(set) var privatePartUnreadable = false
    @Published private(set) var author = ""

    private var event: NostrEvent?
    private var loadedAt = Date.distantPast
    private var inFlight: Task<Void, Never>?

    private init() {}

    private var config: HavenConfig { ConfigService.shared.config }
    private var activeNpub: String { config.activeAccountNpub.isEmpty ? config.ownerNpub : config.activeAccountNpub }

    var canEdit: Bool { ConfigService.shared.activeAccountCanSign && !privatePartUnreadable }

    func contains(_ item: PodcastSubscription) -> Bool { list.contains(item) }

    // MARK: - Share choice when the list is empty

    private static func shareKey(_ hex: String) -> String { "podcastShareShows.\(hex)" }

    private func shareWhenEmpty(_ hex: String) -> Bool {
        UserDefaults.standard.bool(forKey: Self.shareKey(hex))
    }

    // MARK: - Reading

    /// The vault first, then the account's own relays and a few read relays.
    private func sources(for hex: String) -> [String] {
        let urls = [config.nostrURL] + NostrService.ownListRelays(for: hex) + Array(config.readRelays.prefix(3))
        var seen = Set<String>()
        return urls.filter { seen.insert($0).inserted }
    }

    /// Reads the newest list when it's older than five minutes or the
    /// account changed (`force` always).
    func refresh(force: Bool = false) async {
        let hex = ConfigService.shared.activeAccountHexPubkey
        guard !hex.isEmpty else { reset(""); return }
        if !force, hex == author, Date().timeIntervalSince(loadedAt) < 300 { return }
        if let inFlight, hex == author { await inFlight.value; if !force { return } }
        if hex != author { reset(hex) }
        let task = Task { await read(hex) }
        inFlight = task
        await task.value
        if inFlight == task { inFlight = nil }
    }

    private func reset(_ hex: String) {
        author = hex
        event = nil
        list = PodcastSubscriptionList()
        privatePartUnreadable = false
        isShared = hex.isEmpty ? false : shareWhenEmpty(hex)
    }

    private func read(_ hex: String) async {
        let found = await NostrService.shared.fetchEvents(
            filter: ["kinds": [PodcastSubscriptionList.kind], "authors": [hex], "limit": 5],
            from: sources(for: hex), includeLoopback: true)
        guard author == hex else { return }
        let newest = found.filter { $0.pubkey == hex && $0.kind == PodcastSubscriptionList.kind }
            .max { $0.created_at != $1.created_at ? $0.created_at < $1.created_at : $0.id > $1.id }
        loadedAt = Date()
        guard let newest, newest.created_at >= (event?.created_at ?? 0), newest.id != event?.id else { return }
        await open(newest)
    }

    private func open(_ newest: NostrEvent) async {
        let privateTags = await Self.privateTags(of: newest)
        guard author == newest.pubkey else { return }
        event = newest
        privatePartUnreadable = privateTags == nil
        list = PodcastSubscriptionList.read(tags: newest.tags, privateTags: privateTags)
        isShared = list.isShared(whenEmpty: shareWhenEmpty(newest.pubkey))
    }

    /// The private part as tags: [] when there is none, nil when it can't be
    /// decrypted or isn't a tag array.
    private static func privateTags(of event: NostrEvent) async -> [[String]]? {
        guard !event.content.isEmpty else { return [] }
        let nip04 = event.content.contains("?iv=")
        guard let plain = try? await MuteListStore.decryptToSelf(event.content, me: event.pubkey, nip04: nip04)
        else { return nil }
        return PodcastSubscriptionList.privateTags(plaintext: plain)
    }

    // MARK: - Writing

    func subscribe(_ item: PodcastSubscription) { apply(.add(item)) }
    func unsubscribe(_ item: PodcastSubscription) { apply(.remove(item)) }

    func setShared(_ on: Bool) {
        let hex = ConfigService.shared.activeAccountHexPubkey
        guard !hex.isEmpty else { return }
        UserDefaults.standard.set(on, forKey: Self.shareKey(hex))
        if list.isEmpty { isShared = on; return }
        apply(.share(on))
    }

    private enum Failure { case unreadable, encrypt }

    private func apply(_ change: PodcastSubscriptionList.Change) {
        guard ConfigService.shared.activeAccountCanSign, !isSaving else { return }
        let hex = ConfigService.shared.activeAccountHexPubkey
        let npub = activeNpub
        guard !hex.isEmpty, hex == author else { return }
        let shareWhenEmpty = shareWhenEmpty(hex)
        isSaving = true
        Task {
            var failure: Failure?
            var noChange = false
            let published = await NostrService.shared.publishMergedList(
                kind: PodcastSubscriptionList.kind, author: hex, signAsNpub: npub, skipIfUnchanged: true
            ) { base in
                let tags = base?.tags ?? [], content = base?.content ?? ""
                let unchanged = (tags, content)
                let basePrivate: [[String]]?
                if let base { basePrivate = await Self.privateTags(of: base) } else { basePrivate = [] }
                guard let basePrivate else { failure = .unreadable; return unchanged }
                let edit = PodcastSubscriptionList.edit(tags: tags, privateTags: basePrivate,
                                                        change: change, shareWhenEmpty: shareWhenEmpty)
                noChange = edit.keepContent && edit.list.publicTags == tags
                if edit.keepContent { return (edit.list.publicTags, content) }
                guard let plain = edit.list.privatePlaintext else { return (edit.list.publicTags, "") }
                guard let sealed = try? await MuteListStore.encryptToSelf(plain, me: hex, nip04: false),
                      !sealed.isEmpty else { failure = .encrypt; return unchanged }
                return (edit.list.publicTags, sealed)
            }
            isSaving = false
            if let failure {
                let message = failure == .unreadable
                    ? "Shows not saved: your private list couldn't be opened on this device"
                    : "Shows not saved: couldn't encrypt your list"
                ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill", message: message, tone: .error)
                return
            }
            guard let published else {
                // Nil with nothing to change is removing from no list.
                if !noChange {
                    ActionToastManager.shared.show(icon: "exclamationmark.triangle.fill",
                                                   message: "Shows not saved: your relays didn't answer", tone: .error)
                }
                return
            }
            guard published.pubkey == hex, author == hex else { return }
            loadedAt = Date()
            if published.id != event?.id { await open(published) }
            Self.toast(for: change)
        }
    }

    private static func toast(for change: PodcastSubscriptionList.Change) {
        switch change {
        case .add: ActionToastManager.shared.show(icon: "checkmark.circle.fill", message: "Subscribed")
        case .remove: ActionToastManager.shared.show(icon: "minus.circle", message: "Unsubscribed")
        case .share(let on):
            ActionToastManager.shared.show(icon: on ? "person.2.fill" : "lock.fill",
                                           message: on ? "Your shows are public" : "Your shows are private")
        }
    }
}
