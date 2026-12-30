package com.nostrvault.data.model

// ---------------------------------------------------------------------------
// Feed mode enums
// ---------------------------------------------------------------------------

enum class FeedMode(val displayName: String) {
    FOLLOWING("Following"),

    /**
     * By person: the people you follow who posted since you last opened them
     * here, newest activity first, each with a count and a line of their
     * latest; tap for just their notes. Not a view of the note list:
     * ByPersonViewModel reads the local feed cache (the relay Following
     * already reads) and the note subscription idles. Declared right after
     * Following so a saved picker order gains it there. iOS `FeedMode.byPerson`,
     * web `"byPerson"`.
     */
    BY_PERSON("By person"),
    DISCOVERY("Discover"),
    GLOBAL("Global"),

    /**
     * Posts in the hashtags you follow (NIP-51 interest list, kind 10015).
     * Like [MUSIC], not a view of the note list: HashtagsFeedViewModel runs
     * its own `#t` REQ and the note subscription is left alone. Declared after
     * Global so a saved picker order gains it right after Global.
     */
    HASHTAGS("Hashtags"),
    POPULAR("Popular"),

    /**
     * Groups: one of your group relays at a time, and only what it has (notes,
     * media, live video, voice rooms). Not a view of the note list:
     * GroupsFeedViewModel reads the chosen relay itself and the note
     * subscription idles. Kept apart from [RELAYS], which mixes up to 10 relays
     * you pick. iOS `FeedMode.groups`.
     */
    GROUPS("Groups"),

    /**
     * Catch Up: the newest post of each person you follow, newest first, one
     * per person. Computed by the relay's local DVM like [POPULAR]
     * (haven-go feed_catchup.go), from the active account's follow list.
     */
    CATCH_UP("Catch Up"),

    /**
     * Underrated: Popular turned over. The relay's local DVM (haven-go
     * feed_underrated.go) favours people who post less and are known to fewer
     * of your follows, scores engagement against the author's own usual and
     * weighs NIP-48 bridged notes extra.
     */
    UNDERRATED("Underrated"),
    MEDIA("Media"),

    /**
     * Relays: posts from only the relays the reader picked on this device
     * (up to 10, from their kind 10002 list or pasted). Like [HASHTAGS], not a
     * view of the note list: RelaysFeedViewModel opens its own sockets to the
     * picked relays and the note subscription idles. Takes diVines' old
     * place, after Media. iOS `FeedMode.relays`, web `"relays"`.
     */
    RELAYS("Relays"),

    /**
     * diVines: full-screen looping short videos, one per page. Like [LIVE],
     * not a view of the note list: ReelsFeedService runs its own queries
     * (diVine's kind-34236 videos), and the note subscription idles while this
     * mode is showing.
     */
    REELS("diVines"),

    /**
     * Long-form articles (kind 30023). The events were already arriving — the
     * feed subscription has asked for kind 30023 all along and the dashboard
     * counts them — so this mode is a lens on what the relay already holds,
     * not a new fetch.
     */
    ARTICLES("Articles"),

    /**
     * Recipes: the same kind-30023 long-form events, tagged for zap.cooking.
     * A separate mode rather than a filter chip because a recipe list is what
     * you want when you want a recipe, and articles and recipes read nothing
     * alike even though the wire format is identical.
     */
    RECIPES("Recipes"),

    /**
     * Marketplace: NIP-15 products/auctions and NIP-99 classifieds, as in the
     * MyNostrSpace marketplace. Like [LIVE], not a view of the note list —
     * MarketplaceFeedService fetches listings from the marketplace relays.
     */
    MARKETPLACE("Marketplace"), // before Live, as on Apple and web (UX pass 2026-12-09)

    /**
     * NIP-53 live streams (kind 30311). Unlike every other mode this is not a
     * view of the note list — live events are replaceable announcements
     * fetched fresh each time, because one that ended two minutes ago still
     * says "live" in anything cached.
     */
    LIVE("Live"),

    /**
     * NIP-88 polls (kind 1068). A view of the note list like [ARTICLES]: the
     * primary REQ asks for polls only, scoped Following / Global.
     */
    POLLS("Polls"),

    /**
     * Audio (Audio plan B1): Music (Wavlake trending and search, played in the
     * background by MusicPlaybackService) and Podcasts tabs. Not a view of the
     * note list either; the note subscription idles while this mode is showing.
     * Shown as "Audio"; saved choices store the enum name, so "MUSIC" still loads.
     */
    MUSIC("Audio"),
}

/**
 * Feeds the relay's local DVM computes as a fixed, scored set (Popular,
 * Catch Up, Underrated): no timeline REQ, no older pages, a pull computes
 * them again. iOS `FeedMode.isLocalDvm`.
 */
val FeedMode.isLocalDvm: Boolean
    get() = this == FeedMode.POPULAR || this == FeedMode.CATCH_UP || this == FeedMode.UNDERRATED

enum class MediaFeedMode(val displayName: String) {
    FOLLOWING("Following"),
    GLOBAL("Global"),
}

enum class PopularFilter(val displayName: String) {
    ALL("All"),
    FOLLOWS("Follows"),
    NON_FOLLOWS("Non-Follows"),
}
