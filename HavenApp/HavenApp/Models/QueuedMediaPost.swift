import Foundation

/// A composed note whose media is saved on this device but has not yet reached
/// any outside Blossom server, so it cannot be published yet.
///
/// A note that embeds a `localhost` media URL is a broken image for everyone
/// else, so the composer never publishes one. It used to *cancel the post*
/// instead — one sleeping Mac vault was enough to throw away a post whose photo
/// was already safe in the phone's own Blossom. Now the post waits here, on
/// disk, and `MediaPostQueue` sends it once an outside server accepts the blob.
///
/// Everything the composer would have put in the event is kept except the
/// parts that depend on the final media URLs: those lines of content, the
/// hashtags read from the finished content, and the `imeta` tags are rebuilt by
/// `assembled()` once every attachment has a URL — the same order and the same
/// helpers `ComposeView.postNote()` uses, so a queued post and a direct post
/// come out identical.
struct QueuedMediaPost: Codable, Identifiable, Equatable {
    struct Media: Codable, Equatable {
        /// Blossom key. The blob is already in this device's relay under it.
        var sha256: String?
        var mimeType: String?
        /// nil until an outside server has accepted the blob. Media that was
        /// already hosted when composed (picked from the relay) starts non-nil.
        var url: String?
        var pixelWidth: Int?
        var pixelHeight: Int?
        var alt: String?
        var byteCount: Int?
    }

    var id: String = UUID().uuidString
    var createdAt: Date = Date()
    /// npub that composed it. The signer follows the *active* account, so a
    /// post is only sent while that account is active again — otherwise it
    /// would go out under someone else's name.
    var accountNpub: String
    /// Text with mentions already converted to `nostr:` references.
    var body: String
    /// The attachments in content order.
    var media: [Media]
    /// `\nnostr:nevent…` for a quote post, appended after the media lines.
    var quoteSuffix: String?
    /// Reply, mention and quote tags. Hashtags and `imeta` are added by `assembled()`.
    var baseTags: [[String]]
    /// 1 for a note or kind 1 reply, 1111 for a NIP-22 comment. Optional so
    /// posts queued by older builds still decode; nil means 1.
    var kind: Int?
    /// Started from the Relays feed: sent to exactly these relays, never the
    /// normal fan-out (`PostRoute`). nil for an ordinary post, and for posts
    /// queued by older builds.
    var targetRelays: [String]?
    var powDifficulty: Int = 0
    var attempts: Int = 0
    var lastAttempt: Date?
    /// The HTTP code with which every mirror refused the file on the last
    /// try. Set, the post no longer retries by itself (`MediaPostRetry`).
    var refusedStatus: Int?
    /// The server's own words with that no (`X-Reason`), when it gave any.
    var refusedReason: String?
    /// Every public server's answer when each of them refused or lost the file
    /// on the last try; nil when one didn't answer, and in older builds' posts.
    var refusals: [ServerRefusal]?
    /// A file it still has to upload is no longer on this device, so no try
    /// can send it. Optional so posts queued by older builds still decode.
    var fileGone: Bool?

    /// Attachments still waiting for an outside server.
    var pendingMedia: [Media] { media.filter { $0.url == nil } }

    var isReady: Bool { pendingMedia.isEmpty }

    /// A link saved by an older version may open only on the home network:
    /// that file waits for a public server again, like one never uploaded.
    mutating func dropHomeLinks() {
        for index in media.indices {
            guard let saved = media[index].url else { continue }
            let link = URL(string: saved)
            if let link, PublicMediaLink.opensForEveryone(link) { continue }
            if media[index].sha256 == nil { media[index].sha256 = link.flatMap(MediaItemSize.blossomHash) }
            media[index].url = nil
        }
    }

    /// The event content and tags, or nil while any attachment lacks a URL.
    func assembled() -> (content: String, tags: [[String]])? {
        guard isReady else { return nil }
        var content = body
        for item in media {
            content += "\n\(item.url ?? "")"
        }
        if let quoteSuffix {
            content += quoteSuffix
        }
        var tags = baseTags
        tags.append(contentsOf: NoteTagging.hashtagTags(in: content))
        tags.append(contentsOf: NoteTagging.imetaTags(for: media.map {
            NoteTagging.MediaDescriptor(
                url: $0.url ?? "",
                mimeType: $0.mimeType,
                sha256: $0.sha256,
                pixelWidth: $0.pixelWidth,
                pixelHeight: $0.pixelHeight,
                alt: $0.alt,
                byteCount: $0.byteCount
            )
        }))
        // Here, not in `baseTags`: a post queued by an older build is marked too.
        tags.append(contentsOf: PickedOnlyMark.tags(for: targetRelays))
        return (content, tags)
    }
}

/// How a post's upload ended, in words a user can act on. Kept apart from the
/// view so the three cases cannot quietly collapse back into one message.
enum MediaUploadOutcomeMessage {
    /// No outside Blossom server is configured at all: the post can never be
    /// sent as-is, so it is not queued.
    static let noOutsideServer =
        "Your post wasn't sent: no outside media server is set up, so nobody else could see this photo. Add your Mac or another server in Settings → Media Servers, then post again."

    /// Every media server is on the home network or the mesh, so there is no
    /// link others can open. Also shown for a message, profile or group photo.
    static let homeServersOnly =
        "Not sent: your media servers only work on your home network, so nobody else could open this file. Add a public media server in Settings → Media Servers, then try again."

    /// This phone has no server of its own and the home vault that passes
    /// photos on (the Mac, or a kiosk) did not take it. Saying "no server is
    /// set up" here sent us looking at settings when the Mac app was closed.
    static let vaultDidNotTake =
        "Your post wasn't sent: your mobile or desktop vault didn't take the photo. Check that it is on and Nostr Vault is open on it, then post again."

    /// The vault is off on purpose and no outside media server is set up.
    static let vaultOffNoServer =
        "Your post wasn't sent, but your photo is still here. Your vault is off and no outside media server is set up. Turn your vault on, or add a server in Settings → Media Servers, then post again."

    /// The vault is off on purpose and no media server took the file.
    static let vaultOffNotTaken =
        "Your post wasn't sent, but your photo is still here. Your vault is off and no media server took the photo. Post again to retry, or turn your vault on so the post can wait for a server."

    static func vaultOff(noServer: Bool) -> String { noServer ? vaultOffNoServer : vaultOffNotTaken }

    /// The blob never reached this device's own relay.
    static let notSavedOnDevice =
        "Your post wasn't sent: the photo couldn't be saved on this device. Try again in a moment."

    /// Every public server refused or lost the file. Shown whole, until tapped;
    /// Settings names every server when there are more than three.
    /// `triesAgain`: the app still retries by itself.
    static func notKept(_ refusals: [ServerRefusal], triesAgain: Bool) -> String {
        let hosts = refusals.map(\.host)
        let names = hosts.count > 3 ? "\(hosts.prefix(2).joined(separator: ", ")) and \(hosts.count - 2) more servers" : ServerRefusal.names(hosts)
        return "Your post wasn't sent, but it's saved. \(names) didn't keep the file. Try again or add another server in Settings → Media Servers."
            + (triesAgain ? " The app will also try again by itself." : "")
    }

    /// Saved here, waiting for an outside server. `hosts` are the servers that
    /// did not answer; `macHost` is the Mac vault's host if one is configured.
    static func queued(hosts: [String], macHost: String?) -> String {
        let waitingFor: String
        if let macHost, hosts.contains(macHost) {
            waitingFor = hosts.count == 1 ? "your desktop vault" : "your desktop vault or another media server"
        } else if hosts.count == 1, let only = hosts.first {
            waitingFor = only
        } else {
            waitingFor = "one of your media servers"
        }
        return "Saved on this device. Your post will send itself as soon as \(waitingFor) answers."
    }
}

/// Which account a note goes out as. The signer reads the account that is
/// active when it signs, and a note can wait seconds for its media to upload
/// before that — long enough for a switch (the profile-picture menu, a tapped
/// notification for another account, the Mac menu bar). So the account is
/// locked when Post is tapped and checked again once the note is signed.
enum PostingAccount {
    /// The account locked when Post was tapped.
    struct Lock {
        let npub: String
        let hex: String
    }

    /// The account a post is for: the active one, or the owner when none is set.
    static func resolve(active: String, owner: String) -> String {
        let trimmed = active.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? owner : trimmed
    }

    /// Whether the active account is the one a form was opened as.
    static func isStill(_ lock: Lock, active: String, owner: String) -> Bool {
        resolve(active: active, owner: owner) == lock.npub
    }

    /// True only when the account active now is still the one locked at Post,
    /// and the signed note carries that account's key. Anything else must not
    /// be published.
    static func signedAsLocked(lockedNpub: String, lockedHex: String, activeNow: String, owner: String, eventPubkey: String) -> Bool {
        guard !lockedHex.isEmpty else { return false }
        return resolve(active: activeNow, owner: owner) == lockedNpub
            && eventPubkey.lowercased() == lockedHex.lowercased()
    }

    /// The account to switch to before a note can be posted for `postAs`, or
    /// nil when it already is the active one (or no account was asked for).
    /// A reply from a note opened as another account (a Vault line) carries
    /// that account; any switch since then (a notification tap, the switcher)
    /// would otherwise sign the reply with whichever key is active now.
    /// Switching to the owner returns the owner's npub, which
    /// `switchActiveAccount` stores as "".
    /// The account a composer writes as, fixed when it opens: `postAs` (a
    /// reply for another account's note), else the account active then. A
    /// new note used to post as whichever account was active at Post (Mac
    /// bug hunt 2026-11-05 #4).
    static func composerAccount(postAs: String?, active: String, owner: String) -> String {
        if let wanted = postAs?.trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty { return wanted }
        return resolve(active: active, owner: owner)
    }

    /// The account an open composer now writes as, when a switch moved it
    /// off the one it showed (`old` and `new` are the active npub before and
    /// after, "" = owner); nil when it is still the same account. Mac shows
    /// "Switched to" for it before Post, as iPhone does (MAC-5, Logen 12-04).
    static func composerSwitchedTo(old: String, new: String, owner: String) -> String? {
        let before = resolve(active: old, owner: owner)
        let after = resolve(active: new, owner: owner)
        return before == after ? nil : after
    }

    static func switchTarget(postAs: String?, active: String, owner: String) -> String? {
        guard let wanted = postAs?.trimmingCharacters(in: .whitespacesAndNewlines), !wanted.isEmpty else { return nil }
        return resolve(active: active, owner: owner) == wanted ? nil : wanted
    }
}
