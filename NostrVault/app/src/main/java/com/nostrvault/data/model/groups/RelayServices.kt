package com.nostrvault.data.model.groups

import com.nostrvault.data.model.LiveStream
import com.nostrvault.util.findAllOnce
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.buildJsonObject
import kotlinx.serialization.json.put
import kotlinx.serialization.json.putJsonArray

/**
 * What a group relay runs besides groups, and how each is found out
 * (PLANS/NV_GROUP_PAGES_MOCK_2026_12_26/SERVICES.md, read against Pyramid
 * v1.5.1). One rule: a service is listed only when its check says yes. An
 * error, a timeout or any other answer means no row; nothing is ever called
 * off. Pure; RelayPageChecks does the asking. In the order the page lists them.
 * Apple twin: Models/Groups/RelayServices.swift.
 */
@Serializable
enum class RelayService(
    val title: String,
    val detail: String,
    val who: String,
    /** The page that lists what it holds, for the in-app browser. */
    val browsePath: String? = null,
    /** Listed under "Behind the scenes": nobody opens it. */
    val isBehindTheScenes: Boolean = false,
) {
    STREAMING("Live streaming", "Members broadcast video from here", "Anyone can watch"),
    VOICE("Voice rooms", "Talk out loud inside a group", "Members of each group"),
    FILES("File storage", "Keeps photos, videos and files", "Members upload, anyone with the link can open"),
    WEBSITES("Websites", "Hosts members' own websites", "Anyone can visit", browsePath = "/nsite/"),
    CODE("Code hosting", "Keeps code projects (git)", "Anyone can look", browsePath = "/grasp/"),
    SEARCH("Search", "Finds posts kept on this relay", "Anyone"),
    PAID_POSTS("Paid posts", "Members can charge for a post", "Paying readers"),
    LINK_PREVIEWS("Link previews", "Makes the little cards under links", "Members' apps", isBehindTheScenes = true),
}

/** A special feed: a relay of its own at a path of this one. */
@Serializable
data class RelayFeed(
    val kind: Kind,
    /** `/popular`; the owner can rename it. */
    val path: String,
    /** The feed's own name, when the owner gave it one. */
    val name: String? = null,
    /** Who may read it, asked once without signing in. Null: it didn't say. */
    val readers: Readers? = null,
) {
    /** In the order the page lists them. [word]: what Pyramid calls it. */
    @Serializable
    enum class Kind(val word: String, val title: String, val detail: String) {
        INBOX("inbox", "Inbox", "Replies and mentions for members, spam filtered out"),
        POPULAR("popular", "Popular", "Posts members react to most"),
        UPPERMOST("uppermost", "Top posts", "Like Popular, but harder to get into"),
        FAVORITES("favorites", "Favorites", "Posts members picked by hand"),
        MODERATED("moderated", "Reviewed posts", "Posts from outsiders that members approved"),
        BOOKMARKS("bookmarks", "Bookmarks", "Posts members saved for later"),
        INTERNAL("internal", "Members only", "A private feed for members"),
        PERSONAL("personal", "Private storage", "Each member's own private space"),
    }

    @Serializable
    enum class Readers { ANYONE, MEMBERS }

    val title: String get() = name ?: kind.title

    /** The address its posts are read at. Bookmarks has a list per member, and everyone's at `/all`. */
    fun address(relayUrl: String): String = relayUrl + path + if (kind == Kind.BOOKMARKS) "/all" else ""
}

/** Everything the checks found, kept for a day (RelayPageStore). */
@Serializable
data class RelayPageAnswer(val services: List<RelayService> = emptyList(), val feeds: List<RelayFeed> = emptyList()) {
    val count: Int get() = services.size + feeds.size
}

/** How each answer is read. */
object RelayServiceRules {
    /** [headers] by lowercase name. */
    data class Answer(val status: Int, val headers: Map<String, String> = emptyMap(), val body: String = "")

    fun hostsVoice(a: Answer) = a.status == 204
    fun storesFiles(a: Answer) = a.status == 401 && !a.headers["x-reason"].isNullOrEmpty()
    fun answersSites(a: Answer) = a.status == 400 && "missing domain parameter" in a.body
    fun listsSites(a: Answer) = a.status == 200 && "sites served at" in a.body
    fun streams(a: Answer) = a.status == 403 && "no publisher" in a.body

    /** The address of a stream plays now, whatever its event says. */
    fun plays(a: Answer) = a.status == 200 && a.body.startsWith("#EXTM3U")

    /** A stream address nobody can have: a relay that streams says "no publisher". */
    val NOBODYS_STREAM = "/stream/live/" + "0".repeat(64) + ".m3u8"

    /** What the info page and the front page's menu say by themselves. */
    fun listed(info: RelayPageInfo, menu: List<MenuLink>): List<RelayService> = buildList {
        if (info.hostsCode) add(RelayService.CODE)
        if (50 in info.nips) add(RelayService.SEARCH)
        if (63 in info.nips && menu.any { it.path == "/paywall" }) add(RelayService.PAID_POSTS)
        if (menu.any { it.path == "/linkpreview" }) add(RelayService.LINK_PREVIEWS)
    }

    // ── The menu ─────────────────────────────────────────────────────────

    /** A link of the front page's menu: `/popular` and its words. */
    data class MenuLink(val path: String, val text: String)

    private val LINK = Regex("""<a\s[^>]*?href=["']?(/[A-Za-z0-9_-]+)/?(?=["'\s>])([^>]*)>(.*?)</a>""", setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL))
    private val TAG = Regex("<[^>]*>")
    private val SPACE = Regex("\\s+")

    /**
     * The links to this relay's own pages in the page's `<nav>`. Only a plain
     * one-part path counts: it is asked for next.
     */
    fun menu(page: String): List<MenuLink> {
        val start = page.indexOf("<nav", ignoreCase = true)
        val end = if (start < 0) -1 else page.indexOf("</nav>", start, ignoreCase = true)
        if (end < 0) return emptyList()
        return LINK.findAllOnce(page.substring(start, end)).map { m ->
            MenuLink(m.groupValues[1], m.groupValues[3].replace(TAG, "").replace("&nbsp;", " ").replace(SPACE, " ").trim())
        }.toList()
    }

    /**
     * The special feeds worth asking for. A renamed one reads "lux (popular)";
     * without brackets the path is the kind. Internal and personal are usually
     * left out of the menu, so their usual paths are tried.
     */
    fun feedCandidates(menu: List<MenuLink>): List<RelayFeed> {
        val found = HashMap<RelayFeed.Kind, String>()
        for (link in menu) {
            val word = if (link.text.endsWith(")") && '(' in link.text) link.text.substringAfterLast('(').dropLast(1) else link.path.drop(1)
            val kind = RelayFeed.Kind.entries.firstOrNull { it.word == word.lowercase() } ?: continue
            found.putIfAbsent(kind, link.path)
        }
        for (kind in listOf(RelayFeed.Kind.INTERNAL, RelayFeed.Kind.PERSONAL)) found.putIfAbsent(kind, "/" + kind.word)
        return RelayFeed.Kind.entries.mapNotNull { kind -> found[kind]?.let { RelayFeed(kind, it) } }
    }

    /**
     * [feed] once its own info page proved it is on: a feed that is off can
     * still answer 200, but only a real one has the relay's `self`.
     */
    fun confirmed(feed: RelayFeed, info: RelayPageInfo?, relay: RelayPageInfo): RelayFeed? {
        val key = relay.selfKey ?: return null
        if (info?.selfKey != key) return null
        val plain = info.name.lowercase() in listOf(feed.kind.word, feed.path.drop(1).lowercase(), "")
        return if (plain) feed else feed.copy(name = info.name)
    }

    /** The relay's answer to one unsigned read of a feed: EOSE ([closed] null), or why it closed. */
    fun readers(closed: String?): RelayFeed.Readers? {
        val why = closed?.lowercase() ?: return RelayFeed.Readers.ANYONE
        return RelayFeed.Readers.MEMBERS.takeIf { why.startsWith("auth-required") || why.startsWith("restricted") }
    }

    // ── Live ─────────────────────────────────────────────────────────────

    /** The live events the relay has, newest first. */
    val LIVE_FILTERS: List<JsonObject> = listOf(buildJsonObject { putJsonArray("kinds") { add(JsonPrimitive(LiveStream.KIND)) }; put("limit", 100) })

    /**
     * Streams that say they are live from this relay: the address is exactly
     * this host's, and the key in it is the event's own author, so nobody can
     * put another person on air. Still to be checked: [plays].
     */
    fun liveCandidates(streams: List<LiveStream>, relayUrl: String, blocked: Set<String>): List<LiveStream> {
        val base = httpBase(relayUrl) ?: return emptyList()
        return streams.groupBy { it.address }.values.map { same -> same.maxBy { it.createdAt } }
            .filter {
                it.status == "live" && !it.isBlocked(blocked) &&
                    it.streamingUrl?.lowercase() == "$base/stream/live/${it.authorPubkey.lowercase()}.m3u8"
            }
            .sortedWith(compareByDescending<LiveStream> { it.createdAt }.thenByDescending { it.address })
            .map { it.copy(groupRelay = relayUrl) }
    }

    /** `wss://host[:port]` as https, null for a relay that isn't at its host's root. */
    fun httpBase(relayUrl: String): String? {
        val host = relayUrl.takeIf { it.startsWith("wss://") }?.removePrefix("wss://") ?: return null
        return if (host.isEmpty() || host.any { it in "/?#" }) null else "https://$host"
    }
}
