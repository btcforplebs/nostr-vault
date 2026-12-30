package com.nostrvault.service

import com.nostrvault.data.model.DiscoveryReach
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.isLocalDvm
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.PopularFilter
import com.nostrvault.data.model.poll
import com.nostrvault.data.model.RecipeTopics
import com.nostrvault.data.model.WebGate

/**
 * Port of FeedFilterEngine.swift -- pure feed filtering and sorting.
 * No state, no UI dependencies. All inputs explicit.
 */
object FeedFilterEngine {

    /** NIP-23 long-form content. */
    private const val LONG_FORM_KIND = 30023

    /**
     * Parses the relay's `wot_cache.json` — haven-go's wotCache,
     * `{"pubkeys": {"<hex>": true, ...}, "timestamp": ...}` — into a pubkey
     * set. Returns null when the file can't be read as that shape (the caller
     * keeps whatever graph it had), and an empty set when the graph names
     * nobody but the owner: that carries no trust information, and treating
     * it as a graph would hide everyone from Global. Same rules as iOS's
     * FeedFilterEngine.loadWotPubkeys.
     *
     * Android used to decode this file as a bare JSON array, which always
     * threw, so the trust graph stayed empty and Global (Web of Trust on, the
     * default) and Discovery showed nothing.
     */
    fun parseWotCache(content: String, ownerHex: String): Set<String>? =
        WotCacheFile.parse(content, ownerHex)?.pubkeys

    /** True when the graph names somebody other than the owner. */
    fun hasUsableWot(pubkeys: Set<String>, ownerHex: String): Boolean {
        if (pubkeys.isEmpty()) return false
        if (ownerHex.isEmpty()) return true
        return pubkeys.any { it != ownerHex }
    }

    /**
     * Whether a row would put a blocked person in front of the user (iOS #211).
     * `note.pubkey` alone misses most of it: a bare kind-6 repost carries the
     * reposter as its pubkey and shows the original author's post, an embedded
     * one has the original author as pubkey and the reposter in `repostedBy`,
     * and a reply shows the post it answers above itself.
     *
     * @param authorOf the author of a referenced event id, or null when it
     *   hasn't loaded. A bare repost falls back to its `p` tag.
     */
    fun involvesBlocked(
        note: FeedNote,
        blocked: Set<String>,
        authorOf: (String) -> String? = { null },
    ): Boolean {
        if (blocked.isEmpty()) return false
        if (note.pubkey in blocked) return true
        if (note.repostedBy != null && note.repostedBy in blocked) return true
        if (note.kind == 6 && note.repostedEventId != null) {
            val original = authorOf(note.repostedEventId)
                ?: note.tags.firstOrNull { it.size >= 2 && it[0] == "p" }?.get(1)
            if (original != null && original in blocked) return true
        }
        val parentAuthor = note.parentEventId?.let(authorOf)
        return parentAuthor != null && parentAuthor in blocked
    }

    /**
     * Main feed filter: applies blocked list, reply/repost visibility,
     * WoT membership, and popular scoring.
     */
    fun filterFeedNotes(
        notes: List<FeedNote>,
        mode: FeedMode,
        blocked: Set<String>,
        showReposts: Boolean,
        showReplies: Boolean,
        followedPubkeys: Set<String>,
        wotPubkeys: Set<String>,
        popularFilter: PopularFilter = PopularFilter.ALL,
        popularNoteScores: Map<String, Double> = emptyMap(),
        globalLanguages: Set<String> = emptySet(),
        globalRequiresTrust: Boolean = true,
        /** Articles/Recipes on Global (trust rule) rather than Following. */
        longFormGlobal: Boolean = false,
        /** Polls' Open / Closed / All filter. */
        pollStatus: com.nostrvault.data.model.PollStatusFilter = com.nostrvault.data.model.PollStatusFilter.ALL,
        languageOf: (FeedNote) -> String? = { null },
        authorOf: (String) -> String? = { null },
        /** One hop past [wotPubkeys] ([WebGate.loose]), ideally already [WebGate.cleanLoose]d. */
        loosePubkeys: Set<String> = emptySet(),
        /** How far this feed reaches ([FeedReach]); only Underrated reads it today, as on iOS. */
        reach: WebGate.Reach = WebGate.Reach.WEB,
        /** This device's accounts: always inside the gate. */
        ownPubkeys: Set<String> = emptySet(),
        /**
         * Whitelisted people who are not one of this device's accounts: the
         * gate lets them in after its public-key check (iOS `Web.whitelist`),
         * so they are taken out of [ownPubkeys] there.
         */
        whitelist: Set<String> = emptySet(),
        /** Who the Discovery reach bar lets in (Underrated and Discover only, [DiscoveryReach]). */
        discovery: DiscoveryReach.Admitted = DiscoveryReach.Admitted.NONE,
        /** The account's muted words, hashtags and threads; never your own notes. */
        mutes: MuteRules = MuteRules.NONE,
    ): List<FeedNote> {
        val (ranked, rankedLoose) = if (mode in DiscoveryReach.modes) DiscoveryReach.gateSets(discovery) else emptySet<String>() to emptySet()
        // Built only for a feed that reads it (Underrated, Discover's ranked people): it scans the web and the loose set.
        val gateWeb by lazy {
            WebGate.Web(
                own = if (whitelist.isEmpty()) ownPubkeys else ownPubkeys - whitelist,
                web = wotPubkeys, loose = loosePubkeys, ranked = ranked, rankedLoose = rankedLoose, whitelist = whitelist,
            )
        }
        fun verdict(note: FeedNote): WebGate.Verdict = WebGate.judge(note.repostedBy ?: note.pubkey, gateWeb, reach)
        // Articles and Recipes: Following keeps to follows; Global follows
        // the same Web of Trust / Everyone rule as Global, failing closed.
        fun longFormAdmits(pubkey: String): Boolean =
            if (longFormGlobal) !globalRequiresTrust || pubkey in wotPubkeys
            else pubkey in followedPubkeys
        var filtered = notes.filter { note ->
            // Always exclude blocked people, wherever the row would show them
            if (involvesBlocked(note, blocked, authorOf)) return@filter false
            // A note hidden only by a muted word stays: its row is a
            // "Hidden: muted word" line with Show (MutedWordLine).
            if (mutedBeyondWordsFor(note, mutes, ownPubkeys)) return@filter false

            // Exclude kind-6 reposts if disabled
            if (!showReposts && note.kind == 6) return@filter false

            // Exclude replies if disabled
            if (!showReplies && note.isReply) return@filter false

            // Spam filter
            if (note.isNoise) return@filter false

            // For reposts, membership is judged by the reposter (the follow who
            // boosted it), not the original author -- otherwise a repost of
            // someone you don't follow is silently dropped from the feed.
            val authorForMembership = note.repostedBy ?: note.pubkey

            when (mode) {
                FeedMode.FOLLOWING -> authorForMembership in followedPubkeys
                // Your web or ranked over the Discovery reach bar, and never a key
                // anyone can post with: the gate's public-key check runs for
                // every Discover note, as iOS (FeedFilterEngine.swift `.discovery`).
                FeedMode.DISCOVERY -> authorForMembership !in followedPubkeys &&
                    (authorForMembership in wotPubkeys || isRanked(authorForMembership, ranked, rankedLoose)) &&
                    verdict(note) != WebGate.Verdict.OUTSIDE
                FeedMode.GLOBAL -> {
                    // Web of Trust by default, judged on the note's author
                    // (iOS parity). Fails CLOSED: an empty graph means "not
                    // built yet", and admitting everyone then hands the open
                    // firehose to exactly the people who never chose it.
                    // "Everyone" (opted into behind a warning) skips the graph.
                    // Judged on the signer: a repost's reposter, never the
                    // author its content names (iOS filterFeedNotes).
                    if (globalRequiresTrust && authorForMembership !in wotPubkeys) return@filter false
                    // Global is top-level posts only, whatever the Replies
                    // switch says (iOS filterFeedNotes).
                    if (note.isReply) return@filter false
                    // Narrowed to chosen languages: notes whose language can't
                    // be told (short, links only) stay. See FeedLanguageDetector.
                    if (globalLanguages.isEmpty()) return@filter true
                    FeedLanguageDetector.admits(languageOf(note), globalLanguages)
                }
                FeedMode.POPULAR -> {
                    // Ranked posts, never replies (iOS filterFeedNotes).
                    if (note.isReply) return@filter false
                    when (popularFilter) {
                        PopularFilter.ALL -> true
                        PopularFilter.FOLLOWS -> authorForMembership in followedPubkeys
                        PopularFilter.NON_FOLLOWS -> authorForMembership !in followedPubkeys
                    }
                }
                // Posts, never replies, as the relay picked them.
                FeedMode.CATCH_UP -> !note.isReply
                // Underrated is only people this account doesn't follow (iOS
                // filterFeedNotes; Logen 2026-11-06), in its web, or one hop
                // out where its reach allows (rationed below). Fails closed:
                // with no graph yet, nobody (LocalDvmFeeds says it's building).
                FeedMode.UNDERRATED -> !note.isReply && note.pubkey !in followedPubkeys &&
                    verdict(note).let { it == WebGate.Verdict.INSIDE || it == WebGate.Verdict.LOOSE }
                FeedMode.MEDIA -> note.mediaURLs.isNotEmpty()
                FeedMode.ARTICLES -> note.kind == LONG_FORM_KIND && longFormAdmits(note.pubkey)
                FeedMode.RECIPES -> note.kind == LONG_FORM_KIND && RecipeTopics.matches(note.tags) &&
                    !RecipeTopics.looksLikeTestPost(note.tags, note.content) &&
                    longFormAdmits(note.pubkey)
                // Polls are scoped like Articles: follows, or the Global trust rule.
                FeedMode.POLLS -> note.poll?.let { pollStatus.admits(it) } == true && longFormAdmits(note.pubkey)
                // Live streams are not notes; LiveFeedService supplies them.
                FeedMode.LIVE -> false
                // Listings are not notes; MarketplaceFeedService supplies them.
                FeedMode.MARKETPLACE -> false
                // Music is Wavlake, not notes.
                FeedMode.MUSIC -> false
                // HashtagsFeedViewModel supplies these, not the note list.
                FeedMode.HASHTAGS -> false
                // RelaysFeedViewModel reads the picked relays itself; the
                // note list never counts toward it.
                FeedMode.RELAYS -> false
                // GroupsFeedViewModel reads the chosen group relay itself.
                FeedMode.GROUPS -> false
                // ByPersonViewModel reads the local feed cache itself.
                FeedMode.BY_PERSON -> false
                // Reels are served by ReelsFeedService, not the note list.
                FeedMode.REELS -> false
            }
        }

        // Sort: the local DVM feeds by score (Catch Up's is created_at), newest
        // first on an equal score (iOS FeedFilterEngine), everything else chronological
        filtered = if (mode.isLocalDvm && popularNoteScores.isNotEmpty()) {
            filtered.sortedWith(compareByDescending<FeedNote> { popularNoteScores[it.id] ?: 0.0 }.thenByDescending { it.createdAt })
        } else {
            filtered.sortedByDescending { it.createdAt }
        }

        if ((mode == FeedMode.UNDERRATED && reach == WebGate.Reach.WEB_AND_LOOSE) || rankedLoose.isNotEmpty()) {
            filtered = WebGate.capLoose(filtered, ::verdict, author = { it.repostedBy ?: it.pubkey }, isReply = { it.isReply })
        }
        return filtered
    }

    /** [note] is hidden by a muted word, hashtag or thread, and isn't one of your own accounts' posts. */
    fun mutedFor(note: FeedNote, mutes: MuteRules, ownPubkeys: Set<String>): Boolean =
        !mutes.isEmpty && note.pubkey.lowercase() !in ownPubkeys && mutes.hides(note)

    /** [note] is hidden by a muted thread or hashtag (no Show), and isn't one of your own accounts' posts. */
    fun mutedBeyondWordsFor(note: FeedNote, mutes: MuteRules, ownPubkeys: Set<String>): Boolean =
        !mutes.isEmpty && note.pubkey.lowercase() !in ownPubkeys && mutes.hidesWithoutWords(note)

    /** [note] is hidden only by a muted word, and isn't one of your own accounts' posts. */
    fun mutedByWordOnlyFor(note: FeedNote, mutes: MuteRules, ownPubkeys: Set<String>): Boolean =
        !mutes.isEmpty && note.pubkey.lowercase() !in ownPubkeys && mutes.hidesByWordOnly(note)

    /** [signer] is one of the Discovery reach bar's people (the gate's sets are lowercase). */
    private fun isRanked(signer: String, ranked: Set<String>, rankedLoose: Set<String>): Boolean {
        if (ranked.isEmpty() && rankedLoose.isEmpty()) return false
        val key = signer.lowercase()
        return key in ranked || key in rankedLoose
    }

    /**
     * Each scored post's place in the Popular feed as shown, from #1. [ids] is
     * the shown order, already sorted by score, so the rank is the position
     * among scored posts: replies threaded under a post take no number, and a
     * narrower audience renumbers from #1. iOS: PopularRanking.ranks.
     */
    fun popularRanks(ids: List<String>, scores: Map<String, Double>): Map<String, Int> {
        val ranks = LinkedHashMap<String, Int>()
        for (id in ids) if (id in scores && id !in ranks) ranks[id] = ranks.size + 1
        return ranks
    }

    /**
     * Filter notes for the media gallery grid.
     */
    fun filterMediaNotes(
        notes: List<FeedNote>,
        blocked: Set<String>,
        wotPubkeys: Set<String>,
        isGlobalMedia: Boolean,
        globalRequiresTrust: Boolean = true,
        authorOf: (String) -> String? = { null },
        mutes: MuteRules = MuteRules.NONE,
        ownPubkeys: Set<String> = emptySet(),
    ): List<FeedNote> {
        var filtered = notes.filter { note ->
            if (involvesBlocked(note, blocked, authorOf)) return@filter false
            if (mutedFor(note, mutes, ownPubkeys)) return@filter false
            // Web-of-trust scoping applies only to Global media (matches iOS
            // FeedFilterEngine.filterMediaNotes). Following media is already scoped
            // to followed authors by the subscription, so it shows all media here —
            // gating it on wotPubkeys (often empty in Following mode) hid everything.
            // "Everyone" lifts it, as on iOS (#133). Fails closed like Global:
            // an empty web (not built yet) shows nobody's media, not everyone's.
            // Judged on the signer: a repost's reposter, never the author
            // its content names.
            if (isGlobalMedia && globalRequiresTrust && (note.repostedBy ?: note.pubkey) !in wotPubkeys) return@filter false
            if (note.mediaURLs.isEmpty()) return@filter false
            if (note.isNoise) return@filter false
            true
        }.sortedByDescending { it.createdAt }

        return filtered
    }

    /**
     * Detect parent/child note pairs for UI collapse opportunities.
     * Returns a set of note IDs whose parent is the immediately preceding note.
     */
    fun computeParentIsNext(filteredNotes: List<FeedNote>): Set<String> {
        val result = mutableSetOf<String>()
        for (i in 0 until filteredNotes.size - 1) {
            val note = filteredNotes[i]
            val next = filteredNotes[i + 1]
            if (note.parentEventId == next.id) {
                result.add(note.id)
            }
        }
        return result
    }

    /**
     * Normalize a relay URL for deduplication.
     * Strips scheme, trailing slashes, lowercases.
     */
    fun normalizeRelayKey(url: String): String =
        url.lowercase()
            .removePrefix("wss://")
            .removePrefix("ws://")
            .removePrefix("https://")
            .removePrefix("http://")
            .trimEnd('/')
}
