package com.nostrvault.ui.components

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.imageLoader
import com.nostrvault.data.model.ArticleMeta
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.MarketListing
import com.nostrvault.data.model.MessageLine
import com.nostrvault.data.model.MessageLinks
import com.nostrvault.data.model.MessageRef
import com.nostrvault.data.podcast.DiscoveredNostrShow
import com.nostrvault.data.podcast.PodcastDiscoveryEvent
import com.nostrvault.data.podcast.PodcastDiscoveryIndex
import com.nostrvault.data.podcast.PodcastDiscoveryKind
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastPlayback
import com.nostrvault.service.AppMessageCardSource
import com.nostrvault.service.MessageCardState
import com.nostrvault.service.MessageCards
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.navigation.CarriedEvent
import com.nostrvault.ui.navigation.DeepLinkTarget
import com.nostrvault.ui.navigation.PendingDeepLink
import com.nostrvault.ui.navigation.Screen
import com.nostrvault.ui.screens.audio.nostrPlayerId
import com.nostrvault.ui.screens.audio.nostrSongOf
import com.nostrvault.ui.screens.audio.toPlayerTrack
import com.nostrvault.ui.screens.feed.MarketListingSheet
import com.nostrvault.ui.theme.BorderStrong
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.util.CleanMode
import dagger.hilt.android.EntryPointAccessors
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.withContext

/** What a message card says and does. The words are the same on iPhone, Mac and web. */
internal object MessageCardText {
    const val TAP = "Tap to load"
    const val LOADING = "Loading…"
    const val NOT_YOURS = "Not on your relays"
    const val ASK_AUTHOR = "Look on the author's relays"
    const val NOT_AUTHORS = "Not on the author's relays"
    const val DELETED = "This post was deleted"
    const val NO_TEXT = "No text"

    /** Sealed kinds: what they hold is not text to show or a post to open. */
    private val SEALED = setOf(4, 13, 1059, 1060)

    /** A post's line: its title or name, else its first words. */
    fun of(note: FeedNote, profiles: Map<String, FeedProfile>): String {
        fun tag(name: String) = note.tags.firstOrNull { it.size >= 2 && it[0] == name }?.get(1)?.takeIf { it.isNotBlank() }
        val label = MessageLinks.kindLabel(note.kind)
        val text = tag("title") ?: tag("name")
            ?: listingOf(note)?.title
            // A list's content is its private half, and an app's own kind may hold anything.
            ?: note.content.takeUnless { note.kind in SEALED || label == "List" || label == "Listing" || label == "Nostr link" }
        return MessageLine.of(text.orEmpty(), profiles).ifEmpty { NO_TEXT }
    }

    /** The cover a filled card may show, if it is already on this device. */
    fun picture(note: FeedNote): String? = when {
        note.kind == LiveStream.KIND -> LiveStream.from(note)?.imageUrl
        note.kind in setOf(ArticleMeta.KIND, 30024) -> ArticleMeta.from(note)?.imageUrl
        // A song has its play button there.
        else -> null
    }

    /**
     * The name a card shows: the post's author, or before it is here whoever the link names. None for a post
     * that is [hidden], or for someone in [blocked] (a muted person is one of them).
     */
    fun author(ref: MessageRef, note: FeedNote?, hidden: String?, blocked: Set<String>, profiles: Map<String, FeedProfile>): String? =
        (note?.pubkey ?: ref.author)?.takeIf { hidden == null && !BlockedPeople.isBlocked(it, blocked) }
            ?.let { profiles[it]?.bestName }?.takeIf { it.isNotBlank() }

    /** What the card is called. A [hidden] post adds nothing to what the link itself says. */
    fun label(ref: MessageRef, note: FeedNote?, hidden: String?): String {
        if (note == null || hidden != null) return ref.label
        return (if (ref.kind == null) MessageLinks.kindLabel(note.kind) else ref.label) + if (ended(note)) " · Ended" else ""
    }

    fun ended(note: FeedNote): Boolean = LiveStream.from(note)?.let { !isOnNow(it) } == true

    /** The player's id for a song or a podcast episode; null for a post with nothing to play. */
    fun playerId(note: FeedNote): String? = nostrSongOf(note)?.let(::nostrPlayerId) ?: MessageEpisode.of(note, null)?.playerId

    /** Whether a card has a play button: a song or podcast, here or only linked. */
    fun plays(ref: MessageRef, note: FeedNote?): Boolean =
        if (note != null) playerId(note) != null else ref.label == "Song" || ref.label == "Podcast"

    fun opens(note: FeedNote): Boolean = note.kind !in SEALED
}

/** A podcast episode post as the player takes it. */
internal object MessageEpisode {
    private val KINDS = setOf(PodcastDiscoveryKind.PODSTR_EPISODE, PodcastDiscoveryKind.NATIVE_EPISODE)

    fun of(note: FeedNote, show: String?): PodcastEpisodeRef? {
        if (note.kind !in KINDS) return null
        val event = PodcastDiscoveryEvent(note.id, note.pubkey, note.createdAt.time / 1000, note.kind, note.tags, note.content)
        return PodcastDiscoveryIndex.episode(event)?.let { PodcastEpisodeRef.of(it, DiscoveredNostrShow(note.pubkey, title = show)) }
    }
}

private const val BLOCKED_TEXT = "Quote from someone you blocked"

private object MessageCardsHolder {
    @Volatile private var cards: MessageCards? = null

    fun of(context: Context): MessageCards = cards ?: synchronized(this) {
        cards ?: EntryPointAccessors.fromApplication(context.applicationContext, LiveEmbedEntryPoint::class.java).let {
            MessageCards(AppMessageCardSource(it.feedService(), it.nostrService()), CoroutineScope(SupervisorJob() + Dispatchers.Default))
        }.also { cards = it }
    }
}

/**
 * A post, article, stream, song or list linked in a message. Drawing it asks no
 * relay, no profile and no picture host: it fills in only when this device has
 * the post, else it waits for a tap ([MessageCards]). One height from the first
 * frame, whatever it says.
 */
@Composable
fun MessageCard(ref: MessageRef, profiles: Map<String, FeedProfile>) {
    val context = LocalContext.current
    val cards = remember(context) { MessageCardsHolder.of(context) }
    val feed = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, LiveEmbedEntryPoint::class.java).feedService()
    }
    val config by feed.configStore.config.collectAsState()
    val blocked = remember(feed, config) { feed.blockedHexForActiveAccount() }
    val muted = rememberFeedMuteCheck()
    val state by remember(ref, cards) { cards.state(ref) }.collectAsState()
    LaunchedEffect(ref, cards) { cards.lookOnDevice(ref) }
    val note = (state as? MessageCardState.Filled)?.note
    val playing by MusicPlayer.isPlaying.collectAsState()
    val current by MusicPlayer.current.collectAsState()
    // The play button of a song that isn't here yet loads it, then plays it.
    var playWhenHere by remember(ref) { mutableStateOf(false) }
    val hidden = when {
        note == null -> null
        !BlockedPeople.showsQuote(note.pubkey, note.kind, note.tags, blocked) -> BLOCKED_TEXT
        muted.hides(note) -> MUTED_POST_TEXT
        else -> null
    }
    var listing by remember { mutableStateOf<MarketListing?>(null) }
    val picture = note?.takeIf { hidden == null }?.let { rememberSavedPicture(it) }
    LaunchedEffect(state) {
        if (state == MessageCardState.Loading || state == MessageCardState.LoadingFromAuthor) return@LaunchedEffect
        if (playWhenHere && note != null && hidden == null && MessageCardText.playerId(note) != null) openMessagePost(note, profiles)
        // Not found: one that comes in later by itself doesn't start playing.
        playWhenHere = false
    }
    MessageCardView(
        ref = ref,
        state = state,
        profiles = profiles,
        playing = playing && note != null && current?.id == remember(note) { MessageCardText.playerId(note) },
        blocked = blocked,
        hidden = hidden,
        picture = picture,
        onLoad = { playWhenHere = MessageCardText.plays(ref, null); cards.load(ref) },
        onLoadFromAuthor = { playWhenHere = MessageCardText.plays(ref, null); cards.loadFromAuthor(ref) },
        onOpen = { post -> listingOf(post)?.let { listing = it } ?: openMessagePost(post, profiles) },
    )
    listing?.let {
        MarketListingSheet(it, profiles[it.pubkey], onOpenSeller = null, onEventInfo = null, onDismiss = { listing = null })
    }
}

/** [MessageCard]'s drawing. It is given everything it shows, so it has nothing to ask for. */
@Composable
internal fun MessageCardView(
    ref: MessageRef,
    state: MessageCardState,
    profiles: Map<String, FeedProfile>,
    blocked: Set<String>,
    hidden: String? = null,
    picture: ImageBitmap? = null,
    playing: Boolean = false,
    onLoad: () -> Unit,
    onLoadFromAuthor: () -> Unit,
    onOpen: (FeedNote) -> Unit,
) {
    val note = (state as? MessageCardState.Filled)?.note
    val ended = remember(note) { note != null && MessageCardText.ended(note) }
    val author = MessageCardText.author(ref, note, hidden, blocked, profiles)
    val label = remember(ref, note, hidden) { MessageCardText.label(ref, note, hidden) } + (author?.let { " · $it" } ?: "")
    val text = when (state) {
        MessageCardState.TapToLoad -> MessageCardText.TAP
        MessageCardState.Loading, MessageCardState.LoadingFromAuthor -> MessageCardText.LOADING
        MessageCardState.NotOnYourRelays -> MessageCardText.NOT_YOURS
        MessageCardState.NotOnAuthorsRelays -> MessageCardText.NOT_AUTHORS
        MessageCardState.Deleted -> MessageCardText.DELETED
        is MessageCardState.Filled -> hidden ?: remember(state.note, profiles, CleanMode.enabled) {
            CleanMode.shown(MessageCardText.of(state.note, profiles))
        }
    }
    val tap: (() -> Unit)? = when {
        state == MessageCardState.TapToLoad -> onLoad
        note != null && hidden != BLOCKED_TEXT && !ended && MessageCardText.opens(note) -> ({ onOpen(note) })
        else -> null
    }
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(1.dp, BorderStrong),
        modifier = Modifier.fillMaxWidth(),
    ) {
        Box(if (tap != null) Modifier.tapNotHold(tap) else Modifier) {
            CardSpace(SHAPE, Modifier.padding(PADDING)) {
                Row {
                    Column(Modifier.weight(1f)) {
                        CardText(label, SHAPE.lines[0], color = SecondaryText)
                        Spacer(Modifier.height(SHAPE.spacing))
                        CardText(
                            text, SHAPE.lines[1],
                            color = if (note != null && hidden == null) PrimaryText else SecondaryText,
                            maxLines = if (state == MessageCardState.NotOnYourRelays) 1 else 2,
                        )
                    }
                    if (tap != null && hidden == null && remember(ref, note) { MessageCardText.plays(ref, note) }) {
                        Spacer(Modifier.width(PADDING))
                        Box(Modifier.height(SHAPE.minHeight), contentAlignment = Alignment.Center) { MessagePlayIcon(playing) }
                    } else if (picture != null) {
                        Spacer(Modifier.width(PADDING))
                        Image(
                            picture, contentDescription = null, contentScale = ContentScale.Crop,
                            modifier = Modifier.size(SHAPE.minHeight).clip(RoundedCornerShape(6.dp)),
                        )
                    }
                }
            }
            if (state == MessageCardState.NotOnYourRelays && ref.author != null) {
                // Its own button, over the card's second line of text.
                Box(
                    contentAlignment = Alignment.BottomStart,
                    modifier = Modifier.align(Alignment.BottomStart).fillMaxWidth().height(BUTTON_HEIGHT)
                        .tapNotHold(onLoadFromAuthor).padding(horizontal = PADDING, vertical = PADDING),
                ) {
                    CardText(
                        MessageCardText.ASK_AUTHOR, SHAPE.lines[1].copy(weight = FontWeight.SemiBold),
                        color = LocalNostrVaultColors.current.primary, maxLines = 1,
                    )
                }
            }
        }
    }
}

private val PADDING = 10.dp
private val BUTTON_HEIGHT = 40.dp

/** What it is and who wrote it, over two lines. */
private val SHAPE = CardShape(
    minHeight = 52.dp,
    spacing = 2.dp,
    lines = listOf(
        CardShape.Line(12.sp, 16.sp, FontWeight.SemiBold),
        CardShape.Line(14.sp, 19.sp, count = 2),
    ),
)

private fun listingOf(note: FeedNote): MarketListing? =
    MarketListing.parse(note.id, note.pubkey, note.kind, note.content, note.createdAt.time / 1000, note.tags)

private fun isOnNow(stream: LiveStream): Boolean =
    stream.isPlayableLive && stream.isOnAirAt(System.currentTimeMillis() / 1000)

/** Opens a filled card: a stream, a song or a podcast episode plays, an article opens in the reader, anything else as a post. */
private fun openMessagePost(note: FeedNote, profiles: Map<String, FeedProfile>) {
    LiveStream.from(note)?.let { return LiveStreamRouter.open(it) }
    nostrSongOf(note)?.let { song ->
        val artist = song.artist ?: profiles[song.pubkey]?.bestName ?: "Nostr"
        if (MusicPlayer.current.value?.id == nostrPlayerId(song)) MusicPlayer.togglePlayPause()
        else MusicPlayer.playTracks(listOf(song.toPlayerTrack(artist)), 0)
        return
    }
    MessageEpisode.of(note, profiles[note.pubkey]?.bestName)?.let { return PodcastPlayback.toggle(it) }
    val article = note.kind == ArticleMeta.KIND || note.kind == 30024
    PendingDeepLink.post(
        DeepLinkTarget(
            route = if (article) Screen.ArticleReader.createRoute(note.id) else Screen.NoteDetail.createRoute(note.id),
            // The screen starts from this copy instead of fetching it.
            seedNote = CarriedEvent(note.id, note.pubkey, note.createdAt.time / 1000, note.kind, note.tags, note.content),
        ),
    )
}

/** [note]'s cover when the image cache already has it, read from its file; never fetched. */
@Composable
private fun rememberSavedPicture(note: FeedNote): ImageBitmap? {
    val context = LocalContext.current
    val picture by produceState<ImageBitmap?>(null, note.id) {
        value = withContext(Dispatchers.IO) {
            MessageCardText.picture(note)?.let { runCatching { savedPicture(context, it) }.getOrNull() }
        }?.asImageBitmap()
    }
    return picture
}

@OptIn(coil.annotation.ExperimentalCoilApi::class)
private fun savedPicture(context: Context, url: String): Bitmap? =
    context.imageLoader.diskCache?.openSnapshot(url)?.use { saved ->
        val path = saved.data.toFile().path
        val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
        BitmapFactory.decodeFile(path, size)
        var sample = 1
        while (minOf(size.outWidth, size.outHeight) / (sample * 2) >= PICTURE_PX) sample *= 2
        BitmapFactory.decodeFile(path, BitmapFactory.Options().apply { inSampleSize = sample })
    }

private const val PICTURE_PX = 156
