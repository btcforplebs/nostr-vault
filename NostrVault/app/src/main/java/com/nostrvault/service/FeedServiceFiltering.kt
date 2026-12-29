package com.nostrvault.service

import com.nostrvault.data.model.*
import com.nostrvault.relay.HavenConfig
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.serialization.json.*

    /** The Following / Global scope for Articles, Recipes and Polls; null elsewhere. */
    internal fun FeedService.longFormScope(): MediaFeedMode? = when (_feedMode.value) {
        FeedMode.ARTICLES -> _articlesFeedMode.value
        FeedMode.RECIPES -> _recipesFeedMode.value
        FeedMode.POLLS -> _pollsFeedMode.value
        else -> null
    }

    internal fun FeedService.doRecomputeFilteredNotes() {
        val config = configStore.config.value
        // Memoized per block list: decoding every blocked npub over JNI on
        // each recompute was wasted work (Feed perf review #8).
        val blockedPubkeys = blockedHexForActiveAccount()

        val all = filterForCurrentFeed(_notes.value, config, blockedPubkeys)
        // Underrated shows the first pages asked for (50 at a time); others whole.
        dvmFilteredTotal = all.size
        _filteredNotes.value = firstPages(all)
        _filteredMediaNotes.value = filterForMediaGrid(_notes.value, config, blockedPubkeys)

        _parentIsNextNote.value = feedFilterEngine.computeParentIsNext(_filteredNotes.value)
        filterPasses.update { it + 1 }
    }

    /** The pages of [all] asked for so far, on a feed that pages; the whole list elsewhere. */
    internal fun FeedService.firstPages(all: List<FeedNote>): List<FeedNote> {
        val shown = LocalDvmFeeds.shownCount(all.size, dvmRevealed, LocalDvmFeeds.pageSize(_feedMode.value))
        return if (shown < all.size) all.take(shown) else all
    }

    /** The Media grid's own filter. */
    internal fun FeedService.filterForMediaGrid(
        notes: List<FeedNote>,
        config: HavenConfig,
        blockedPubkeys: Set<String>,
    ): List<FeedNote> {
        // Following media for nobody shows nothing. The note list outlives a
        // scope switch, so Global's media would otherwise stay on the grid.
        if (_mediaFeedMode.value == MediaFeedMode.FOLLOWING && _followedPubkeys.value.isEmpty()) return emptyList()
        return feedFilterEngine.filterMediaNotes(
            notes = notes,
            blocked = blockedPubkeys,
            wotPubkeys = myWeb(),
            isGlobalMedia = _mediaFeedMode.value == MediaFeedMode.GLOBAL,
            globalRequiresTrust = !config.globalShowsEveryone,
            authorOf = ::authorOf,
            mutes = config.muteRulesForActiveAccount(),
            ownPubkeys = deviceAccountHexes(),
        )
    }

    internal fun FeedService.filterForCurrentFeed(
        notes: List<FeedNote>,
        config: HavenConfig,
        blockedPubkeys: Set<String>,
    ): List<FeedNote> = feedFilterEngine.filterFeedNotes(
        notes = notes,
        mode = _feedMode.value,
        blocked = blockedPubkeys,
        showReposts = configStore.config.value.showReposts,
        showReplies = configStore.config.value.showReplies,
        followedPubkeys = feedAuthorSet(),
        wotPubkeys = myWeb(),
        popularFilter = _popularFilter.value,
        popularNoteScores = _popularNoteScores.value,
        globalLanguages = config.globalFeedLanguages.toSet(),
        globalRequiresTrust = !config.globalShowsEveryone,
        longFormGlobal = longFormScope() == MediaFeedMode.GLOBAL,
        pollStatus = _pollStatusFilter.value,
        languageOf = ::languageOf,
        authorOf = ::authorOf,
        loosePubkeys = _wotLoosePubkeys.value,
        reach = currentFeedReach(),
        ownPubkeys = deviceAccountHexes(),
        whitelist = feedWhitelist(),
        discovery = discoveryReach.admitted,
        mutes = config.muteRulesForActiveAccount(),
    )

    /** The saved web plus your follows, so Global shows a new follow at once. */
    internal fun FeedService.myWeb(): Set<String> =
        com.nostrvault.util.PublicKeyRegistry.withoutPublic(TrustMap.web(_wotPubkeys.value, feedAuthorSet())) { ownAccountHexes() }

    /** Author of a note the feed has loaded, for the blocked-person check. */
    internal fun FeedService.authorOf(id: String): String? = findNote(id)?.pubkey

    private fun FeedService.languageOf(note: FeedNote): String? {
        noteLanguageCache[note.id]?.let { return it.ifEmpty { null } }
        // Bounded well above the feed cap; a reset just re-detects.
        if (noteLanguageCache.size > 4000) noteLanguageCache.clear()
        val detected = FeedLanguageDetector.detect(FeedLanguageDetector.text(note.content, note.kind))
        noteLanguageCache[note.id] = detected ?: ""
        return detected
    }

    internal fun FeedService.isGlobalLikeMode(): Boolean =
        _feedMode.value == FeedMode.GLOBAL ||
            (_feedMode.value == FeedMode.MEDIA && _mediaFeedMode.value == MediaFeedMode.GLOBAL) ||
            longFormScope() == MediaFeedMode.GLOBAL

    /**
     * Articles and Recipes ask for follows on Following, and for the trust
     * graph on Global (capped at 500 like Media); Everyone asks for anyone.
     */
    internal fun FeedService.appendLongFormAuthors(sb: StringBuilder, relayUrl: String) {
        val authors = when (longFormScope()) {
            MediaFeedMode.FOLLOWING -> followAuthors(relayUrl).take(500)
            MediaFeedMode.GLOBAL ->
                if (configStore.config.value.globalShowsEveryone) emptyList()
                else _wotPubkeys.value.take(500).toList()
            null -> emptyList()
        }
        if (authors.isNotEmpty()) {
            sb.append(",\"authors\":[${authors.joinToString(",") { "\"$it\"" }}]")
        }
    }
