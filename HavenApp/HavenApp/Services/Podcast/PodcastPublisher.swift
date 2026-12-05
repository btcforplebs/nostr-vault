import Foundation

/// Signs and sends what `PodcastEventBuilder` and `MusicTrackBuilder` make
/// (F4 design §1b-§1d). Show events are signed by the show key through
/// `ShowSigner` (which refuses 0/54/10154 until the key has a safe copy,
/// Tron M2); the owner's lists and songs by the owner. Everything goes to
/// this device's Vault and the owner's write relays, the same path a note
/// takes. Android twin `service/podcast/PodcastPublisher.kt`.
@MainActor
enum PodcastPublisher {
    enum PublishError: Error, Equatable {
        case show(ShowSigner.SignError)
        case owner
        /// The owner's current list couldn't be read, so it wasn't rewritten.
        case listUnread
    }

    /// A new or edited show: its 10154, kind 0, 10002 and 10063, then the
    /// owner's 10064 and 10164 with the show added to what's already there.
    @discardableResult
    static func publishShow(_ show: PodcastEventBuilder.Show, showKey: String, servers: [String],
                            nostr: NostrService = .shared) async throws -> [NostrEvent] {
        let owner = show.owner.lowercased()
        // Read the owner's list first: nothing goes out if it can't be read.
        let current = try await currentOwnerList(owner, nostr: nostr)
        let writeRelays = ConfigService.shared.config.writeRelays
        let templates = [PodcastEventBuilder.show(show), PodcastEventBuilder.profile(show),
                         PodcastEventBuilder.relayList(writeRelays: writeRelays),
                         PodcastEventBuilder.serverList(servers)]
        var sent: [NostrEvent] = []
        for t in templates {
            sent.append(try signAsShow(t, show: showKey, owner: owner))
        }
        for e in sent { send(e, nostr: nostr) }

        let shows = PodcastEventBuilder.adding(showKey, to: current)
        sent += try await publishOwnerLists(shows: shows, nostr: nostr)
        return sent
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
    static func publishEpisode(_ episode: PodcastEventBuilder.Episode, showKey: String, owner: String,
                               nostr: NostrService = .shared) throws -> NostrEvent {
        let e = try signAsShow(PodcastEventBuilder.episode(episode), show: showKey, owner: owner)
        send(e, nostr: nostr)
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

    /// The owner's authored-podcasts list, written under 10064 and 10164.
    static func publishOwnerLists(shows: [String], nostr: NostrService = .shared) async throws -> [NostrEvent] {
        var out: [NostrEvent] = []
        for t in PodcastEventBuilder.ownerLists(shows: shows) {
            do {
                out.append(try await ModePostPublisher.publish(kind: t.kind, content: t.content, tags: t.tags,
                                                               nostrService: nostr))
            } catch { throw PublishError.owner }
        }
        return out
    }

    private static func signAsShow(_ t: AudioEventTemplate, show: String, owner: String) throws -> NostrEvent {
        do {
            return try ShowSigner.sign(kind: t.kind, content: t.content, tags: t.tags, show: show, owner: owner)
        } catch let e as ShowSigner.SignError {
            throw PublishError.show(e)
        }
    }

    private static func send(_ event: NostrEvent, nostr: NostrService) {
        nostr.postEvent(event, directBroadcast: false)
        nostr.broadcastRawEvent([
            "id": event.id, "pubkey": event.pubkey, "created_at": event.created_at, "kind": event.kind,
            "tags": event.tags, "content": event.content, "sig": event.sig,
        ])
    }
}
