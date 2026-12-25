import Foundation

/// Signs and sends what `PodcastEventBuilder` and `MusicTrackBuilder` make
/// (F4 design §1b-§1d). Show events are signed by the show key through
/// `ShowSigner` (which refuses 0/54/10154 until the key has a safe copy,
/// Tron M2), or by the owner for an "as me" show; the owner's lists and
/// songs by the owner. Everything goes to
/// this device's Vault and the owner's write relays, the same path a note
/// takes. Android twin `service/podcast/PodcastPublisher.kt`.
@MainActor
enum PodcastPublisher {
    enum PublishError: Error, Equatable {
        case show(ShowSigner.SignError)
        case owner
        /// The owner's current list couldn't be read, so it wasn't rewritten.
        case listUnread
        /// "As me" asked for, but the account already has a 10154.
        case asMeTaken
        /// Another account was switched to before the owner's lists were out.
        case listAccountChanged
        /// No relay took one of the show's events, so the show isn't out
        /// and the owner's list wasn't touched. The draft stays.
        case notTaken
    }

    /// A new or edited show, then the owner's 10064 and 10164 with the show
    /// added to what's already there. A show key signs its 10154, kind 0,
    /// 10002 and 10063. "As me" (`showKey` is the owner) signs only the
    /// 10154 with the owner's own signer: the owner's 0, 10002 and 10063 are
    /// never touched, and a new one is refused when the account already has
    /// a 10154 (replaceable, so it would replace that show).
    @discardableResult
    static func publishShow(_ show: PodcastEventBuilder.Show, showKey: String, servers: [String], isNew: Bool = false,
                            nostr: NostrService = .shared) async throws -> [NostrEvent] {
        let owner = show.owner.lowercased()
        // Read the owner's list first: nothing goes out if it can't be read.
        let current = try await currentOwnerList(owner, nostr: nostr)
        let signer: ShowPublishFlow.Signer = ShowPublishFlow.isAsMe(show: showKey, owner: owner) ? .asMe : .ownKey
        let templates = ShowPublishFlow.showTemplates(show, signer: signer,
                                                      writeRelays: ConfigService.shared.config.showRelayListWriteRelays,
                                                      servers: servers)
        var sent: [NostrEvent] = []
        // One relay OK per show event before the show counts as out and
        // the owner's list is written (Tao, F4 follow-up 3).
        var landed: [ShowKeyRelayOK] = []
        let relays = ConfigService.shared.config.writeRelays
        switch signer {
        case .asMe:
            if isNew {
                let slot = await asMeSlot(owner, nostr: nostr)
                guard slot == .free else { throw PublishError.asMeTaken }
            }
            for t in templates {
                let ok = ShowKeyRelayOK(relays: relays)
                landed.append(ok)
                sent.append(try await signAsOwner(t, owner: owner, nostr: nostr, onRelayResult: ok.record))
            }
        case .ownKey:
            for t in templates { sent.append(try signAsShow(t, show: showKey, owner: owner)) }
            for e in sent {
                let ok = ShowKeyRelayOK(relays: relays)
                landed.append(ok)
                send(e, nostr: nostr, onRelayResult: ok.record)
            }
        }
        for ok in landed {
            guard await ok.outcome() == .accepted else { throw PublishError.notTaken }
        }
        if signer == .asMe { AsMeShowStore.mark(owner) }

        let shows = PodcastEventBuilder.adding(showKey, to: current)
        sent += try await publishOwnerLists(shows: shows, owner: owner, nostr: nostr)
        return sent
    }

    /// Whether `owner` already has a 10154 of its own ("as me" show).
    static func asMeSlot(_ owner: String, nostr: NostrService = .shared) async -> ShowPublishFlow.AsMeSlot {
        let found = await nostr.lookupNewestReplaceable(kind: PodcastDiscoveryKind.nativeShow, for: owner.lowercased(),
                                                        alsoAsk: ConfigService.shared.config.readRelays)
        let slot = ShowPublishFlow.asMeSlot(found: found.event != nil, answered: found.answered)
        if slot == .taken { AsMeShowStore.mark(owner) }
        return slot
    }

    /// The owner's newest authored-podcasts list across 10064 and 10164.
    /// Throws when no relay answered: writing a list we couldn't read would
    /// drop the shows already on it (they are replaceable).
    static func currentOwnerList(_ owner: String, nostr: NostrService = .shared) async throws -> [String] {
        let read = ConfigService.shared.config.readRelays
        var claims = PodcastHostClaims()
        var answered = 0
        for kind in PodcastDiscoveryKind.authoredPodcasts {
            let found = await nostr.lookupNewestReplaceable(kind: kind, for: owner, alsoAsk: read)
            answered += found.answered
            if let e = found.event {
                claims.ingest(PodcastDiscoveryEvent(id: e.id, pubkey: e.pubkey, createdAt: e.created_at,
                                                    kind: e.kind, tags: e.tags, content: e.content))
            }
        }
        guard answered > 0 else { throw PublishError.listUnread }
        return Array(claims.shows(host: owner) ?? []).sorted()
    }

    /// One episode (kind 54) under the show key. An edit is a new 54 with
    /// the same item guid; deleting the old one is the caller's kind 5.
    /// "As me" shows sign it with the owner's own signer.
    ///
    /// Out only once a relay took it. `attempt` keeps a try that wasn't
    /// confirmed: the next one sends that same event again, or takes it back
    /// first if the episode changed, so there is never a second one.
    static func publishEpisode(_ episode: PodcastEventBuilder.Episode, showKey: String, owner: String,
                               attempt: EpisodeAttempt, nostr: NostrService = .shared) async throws {
        let owner = owner.lowercased()
        let ok = ShowKeyRelayOK(relays: ConfigService.shared.config.writeRelays)
        switch ShowPublishFlow.nextTry(sent: attempt.sent?.episode, sentShow: attempt.sent?.show ?? "", now: episode, show: showKey) {
        case .resend:
            guard let sent = attempt.sent else { return }
            // Never another account's relays with this account's episode.
            guard ZapPayer.activeAccountHex() == sent.owner else { throw PublishError.show(.accountChanged) }
            send(sent.event, nostr: nostr, onRelayResult: ok.record)
        case .replace:
            try await takeBack(attempt, nostr: nostr)
            fallthrough
        case .sign:
            let e = try await signAndSend(PodcastEventBuilder.episode(episode), showKey: showKey, owner: owner, nostr: nostr,
                                          onRelayResult: ok.record)
            attempt.sent = .init(event: e, episode: episode, show: showKey, owner: owner)
        }
        guard await ok.outcome() == .accepted else { throw PublishError.notTaken }
    }

    /// Asks relays to delete an episode that was sent but isn't wanted (kind
    /// 5, by the same signer). Throws, and keeps `attempt`, when it couldn't
    /// be signed or no relay took it.
    static func takeBack(_ attempt: EpisodeAttempt, nostr: NostrService = .shared) async throws {
        guard let sent = attempt.sent else { return }
        let ok = ShowKeyRelayOK(relays: ConfigService.shared.config.writeRelays)
        let request = AudioEventTemplate(kind: 5, content: "", tags: ShowPublishFlow.takeBackTags(eventId: sent.event.id))
        _ = try await signAndSend(request, showKey: sent.show, owner: sent.owner, nostr: nostr, onRelayResult: ok.record)
        guard await ok.outcome() == .accepted else { throw PublishError.notTaken }
        if attempt.sent?.event.id == sent.event.id { attempt.sent = nil }
    }

    private static func signAndSend(_ t: AudioEventTemplate, showKey: String, owner: String, nostr: NostrService,
                                    onRelayResult: @escaping (String, Bool, String) -> Void) async throws -> NostrEvent {
        if ShowPublishFlow.isAsMe(show: showKey, owner: owner) {
            return try await signAsOwner(t, owner: owner, nostr: nostr, onRelayResult: onRelayResult)
        }
        let e = try signAsShow(t, show: showKey, owner: owner)
        send(e, nostr: nostr, onRelayResult: onRelayResult)
        return e
    }

    /// A song (36787) under the owner's own npub.
    static func publishSong(_ song: MusicTrackBuilder.Song, nostr: NostrService = .shared) async throws -> NostrEvent {
        let t = MusicTrackBuilder.song(song)
        do {
            return try await ModePostPublisher.publish(kind: MusicTrackBuilder.kind, content: t.content, tags: t.tags,
                                                       nostrService: nostr)
        } catch { throw PublishError.owner }
    }

    /// `owner`'s authored-podcasts list, written under 10064 and 10164. Reading
    /// it takes a while, so nothing is signed once another account is active:
    /// that would replace the other account's list with this one.
    static func publishOwnerLists(shows: [String], owner: String, nostr: NostrService = .shared) async throws -> [NostrEvent] {
        var out: [NostrEvent] = []
        for t in PodcastEventBuilder.ownerLists(shows: shows) {
            do {
                out.append(try await signAsOwner(t, owner: owner.lowercased(), nostr: nostr))
            } catch PublishError.show(.accountChanged) { throw PublishError.listAccountChanged }
        }
        return out
    }

    /// Signs and sends with the owner's own signer (local or bunker), only
    /// while `owner` is still the active account.
    private static func signAsOwner(_ t: AudioEventTemplate, owner: String, nostr: NostrService,
                                    onRelayResult: ((String, Bool, String) -> Void)? = nil) async throws -> NostrEvent {
        let lock = ModePostPublisher.lockAccount(configService: .shared)
        guard lock.hex.lowercased() == owner else { throw PublishError.show(.accountChanged) }
        do {
            return try await ModePostPublisher.publish(kind: t.kind, content: t.content, tags: t.tags,
                                                       nostrService: nostr, lockedTo: lock, onRelayResult: onRelayResult)
        } catch ModePostPublisher.PublishError.accountChanged {
            throw PublishError.show(.accountChanged)
        } catch { throw PublishError.owner }
    }

    private static func signAsShow(_ t: AudioEventTemplate, show: String, owner: String) throws -> NostrEvent {
        do {
            return try ShowSigner.sign(kind: t.kind, content: t.content, tags: t.tags, show: show, owner: owner)
        } catch let e as ShowSigner.SignError {
            throw PublishError.show(e)
        }
    }

    private static func send(_ event: NostrEvent, nostr: NostrService,
                             onRelayResult: ((String, Bool, String) -> Void)? = nil) {
        nostr.postEvent(event, directBroadcast: false)
        nostr.broadcastRawEvent([
            "id": event.id, "pubkey": event.pubkey, "created_at": event.created_at, "kind": event.kind,
            "tags": event.tags, "content": event.content, "sig": event.sig,
        ], onRelayResult: onRelayResult)
    }
}

/// The episode a form has sent, until a relay confirms it. It outlives the
/// form, so one discarded while it was going out is still taken back.
@MainActor
final class EpisodeAttempt {
    struct Sent {
        let event: NostrEvent
        let episode: PodcastEventBuilder.Episode
        let show: String
        let owner: String
    }
    var sent: Sent?
    /// A publish is running; it finishes the job if the form goes away.
    var publishing = false
    /// The form is gone and what it sent wasn't wanted.
    var discarded = false
}

/// Accounts this device knows are an "as me" show (their own 10154 was
/// published here or seen on a relay), so "Shows you publish" lists them
/// without a show key. Only a hint: the relay check decides the choice.
@MainActor
enum AsMeShowStore {
    private static func key(_ owner: String) -> String { "podcastAsMeShow.\(owner.lowercased())" }
    static func has(_ owner: String) -> Bool { !owner.isEmpty && UserDefaults.standard.bool(forKey: key(owner)) }
    static func mark(_ owner: String) { if !owner.isEmpty { UserDefaults.standard.set(true, forKey: key(owner)) } }
}
