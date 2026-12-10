package com.nostrvault.widget

import android.content.Context
import android.util.Log
import androidx.glance.appwidget.updateAll
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.FeedMode
import com.nostrvault.data.model.FeedNote
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.DMService
import com.nostrvault.service.FeedService
import com.nostrvault.service.MediaCacheService
import com.nostrvault.service.NostrService
import com.nostrvault.service.ZapsToday
import com.nostrvault.service.ZapsTodayCounter
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.flow.collectLatest
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.flow
import kotlinx.coroutines.flow.onEach
import kotlinx.coroutines.flow.debounce
import kotlinx.coroutines.flow.flowOn
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import java.io.File
import java.io.FileInputStream
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Keeps the widget snapshot current while the app is alive.
 *
 * A widget cannot fetch anything itself — it draws once from whatever is on
 * disk — so the app is responsible for leaving behind numbers that were true
 * recently, and the widgets print how old they are rather than implying they
 * are live.
 *
 * The relay half is published separately by the foreground service (see
 * [publishRelayStats]), because that keeps running when the activity is gone
 * and it is the half that changes on its own.
 */
@Singleton
class WidgetPublisher @Inject constructor(
    @ApplicationContext private val context: Context,
    private val feedService: FeedService,
    private val dmService: DMService,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val mediaCache: MediaCacheService,
    private val zapsTodayCounter: ZapsTodayCounter,
) {
    companion object {
        private const val TAG = "WidgetPublisher"
        private const val FEED_ITEMS = 10

        /**
         * Relay stats, published from wherever the relay is running — the
         * foreground service has no Hilt graph, so this is a plain function on
         * the store rather than an injected dependency.
         */
        suspend fun publishRelayStats(context: Context) {
            val changed = WidgetSnapshotStore.update(context) {
                it.copy(
                    relay = VaultSnapshot.RelayStats(
                        running = RelayForegroundService.relayStatus.value ==
                            RelayForegroundService.RelayStatus.RUNNING,
                        eventsStored = WidgetFeedRules.eventsStored(
                            fresh = RelayForegroundService.eventsStored.value,
                            previous = it.relay.eventsStored,
                        ),
                        connections = RelayForegroundService.connections.value,
                    )
                )
            }
            if (changed) redraw(context)
        }

        /**
         * Publishes the relay half every time the relay starts or stops, for
         * as long as [scope] (the app's) lives. The service's own 30 s tick
         * runs only while the relay is up, so on its own a stop never
         * reached the widgets and they went on saying "live".
         */
        fun watchRelay(context: Context, scope: CoroutineScope) {
            val app = context.applicationContext
            // A file write and a redraw: off the main thread.
            scope.launch(Dispatchers.IO) {
                RelayForegroundService.relayStatus.collect { publishRelayStats(app) }
            }
        }

        internal suspend fun redraw(context: Context) {
            runCatching {
                VaultPulseWidget().updateAll(context)
                VaultGlanceWidget().updateAll(context)
                FeedWidget().updateAll(context)
                MosaicWidget().updateAll(context)
                // The DMs tile carries the unread badge.
                QuickActionsWidget().updateAll(context)
                LiveNowWidget().updateAll(context)
                OnThisDayWidget().updateAll(context)
            }.onFailure { Log.w(TAG, "widget redraw failed: ${it.message}") }
        }
    }

    /**
     * The Following feed's authors (your follows plus you), or null while the
     * follow list has not loaded; and whether Following is the feed open.
     */
    private data class Following(val authors: Set<String>?, val open: Boolean)

    /** Mentions of [account] read from your relay's inbox. See [watchInboxMentions]. */
    private data class InboxMentions(val account: String, val notes: List<VaultSnapshot.SnapshotNote>)

    private val inboxMentions = MutableStateFlow(InboxMentions("", emptyList()))

    /** One publish: the snapshot minus what is merged with the file, plus the feed parts. */
    private data class Fresh(val snapshot: VaultSnapshot, val me: String, val feed: List<VaultSnapshot.SnapshotNote>, val following: Following)

    /**
     * Collect while [scope] lives. Debounced: the feed changes far faster than
     * a home screen is looked at, and every publish is a file write plus a
     * redraw of every installed widget.
     */
    fun start(scope: CoroutineScope) {
        scope.watchZapsToday()
        scope.watchInboxMentions()
        val following = combine(
            feedService.followedPubkeys,
            feedService.followListIsKnown,
            feedService.feedMode,
        ) { follows, known, mode ->
            // An empty list before it is known is "not loaded", not "follows nobody".
            Following(
                authors = if (follows.isNotEmpty() || known) feedService.feedAuthorSet() else null,
                open = mode == FeedMode.FOLLOWING,
            )
        }
        // On IO through to the write: [scope] is the activity's, and the
        // collect below reads, encodes and writes the snapshot file after
        // every settled feed change, a return to the app included.
        scope.launch(Dispatchers.IO) {
            combine(
                feedService.notes,
                dmService.totalUnreadCountFlow,
                nostrService.profiles,
                following,
                inboxMentions,
            ) { notes, unread, profiles, follow, inbox ->
                val me = configStore.activeAccountHexPubkey.value
                fun named(n: VaultSnapshot.SnapshotNote) = profiles[n.author]?.let { p ->
                    n.copy(displayName = p.bestName, authorPicture = p.pictureURL?.takeIf { it.isNotBlank() })
                } ?: n
                fun snap(note: FeedNote) = named(
                    VaultSnapshot.SnapshotNote(
                        id = note.id,
                        author = note.pubkey,
                        displayName = note.pubkey.take(8),
                        // Trimmed here rather than at draw time: the snapshot
                        // is a file the widgets re-read.
                        text = WidgetFeedRules.lineText(note.content),
                        createdAt = note.createdAt.time,
                    )
                )
                Fresh(
                    snapshot = VaultSnapshot(
                        // Mentions keep replies: a reply to your note is the
                        // most common way someone mentions you at all. The
                        // open feed holds only some of them (Following: only
                        // your follows'), so your inbox is read as well.
                        mentions = WidgetFeedRules.mentions(
                            fromFeed = notes.take(40).filter { isMentionOf(me, it.pubkey, it.tags) }.map(::snap),
                            fromInbox = if (inbox.account == me) inbox.notes.map(::named) else emptyList(),
                        ),
                        unreadDMs = unread,
                    ),
                    me = me,
                    feed = follow.authors?.let { WidgetFeedRules.followingNotes(notes, it).map(::snap) }.orEmpty(),
                    following = follow,
                )
            }
                .debounce(2_000)
                // Media is a directory listing plus a header read per tile —
                // disk work that has no business on the main thread.
                .map { it.copy(snapshot = it.snapshot.copy(media = mediaTiles(feedService.notes.value))) }
                .flowOn(Dispatchers.IO)
                .collect { fresh ->
                    val changed = WidgetSnapshotStore.update(context) { current ->
                        // Keep the relay half (the service writes it), the
                        // zap count (its own collector below), and Live now /
                        // On this day (HomeWidgetRefresher).
                        fresh.snapshot.copy(
                            feed = WidgetFeedRules.feed(
                                fresh.feed,
                                fresh.following.authors,
                                fresh.following.open,
                                previous = if (current.feedAccount == fresh.me) current.feed else emptyList(),
                            ),
                            feedAccount = fresh.me,
                            relay = current.relay,
                            zapsToday = current.zapsToday,
                            live = current.live,
                            onThisDay = current.onThisDay,
                        )
                    }
                    if (changed) redraw(context)
                }
        }
    }

    /**
     * Mentions of you from your relay's inbox, read again whenever something
     * lands there or the account changes: the open feed only holds mentions
     * by whoever that feed shows. A read that gets no answer leaves the last
     * one in place.
     */
    private fun CoroutineScope.watchInboxMentions() = launch(Dispatchers.IO) {
        combine(RelayForegroundService.inboxActivityTick, configStore.activeAccountHexPubkey) { _, me -> me }
            .onEach { me -> if (inboxMentions.value.account != me) inboxMentions.value = InboxMentions(me, emptyList()) }
            .debounce(3_000)
            .collectLatest { me ->
                if (me.isEmpty()) return@collectLatest
                val config = configStore.config.value
                val relays = listOfNotNull(config.localInboxURL, config.nostrURL).distinct()
                if (relays.isEmpty()) return@collectLatest
                val filter = """{"kinds":[1],"#p":["$me"],"limit":${WidgetFeedRules.INBOX_LIMIT}}"""
                var answered = false
                val events = nostrService.queryRawEvents(listOf(filter), relays, onAnswered = { answered = true })
                if (!answered && events.isEmpty()) return@collectLatest
                val blocked = config.blockedForActiveAccount().mapNotNull { nostrService.npubToHex(it) }.toSet()
                val notes = WidgetFeedRules.inboxMentions(events.filter { HavenBridge.verifyEvent(it.toString()) }, me, blocked)
                // Only onto the account it was read for.
                if (configStore.activeAccountHexPubkey.value == me) inboxMentions.value = InboxMentions(me, notes)
            }
    }

    /**
     * Zaps today, counted again whenever something lands in your relay's
     * inbox, the account changes, or the day turns over; the settle delay
     * folds a burst of arrivals into one count. Before any count, a change
     * of account or day puts a 0 in place at once ([VaultSnapshot.ZapCount.heldFor]),
     * so the widget never shows another account's or yesterday's number,
     * even when the relay can't answer. A count it can't get leaves that in place.
     */
    private fun CoroutineScope.watchZapsToday() = launch(Dispatchers.IO) {
        combine(
            RelayForegroundService.inboxActivityTick,
            configStore.activeAccountHexPubkey,
            midnights(),
        ) { _, me, _ -> me }
            .onEach { me ->
                val todayStart = ZapsToday.startOfDay(System.currentTimeMillis())
                val changed = WidgetSnapshotStore.update(context) {
                    it.copy(zapsToday = it.zapsToday.heldFor(me, todayStart))
                }
                if (changed) redraw(context)
            }
            .debounce(3_000)
            .collectLatest { me ->
                val now = System.currentTimeMillis()
                val count = zapsTodayCounter.count(me, now) ?: return@collectLatest
                val today = VaultSnapshot.ZapCount(account = me, dayStart = ZapsToday.startOfDay(now), count = count)
                // Only onto the account and day it was counted for: the
                // store is synchronized, so a switch can't slip in between.
                val changed = WidgetSnapshotStore.update(context) { it.copy(zapsToday = it.zapsToday.accept(today)) }
                if (changed) redraw(context)
            }
    }

    /** Now, then each local midnight (a second after, so the new day has begun). */
    private fun midnights() = flow {
        while (true) {
            emit(Unit)
            val now = System.currentTimeMillis()
            delay(ZapsToday.nextStartOfDay(now) * 1_000 - now + 1_000)
        }
    }

    /**
     * Mosaic's tiles, newest first (iOS NVWidgetBridge.mediaTiles).
     *
     * Blossom first — those are the blobs actually on your relay, which is
     * what the widget claims to show — read straight off disk rather than
     * through the Media tab's view model, so a user who has never opened that
     * tab still gets a grid. Media from your own recent notes fills in behind,
     * deduped by blob hash because your uploads normally appear in both.
     */
    private fun mediaTiles(recent: List<FeedNote>): List<VaultSnapshot.MediaTile> {
        val tiles = mutableListOf<VaultSnapshot.MediaTile>()
        val seen = mutableSetOf<String>()

        val config = configStore.config.value
        val blossomDir = config.relayDataDir?.let { File(it, config.blossomPath) }
        val blobs = blossomDir?.listFiles()
            ?.filter { f ->
                f.isFile && f.nameWithoutExtension.let { n -> n.length == 64 && n.all { it in "0123456789abcdef" } }
            }
            // Timestamps read once; a live lastModified() sort throws if a
            // blob changes mid-sort.
            ?.map { it to it.lastModified() }
            ?.sortedByDescending { it.second }
            ?.map { it.first }
            .orEmpty()
        for (file in blobs) {
            val kind = sniff(file)
            // Audio and documents have nothing to draw.
            if (kind == MediaKind.OTHER) continue
            val hash = file.nameWithoutExtension
            if (!seen.add(hash)) continue
            tiles += VaultSnapshot.MediaTile(id = hash, url = hash, localPath = file.absolutePath, kind = kind)
            if (tiles.size >= MosaicGrid.MAX_TILES) return tiles
        }

        val me = configStore.activeAccountHexPubkey.value
        if (me.isEmpty()) return tiles
        for (note in recent.take(40)) {
            if (note.pubkey != me) continue
            for (url in note.mediaURLs) {
                val hash = BLOSSOM_HASH.find(url)?.value
                if (!seen.add(hash ?: url)) continue
                val local = runCatching { mediaCache.localFileUrl(url) }.getOrNull()
                tiles += VaultSnapshot.MediaTile(
                    id = hash ?: (note.id + url),
                    url = url,
                    localPath = local?.absolutePath,
                    // Note media carries no sniffed type unless the bytes are
                    // here; the chips would rather show it under All only than
                    // mislabel it.
                    kind = local?.let { sniff(it) },
                )
                if (tiles.size >= MosaicGrid.MAX_TILES) return tiles
            }
        }
        return tiles
    }

    private fun sniff(file: File): MediaKind? = runCatching {
        val header = ByteArray(12)
        val n = FileInputStream(file).use { it.read(header) }
        if (n < 4) null else MediaKind.fromHeader(header)
    }.getOrNull()
}

private val BLOSSOM_HASH = Regex("[0-9a-f]{64}")
