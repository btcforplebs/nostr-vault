package com.nostrvault.ui.navigation

/**
 * Where a tap from outside the app should land.
 *
 * @param route a nav route from [Screen].
 * @param accountNpub the account the thing belongs to, when the caller knew it
 *   (notifications do). The consumer switches to it before navigating, so a
 *   mention of your second identity does not open under the first.
 */
data class DeepLinkTarget(
    val route: String,
    val accountNpub: String? = null,
    /** Set when the route is the Relay tab and it should scroll to one event. */
    val relayFocus: RelayFocusRequest? = null,
    /**
     * The post a notification carried. The nav host puts it in the note cache
     * before opening [route], so the note screen shows it without a fetch.
     */
    val seedNote: CarriedEvent? = null,
    /** Paste the clipboard into Blossom once the Vault tab's Media half shows (`nostrvault://mediapaste`). */
    val mediaPaste: Boolean = false,
    /**
     * On the Vault tab's route: open its Media half (the gallery). False
     * opens the relay half, where a notification's list is.
     */
    val vaultMedia: Boolean = false,
    /**
     * A tab to switch to before pushing [route], as iOS does for a tapped
     * notification: a post opens over the Feed tab, a follower's profile over
     * the Vault tab.
     */
    val overTab: String? = null,
    /** With [overTab] on the Vault tab: the list it shows behind [route]. */
    val behindFocus: RelayFocusRequest? = null,
    /**
     * A Live now widget's stream (`nostrvault://live/<address>`): the player
     * opens over [route] with the copy the widget drew from.
     */
    val liveAddress: String? = null,
)

/**
 * bech32 decoding, injected rather than called directly, so [DeepLinkRouter]
 * stays a plain JVM unit that unit tests can drive. The real implementation is
 * HavenBridge, which needs the native library loaded.
 */
interface NostrEntityDecoder {
    fun noteToHex(note1: String): String?
    fun neventToHex(nevent1: String): String?
    fun npubToHex(npub: String): String?
    fun nprofileToHex(nprofile: String): String?
    /** An naddr's kind, author and `d` tag; null for anything malformed. */
    fun naddrToCoordinate(naddr1: String): com.nostrvault.data.model.QuoteRef.Coordinate?
}

/**
 * Turns `nostrvault://…` links, `nostr:…` links and notification payloads into
 * a route.
 *
 * Everything outside the app that wants to open something inside it comes
 * through here: widgets (every widget tap is a `nostrvault://` link, matching
 * iOS's NVWidgetBridge), a `nostr:` link handed over by another app, and the
 * extras a notification's PendingIntent carries. One router, so a new entry
 * point cannot invent its own half of the mapping.
 */
object DeepLinkRouter {

    /**
     * The counterparty of a gift wrap the inbox has already opened, by the
     * wrap's event id; null when it hasn't. Set once by MainActivity from
     * DMService, so a NIP-17 notification can open its conversation.
     */
    @Volatile
    var giftWrapPeer: (String) -> String? = { null }

    /**
     * @return the destination, or null if the link is not one we serve — the
     *   caller should then leave the app wherever it was rather than guess.
     */
    fun fromUri(raw: String, decoder: NostrEntityDecoder): DeepLinkTarget? {
        val uri = raw.trim()
        return when {
            uri.startsWith("nostrvault://", ignoreCase = true) ->
                fromAppLink(uri.removePrefix("nostrvault://").removePrefix("NOSTRVAULT://"), decoder)
            uri.startsWith("nostr:", ignoreCase = true) ->
                fromEntity(uri.substring("nostr:".length), decoder)
            // A Share profile link (`https://nostrvault.app/p/<npub>`) or Share
            // group link (`/g/<naddr>`) opened or scanned on this phone. Any
            // other web address is not ours.
            uri.startsWith("http://", ignoreCase = true) || uri.startsWith("https://", ignoreCase = true) ->
                com.nostrvault.data.model.groups.GroupLink.fromWebLink(uri)?.let { previewTarget(it.ref, it.code) }
                    ?: ProfileWebLink.idFrom(uri)?.let { profileRoute(it, decoder) }
            // A bare entity, e.g. text shared from another app.
            else -> fromEntity(uri, decoder)
        }
    }

    private fun fromAppLink(body: String, decoder: NostrEntityDecoder): DeepLinkTarget? {
        val path = body.trim('/')
        if (path.isEmpty()) return DeepLinkTarget(Screen.Feed.route)
        groupLink(path)?.let { return it }
        val segments = path.split('/')
        return when (segments[0].lowercase()) {
            "feed" -> DeepLinkTarget(Screen.Feed.route)
            // Android has no mentions surface of its own yet; iOS's mentions tab
            // has no counterpart here, and the feed is the honest nearest thing.
            // A notification about a specific mention does better than this — it
            // carries the event id and opens the note.
            "mentions" -> DeepLinkTarget(Screen.Feed.route)
            "compose" -> DeepLinkTarget(Screen.ComposeNote.createRoute())
            // iOS opens the Vault tab's Media half and pastes the clipboard into Blossom.
            "mediapaste" -> DeepLinkTarget(Screen.Dashboard.route, mediaPaste = true, vaultMedia = true)
            "dms" -> DeepLinkTarget(Screen.DMInbox.route)
            // Search is the WoT page's search now.
            "search" -> DeepLinkTarget(Screen.WOT.route)
            // Media and Relay are one Vault tab now; each link opens its half.
            "relay" -> DeepLinkTarget(Screen.Dashboard.route)
            "media" -> DeepLinkTarget(Screen.Dashboard.route, vaultMedia = true)
            "wallet" -> DeepLinkTarget(Screen.Wallet.route)
            // The share sheet's Open now: the review card for what it queued.
            "shareportal" -> DeepLinkTarget(Screen.SharePortalReview.route)
            "live" -> segments.getOrNull(1)?.let(::liveTarget)
            "note" -> segments.getOrNull(1)?.let { noteRoute(it, decoder) }
            "profile" -> segments.getOrNull(1)?.let { profileRoute(it, decoder) }
            // The /p/ page's "Open in Nostr Vault" button.
            "p" -> segments.getOrNull(1)?.let { profileRoute(it, decoder) }
            else -> null
        }
    }

    /**
     * `nostrvault://group?ref=<naddr or host'id>[&code=<invite code>]` (an
     * admin's Share invite, Share group, the /g/ page's button): opens the
     * group's preview with the code filled in (one-tap Join). Nothing joins
     * until you tap Join, and the preview parses the ref with the same
     * refusals as a typed one. No ref: Join a group, empty.
     */
    private fun groupLink(path: String): DeepLinkTarget? {
        val head = path.substringBefore('?').trimEnd('/')
        if (!head.equals("group", ignoreCase = true)) return null
        // A code alone opens nothing useful; it rides only with its group.
        val invite = com.nostrvault.data.model.groups.GroupLink.fromAppLink("nostrvault://$path")
            ?: return DeepLinkTarget(Screen.GroupJoin.createRoute())
        return previewTarget(invite.ref, invite.code)
    }

    private fun previewTarget(ref: String, code: String?): DeepLinkTarget =
        DeepLinkTarget(Screen.GroupPreview.createRoute(ref, code))

    /**
     * A stream address, percent-encoded by the widget since its `d` tag is
     * free text. Only a well-formed kind 30311 address passes; the player
     * looks it up in the widget's own copy, so nothing else is trusted.
     */
    private fun liveTarget(encoded: String): DeepLinkTarget? {
        val address = runCatching { java.net.URLDecoder.decode(encoded, "UTF-8") }.getOrNull() ?: return null
        val parts = address.split(':', limit = 3)
        if (parts.size != 3 || parts[0] != "30311" || !isHex64(parts[1]) || parts[2].isEmpty()) return null
        return DeepLinkTarget(Screen.Feed.route, liveAddress = address)
    }

    private fun fromEntity(entity: String, decoder: NostrEntityDecoder): DeepLinkTarget? {
        val e = entity.trim().removePrefix("nostr:").substringBefore('?')
        return when {
            e.startsWith("note1") || e.startsWith("nevent1") -> noteRoute(e, decoder)
            e.startsWith("npub1") || e.startsWith("nprofile1") -> profileRoute(e, decoder)
            e.startsWith("naddr1", ignoreCase = true) -> addressRoute(e, decoder)
            else -> null
        }
    }

    private fun noteRoute(id: String, decoder: NostrEntityDecoder): DeepLinkTarget? {
        val hex = when {
            id.startsWith("note1") -> decoder.noteToHex(id)
            id.startsWith("nevent1") -> decoder.neventToHex(id)
            isHex64(id) -> id
            else -> null
        } ?: return null
        return DeepLinkTarget(Screen.NoteDetail.createRoute(hex))
    }

    /**
     * naddr names an addressable event by kind, author and `d` tag, not by id,
     * so it opens a screen that asks the user's own relays for it first (iOS
     * NVWidgetBridge `.address` → the note sheet). Every byte of the link is
     * the sender's: it must decode in full, name an addressable kind, and
     * only the bech32 string itself goes in the route — its alphabet has no
     * `/`, `?`, `#` or `%`, so the free-text `d` tag never touches the route.
     */
    private fun addressRoute(naddr: String, decoder: NostrEntityDecoder): DeepLinkTarget? {
        val lower = naddr.lowercase()
        if (!BECH32_NADDR.matches(lower)) return null
        val coordinate = decoder.naddrToCoordinate(lower) ?: return null
        // A NIP-29 group's 39000 (what Flotilla and others share): its preview, not a note.
        if (coordinate.kind == com.nostrvault.data.model.groups.GroupKinds.METADATA) return previewTarget(lower, null)
        if (!com.nostrvault.data.model.QuoteRef.isLinkableKind(coordinate.kind)) return null
        return DeepLinkTarget(Screen.AddressLink.createRoute(lower))
    }

    /** naddr1 followed only by the bech32 data alphabet. */
    private val BECH32_NADDR = Regex("^naddr1[qpzry9x8gf2tvdw0s3jn54khce6mua7l]+$")

    private fun profileRoute(id: String, decoder: NostrEntityDecoder): DeepLinkTarget? {
        val hex = when {
            id.startsWith("npub1") -> decoder.npubToHex(id)
            id.startsWith("nprofile1") -> decoder.nprofileToHex(id)
            isHex64(id) -> id
            else -> null
        } ?: return null
        return DeepLinkTarget(Screen.Profile.createRoute(hex))
    }

    /**
     * The extras [com.nostrvault.service.LocalNotificationService] puts on its
     * tap intent. `type` is the notification kind, `eventId` the event the
     * notification was raised for (not necessarily a note), `author` the
     * sender's hex pubkey, `npub` the account it arrived for. `event` and
     * `target` are the posts the notification carried ([NotificationNote]).
     */
    fun fromNotification(
        type: String?,
        eventId: String?,
        author: String?,
        npub: String?,
        event: String? = null,
        target: String? = null,
        peerOf: (String) -> String? = giftWrapPeer,
    ): DeepLinkTarget? {
        val account = npub?.takeIf { it.isNotBlank() }
        if (type == null) return null
        return when (type) {
            // A NIP-04 DM opens the conversation, not its event id.
            // A room's id names its members (DMRoom); the banner of a message in one carries it.
            "dm" -> author?.takeIf { isHex64(it) || isRoomId(it) }
                ?.let { DeepLinkTarget(Screen.DMThread.createRoute(it), account) }
            // A gift wrap's author is the one-time wrapping key, not the sender
            // (that is only known after decrypting). Opening a thread with the
            // wrap key showed a stranger. As on iOS: the conversation when the
            // inbox has opened the wrap, else the inbox.
            "giftwrap" -> eventId?.takeIf { isHex64(it) }?.let(peerOf)?.takeIf { isHex64(it) || isRoomId(it) }
                ?.let { DeepLinkTarget(Screen.DMThread.createRoute(it), account) }
                ?: DeepLinkTarget(Screen.DMInbox.route, account)
            // A group chat message opens that group, over Messages (Logen 283d8461).
            com.nostrvault.service.groups.GroupMessageAlerts.TYPE ->
                com.nostrvault.service.groups.GroupMessageAlerts.decode(author)
                    ?.let { DeepLinkTarget(Screen.GroupChat.createRoute(it), account, overTab = Screen.DMInbox.route) }
            // A post-related notification opens the post at once, from the
            // copy it carried, as on iOS. Without a copy a mention or reply
            // still opens by id. The Relay tab route is left for what has no
            // post to open: a zap on a profile, or a like whose event the
            // notification lacks — its own id names the like, not the post.
            in NotificationTarget.RELAY_TYPES -> eventId?.takeIf { isHex64(it) }
                ?.let { postTarget(type, it, account, event, target) }
            // A new follower opens their profile; the author is the follower.
            // As on iOS, the Vault tab's Followers list waits behind it.
            "follow" -> author?.takeIf { isHex64(it) }
                ?.let {
                    DeepLinkTarget(
                        Screen.Profile.createRoute(it), account,
                        overTab = Screen.Dashboard.route,
                        behindFocus = RelayFocusRequest(type = NotificationTarget.FOLLOWERS, eventId = ""),
                    )
                }
            // The folded strangers' alert names nobody: their Followers list.
            NotificationTarget.FOLLOWERS -> DeepLinkTarget(
                route = Screen.Dashboard.route,
                accountNpub = account,
                relayFocus = RelayFocusRequest(type = NotificationTarget.FOLLOWERS, eventId = ""),
            )
            // The catch-up marker deliberately has no event id.
            "summary" -> DeepLinkTarget(Screen.Feed.route, account)
            else -> null
        }
    }

    private fun postTarget(
        type: String,
        eventId: String,
        account: String?,
        event: String?,
        target: String?,
    ): DeepLinkTarget {
        val carried = NotificationNote.decode(event)
        val about = type == "reaction" || type == "repost" || type == "zap"
        if (!about) {
            return DeepLinkTarget(Screen.NoteDetail.createRoute(carried?.id ?: eventId), account, seedNote = carried, overTab = Screen.Feed.route)
        }
        NotificationNote.decode(target)?.let {
            return DeepLinkTarget(Screen.NoteDetail.createRoute(it.id), account, seedNote = it, overTab = Screen.Feed.route)
        }
        carried?.let { NotificationTarget.targetNoteId(type, it.id, it.tags) }?.let {
            return DeepLinkTarget(Screen.NoteDetail.createRoute(it), account, overTab = Screen.Feed.route)
        }
        return DeepLinkTarget(
            route = Screen.Dashboard.route,
            accountNpub = account,
            relayFocus = RelayFocusRequest(type = type, eventId = eventId),
        )
    }

    private fun isHex64(s: String): Boolean =
        s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' || it in 'A'..'F' }

    /** A room's conversation id: "room:" and two or more pubkeys (DMRoom). */
    private fun isRoomId(s: String): Boolean {
        if (!com.nostrvault.data.model.DMRoom.isRoom(s)) return false
        val members = com.nostrvault.data.model.DMRoom.members(s)
        return members.size >= 2 && members.all(::isHex64)
    }
}
