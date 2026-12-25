import Foundation

/// The rules behind the publish screens (F4 design §5 P2-A), pure so tests
/// pin them and the Android screens (`ui/screens/podcasts/publish/`) copy
/// the same cases and words.
enum ShowPublishFlow {
    // MARK: - New show steps

    /// New show: details, then a safe copy of the new key (Tron M2: the
    /// signer refuses 10154/54/0 until there is one), then publish.
    enum Step: Equatable {
        case details
        case keepCopy
        case publishing
        case done
    }

    /// Where a new show goes after "Create": straight to publishing when
    /// the key already has a safe copy, else to the copy step.
    static func afterCreate(isSafe: Bool) -> Step { isSafe ? .publishing : .keepCopy }

    // MARK: - Who signs (Logen 9f8514ac)

    /// "Publish as me" (the default): the account itself is the show (F4
    /// allows it), so 10154 and 54 are signed by the owner's own signer,
    /// local or bunker. No show key is made or backed up, and there is no
    /// copy step or theft alarm. "Separate show key" is the other choice.
    enum Signer: Equatable {
        case asMe
        case ownKey
    }

    /// Whether the account already has its own 10154, so an "as me" show.
    /// 10154 is replaceable: one per account, and a second would replace it.
    enum AsMeSlot: Equatable {
        case free
        case taken
        /// Too few relays answered: treated as taken so nothing gets replaced.
        case unknown
    }

    /// `found`: any relay sent one, even when too few answered to edit it.
    /// Free only on the rule every list goes by (`ListMerge.editBase`): one
    /// relay without the show may just not hold it, and publishing then
    /// replaced the show that another one had.
    static func asMeSlot<Event>(_ base: ListMerge.EditBase<Event>, found: Bool) -> AsMeSlot {
        if found { return .taken }
        switch base {
        case .list: return .taken
        case .none: return .free
        case .unknown, .noRelayList: return .unknown
        }
    }

    /// The account's list of shows as it is now, to build the next one on.
    struct OwnerList: Equatable {
        let shows: [String]
        /// When the newest copy was signed (nil: there is none); the next one is dated after it.
        let newestAt: Int64?
    }

    /// The list from what the relays said about each of its kinds (10064 and
    /// 10164). Both are written again, so both have to be known: nil when
    /// either isn't, and then nothing is written.
    static func ownerList(_ bases: [ListMerge.EditBase<PodcastDiscoveryEvent>], owner: String) -> OwnerList? {
        var claims = PodcastHostClaims()
        var newestAt: Int64?
        for base in bases {
            switch base {
            case .list(let event):
                claims.ingest(event)
                newestAt = max(newestAt ?? event.createdAt, event.createdAt)
            case .none: break
            case .unknown, .noRelayList: return nil
            }
        }
        return OwnerList(shows: (claims.shows(host: owner) ?? []).sorted(), newestAt: newestAt)
    }

    /// The account has no relay list of its own, so its lists can't be checked anywhere.
    static func lacksRelayList<Event>(_ bases: [ListMerge.EditBase<Event>]) -> Bool {
        bases.contains { if case .noRelayList = $0 { return true } else { return false } }
    }

    /// The choice a new show starts on: "as me" unless that slot is used.
    static func defaultSigner(_ slot: AsMeSlot) -> Signer { slot == .free ? .asMe : .ownKey }

    /// Why "Publish as me" is greyed out, or nil when it can be picked.
    static func asMeBlocked(_ slot: AsMeSlot) -> String? {
        switch slot {
        case .free: return nil
        case .taken: return "Your account already is a show. Edit that one, or give this show its own key."
        case .unknown: return "Couldn't check your relays for a show on your account, so this needs its own key."
        }
    }

    /// The show is the account itself.
    static func isAsMe(show: String, owner: String) -> Bool {
        !owner.isEmpty && show.lowercased() == owner.lowercased()
    }

    /// What a show publish signs as the show. "As me" sends the 10154 only:
    /// the owner's kind 0, 10002 and 10063 are theirs and never rewritten
    /// (show info lives in the 10154). A show key gets all four.
    static func showTemplates(_ show: PodcastEventBuilder.Show, signer: Signer, writeRelays: [String],
                              servers: [String]) -> [AudioEventTemplate] {
        switch signer {
        case .asMe: return [PodcastEventBuilder.show(show)]
        case .ownKey:
            return [PodcastEventBuilder.show(show), PodcastEventBuilder.profile(show),
                    PodcastEventBuilder.relayList(writeRelays: writeRelays),
                    PodcastEventBuilder.serverList(servers)]
        }
    }

    /// What an edit of a show that is out sends: its relay list and server
    /// list stay as they are, and only one it never had (`missing`) goes out.
    /// No profile goes out when it couldn't be told whether there is one.
    static func editTemplates(_ all: [AudioEventTemplate], of original: PodcastShowOriginal, missing: Set<Int>) -> [AudioEventTemplate] {
        all.filter { t in
            switch t.kind {
            case 0: return original.profileUnread != true
            case 10002, 10063: return missing.contains(t.kind)
            default: return true
            }
        }
    }

    static func signerNote(_ signer: Signer) -> String {
        switch signer {
        case .asMe:
            return "Your account is the show. Episodes go out under your name, zaps go to your lightning address, and there's no extra key to keep safe. One per account."
        case .ownKey:
            return "Your show gets its own Nostr key. You stay its host: your account lists it, so apps can check the claim."
        }
    }

    static let removeAsMeBody = """
        It comes off your list of shows, so apps stop showing it as yours. \
        Episodes already out stay on Nostr under your account; nothing is deleted.
        """

    // MARK: - Fields

    /// Why the show can't be saved yet, or nil.
    static func showProblem(title: String, image: String?, website: String?) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the show a name." }
        if let image, !image.isEmpty, !isHTTPS(image) { return "The cover must be an https link." }
        if let website, !website.isEmpty, !isHTTPS(website) { return "The website must be an https link." }
        return nil
    }

    /// Why the episode can't go out yet, or nil.
    static func episodeProblem(title: String, hasFile: Bool, uploaded: Bool) -> String? {
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Give the episode a title." }
        if !hasFile { return "Pick an audio file." }
        if !uploaded { return "Waiting for a public server to take the file." }
        return nil
    }

    /// What Publish does after a try no relay confirmed. That try may still
    /// come out, and a second episode event would not replace it.
    enum NextTry: Equatable {
        /// Nothing is out there yet: sign and send.
        case sign
        /// The same episode: send the very same signed event again.
        case resend
        /// It was changed since: take the first one back, then sign the new one.
        case replace
    }

    static func nextTry(sent: PodcastEventBuilder.Episode?, sentShow: String, now: PodcastEventBuilder.Episode,
                        show: String) -> NextTry {
        guard var sent else { return .sign }
        sent.publishedAt = now.publishedAt // the clock moved on, not the episode
        return sent == now && sentShow.lowercased() == show.lowercased() ? .resend : .replace
    }

    /// The deletion request for an episode that was sent but not wanted.
    static func takeBackTags(eventId: String) -> [[String]] {
        [["e", eventId], ["k", String(PodcastDiscoveryKind.nativeEpisode)]]
    }

    static func isHTTPS(_ s: String) -> Bool {
        guard let u = URL(string: s.trimmingCharacters(in: .whitespacesAndNewlines)) else { return false }
        return u.scheme?.lowercased() == "https" && u.host?.isEmpty == false
    }

    // MARK: - Remove show (§2c, Tron S6)

    static let removeTitle = "Remove this show?"
    static let removeBody = """
        It comes off your list of shows, so apps stop showing you as its host. \
        Nostr can't take a key back: anyone who has this show's key can still post as the show. \
        The key stays on this device and in your Vault backup; nothing is deleted.
        """

    /// The owner list with `show` taken out.
    static func removing(_ show: String, from list: [String]) -> [String] {
        let s = show.lowercased()
        return list.map { $0.lowercased() }.filter { $0 != s }
    }

    // MARK: - Theft alarm (Tron S4)

    static func theftLine(count: Int, show: String) -> String? {
        guard count > 0 else { return nil }
        let what = count == 1 ? "an event" : "\(count) events"
        return "Someone else is posting as \(show): \(what) that none of your devices signed. Your show's key may have leaked."
    }

    // MARK: - Editing keeps the guid

    /// The guid an edit keeps, or a new one for a new show.
    static func guid(existing: String?) -> String {
        if let existing, !existing.isEmpty { return existing }
        return PodcastEventBuilder.newGUID()
    }
}
