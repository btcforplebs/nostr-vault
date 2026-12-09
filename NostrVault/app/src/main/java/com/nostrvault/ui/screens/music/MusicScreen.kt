package com.nostrvault.ui.screens.music

import androidx.compose.foundation.clickable
import androidx.compose.foundation.background
import androidx.compose.foundation.gestures.animateScrollBy
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyRow
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.foundation.lazy.rememberLazyListState
import androidx.activity.compose.BackHandler
import com.nostrvault.data.music.WavlakeAlbum
import com.nostrvault.data.music.WavlakeArtist
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.music.WavlakeApi
import com.nostrvault.data.music.WavlakeBlockFilter
import com.nostrvault.data.music.WavlakeSearchResult
import com.nostrvault.data.music.WavlakeTrack
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow

/**
 * What a song can lead to outside the music screen: a post sharing it, or
 * the artist's Nostr profile (which carries Follow and Zap).
 */
data class MusicActions(
    val onShare: (String) -> Unit,
    val onOpenProfile: (String) -> Unit,
    val npubToHex: (String) -> String?,
    /** Who you follow, for the toolbar's "Artists you follow". */
    val followedPubkeys: () -> Set<String> = { emptySet() },
    /**
     * Who you block, so their music stays out of the feed. A flow, so
     * blocking an artist clears them as you block.
     */
    val blockedPubkeys: StateFlow<Set<String>> = MutableStateFlow(emptySet()),
)

/** "3:05", "1:10:00": the player clock shared with video. */
fun formatTime(sec: Long): String = com.nostrvault.ui.components.VideoPlayerControls.clock(sec * 1000)

/**
 * The Music feed: Wavlake's trending tracks, and search across songs, albums
 * and artists. Tapping a song plays it and queues the rest of the list after
 * it; the mini player keeps going while you browse. An album or artist opens
 * as a page over the list (Back returns). iOS: MusicBrowserView.
 */
@Composable
fun MusicScreen(actions: MusicActions, contentPadding: PaddingValues) {
    var query by remember { mutableStateOf("") }
    val musicScope by MusicFeedState.scope.collectAsState()
    val window by MusicFeedState.trendingWindow.collectAsState()
    val recentArtists by MusicFeedState.recentArtists.collectAsState()
    val picks by MusicFeedState.picks.collectAsState()
    var results by remember { mutableStateOf<List<WavlakeSearchResult>>(emptyList()) }
    /** Search keeps its own spinner and message, so a search and the toolbar choice's load don't trip each other. */
    var loading by remember { mutableStateOf(false) }
    var error by remember { mutableStateOf<String?>(null) }
    var listingLoading by remember { mutableStateOf(false) }
    // What the toolbar's current choice shows, kept between opens.
    val listings by MusicFeedState.listings.collectAsState()
    val listing = listings[MusicFeedState.listingKey(musicScope, window)] ?: MusicFeedState.Listing()
    /** The songs for the toolbar's current choice. */
    val trending = listing.tracks
    /** Following: the artists found, shown above their songs. */
    val followedArtists = listing.artists
    val current by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    val path by MusicFeedState.path.collectAsState()
    val blocked by actions.blockedPubkeys.collectAsState()
    // Artist ids known to belong to a blocked key; Wavlake names a key only
    // on an artist's own page, so this is what catches their songs elsewhere.
    val blockedArtists = remember(blocked, recentArtists) {
        WavlakeBlockFilter.blockedArtistIds(MusicFeedState.knownArtists(), blocked, actions.npubToHex)
    }
    // An artist picked in the toolbar shows as a page under the search field.
    val scopeArtist = (musicScope as? MusicScope.Artist)?.artist
    val pageIsScope = path.isEmpty() && scopeArtist != null && query.isBlank()
    val page = path.lastOrNull() ?: if (pageIsScope) MusicPage.Artist(scopeArtist!!) else null
    val listState = rememberLazyListState()

    DisposableEffect(Unit) {
        MusicFeedState.isVisible = true
        onDispose { MusicFeedState.isVisible = false }
    }
    BackHandler(enabled = page != null) {
        if (pageIsScope) MusicFeedState.setScope(MusicScope.Trending) else MusicFeedState.goBack()
    }
    // A toolbar pick replaces whatever search was showing.
    LaunchedEffect(picks) { if (picks > 0) query = "" }
    // Opening or leaving a page starts it at its top.
    LaunchedEffect(page) { listState.scrollToItem(0) }

    var loadAttempt by remember { mutableStateOf(0) }
    // Loads whatever the toolbar picked: trending for the window, or the
    // Wavlake artists you follow; kept answers first, Wavlake only when
    // stale (MusicFeedState.loadListing). An artist page loads itself.
    LaunchedEffect(musicScope, window, loadAttempt) {
        listingLoading = true
        try {
            MusicFeedState.loadListing(actions.followedPubkeys, actions.npubToHex, actions.blockedPubkeys.value)
        } finally {
            listingLoading = false
        }
    }

    // Search once typing pauses, so each keystroke isn't a request.
    LaunchedEffect(query) {
        val term = query.trim()
        if (term.isEmpty()) { results = emptyList(); error = null; loading = false; return@LaunchedEffect }
        delay(400)
        loading = true; error = null
        val found = runCatching { WavlakeApi.search(term) }.getOrDefault(emptyList())
        results = found
        loading = false
        if (found.isEmpty()) error = "No music found for \"$term\"."
    }

    // The open page's contents, loaded when it opens (cached for Back and forth).
    var artistPage by remember(page) { mutableStateOf<MusicFeedState.ArtistPage?>(null) }
    var albumPage by remember(page) { mutableStateOf<MusicFeedState.AlbumPage?>(null) }
    var pageLoading by remember(page) { mutableStateOf(page != null) }
    var pageAttempt by remember(page) { mutableStateOf(0) }
    LaunchedEffect(page, pageAttempt) {
        when (page) {
            is MusicPage.Artist -> { pageLoading = true; artistPage = MusicFeedState.artistPage(page.artist.id); pageLoading = false }
            is MusicPage.Album -> { pageLoading = true; albumPage = MusicFeedState.albumPage(page.album.id); pageLoading = false }
            null -> Unit
        }
    }

    // The song a feed card opened this artist's page for: tinted and
    // scrolled to once the page's songs are in. A card tapped while the
    // page already shows asks again through the same flow.
    var highlightedId by remember(page) { mutableStateOf<String?>(null) }
    val highlightRequest by MusicFeedState.highlight.collectAsState()
    LaunchedEffect(page, artistPage, highlightRequest) {
        val artist = (page as? MusicPage.Artist)?.artist ?: return@LaunchedEffect
        val songs = artistPage?.tracks ?: return@LaunchedEffect
        val id = MusicFeedState.highlightFor(artist.id) ?: return@LaunchedEffect
        val index = songs.indexOfFirst { it.id == id }
        if (index < 0) { MusicFeedState.clearHighlight(artist.id); return@LaunchedEffect }
        highlightedId = id
        // After the page's own jump to its top, and once its rows are laid out.
        withFrameNanos { }
        val target = MusicArtistRows.songItemIndex(
            index, hasSearch = pageIsScope, hasAlbums = artistPage?.albums.orEmpty().isNotEmpty(),
        )
        listState.scrollToItem(target)
        // Roughly centred, as iOS does, rather than pinned under the top bar.
        listState.animateScrollBy(-listState.layoutInfo.viewportSize.height / 3f)
        // Taken once: going back and returning later shows the page plain.
        MusicFeedState.clearHighlight(artist.id)
    }

    // Nothing by a blocked artist shows: not their songs, their albums, their
    // artist tiles, nor their search rows. Wavlake keeps it all, so an unblock
    // shows them again.
    val shownResults = remember(results, blocked, blockedArtists) {
        WavlakeBlockFilter.results(results, blocked, blockedArtists, actions.npubToHex)
    }
    val shownTrending = remember(trending, blocked, blockedArtists) {
        WavlakeBlockFilter.tracks(trending, blocked, blockedArtists, actions.npubToHex)
    }
    val shownRecents = remember(recentArtists, blocked, blockedArtists) {
        WavlakeBlockFilter.artists(recentArtists, blocked, blockedArtists, actions.npubToHex)
    }
    val shownFollowed = remember(followedArtists, blocked, blockedArtists) {
        WavlakeBlockFilter.artists(followedArtists, blocked, blockedArtists, actions.npubToHex)
    }
    val tracksOf: List<WavlakeTrack> = when {
        query.isNotBlank() -> shownResults.filterIsInstance<WavlakeSearchResult.Track>().map { it.track }
        else -> shownTrending
    }
    val collections = if (query.isNotBlank()) shownResults.filter { it !is WavlakeSearchResult.Track } else emptyList()
    val accent = LocalNostrVaultColors.current.primary

    LazyColumn(
        state = listState,
        contentPadding = PaddingValues(
            start = 16.dp, end = 16.dp,
            top = contentPadding.calculateTopPadding() + 8.dp,
            bottom = contentPadding.calculateBottomPadding() + 140.dp,
        ),
        verticalArrangement = Arrangement.spacedBy(4.dp),
    ) {
        when (page) {
            is MusicPage.Artist -> {
                val shown = artistPage?.artist?.let { found ->
                    found.copy(artUrl = found.artUrl ?: page.artist.artUrl, npub = found.npub ?: page.artist.npub)
                } ?: page.artist
                val songs = artistPage?.tracks.orEmpty()
                val albums = artistPage?.albums.orEmpty()
                if (pageIsScope) item(key = "search") { MusicSearchField(query) { query = it } }
                item(key = "page-head") {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
                        MusicBackButton(onBack = if (pageIsScope) ({ MusicFeedState.setScope(MusicScope.Trending) }) else MusicFeedState::goBack)
                        Artwork(shown.artUrl, 148.dp, CircleShape)
                        Spacer(Modifier.height(8.dp))
                        Text(shown.name, color = PrimaryText, fontSize = 26.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                        if (albums.isNotEmpty()) {
                            val summary = listOfNotNull(MusicCount.albums(albums.size), songs.takeIf { it.isNotEmpty() }?.let { MusicCount.songs(it.size) })
                            Text(summary.joinToString(" · "), color = SecondaryText, fontSize = 13.sp)
                        }
                        Spacer(Modifier.height(8.dp))
                        MusicPlayButtons(songs) {
                            shown.npub?.let(actions.npubToHex)?.let { hex ->
                                MusicPillButton("On Nostr", Icons.Filled.Person, filled = false) { actions.onOpenProfile(hex) }
                            }
                        }
                    }
                }
                when {
                    pageLoading -> item(key = "page-loading") { MusicSpinner() }
                    artistPage == null || (songs.isEmpty() && albums.isEmpty()) -> item(key = "page-retry") {
                        MusicRetryMessage("Couldn't load ${shown.name}. Tap to try again.") { pageAttempt++ }
                    }
                    else -> {
                        if (albums.isNotEmpty()) item(key = "page-albums") {
                            Column {
                                MusicSectionTitle(if (albums.size == 1) "Album" else "Albums")
                                LazyRow(horizontalArrangement = Arrangement.spacedBy(14.dp)) {
                                    items(albums, key = { it.id }) { album ->
                                        CollectionTile(album.title, album.year?.toString() ?: "Album", album.artUrl, RoundedCornerShape(10.dp), 140.dp) {
                                            MusicFeedState.open(MusicPage.Album(album))
                                        }
                                    }
                                }
                            }
                        }
                        if (songs.isNotEmpty()) {
                            item(key = "page-songs") { MusicSectionTitle("Songs") }
                            itemsIndexed(songs, key = { _, t -> "s-${t.id}" }) { index, track ->
                                val lit = highlightedId == track.id
                                Box(
                                    Modifier.clip(RoundedCornerShape(10.dp))
                                        .background(if (lit) accent.copy(alpha = 0.15f) else Color.Transparent)
                                        .padding(horizontal = if (lit) 6.dp else 0.dp),
                                ) {
                                    MusicTrackRow(
                                        track = track, isCurrent = current?.id == track.id, isPlaying = playing, actions = actions,
                                        onTap = { if (current?.id == track.id) MusicPlayer.togglePlayPause() else MusicPlayer.play(songs, index) },
                                    )
                                }
                            }
                        }
                    }
                }
            }
            is MusicPage.Album -> {
                val tracks = albumPage?.tracks.orEmpty()
                val found = albumPage?.album
                val shown = (found ?: page.album).copy(
                    artUrl = found?.artUrl ?: page.album.artUrl,
                    artist = found?.artist ?: page.album.artist ?: tracks.firstOrNull()?.artist,
                    artistId = found?.artistId ?: page.album.artistId ?: tracks.firstOrNull()?.artistId,
                )
                item(key = "page-head") {
                    Column(horizontalAlignment = Alignment.CenterHorizontally, modifier = Modifier.fillMaxWidth()) {
                        MusicBackButton()
                        Artwork(shown.artUrl, 220.dp, RoundedCornerShape(14.dp))
                        Spacer(Modifier.height(12.dp))
                        Text(shown.title, color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center)
                        shown.artist?.let { name ->
                            val artistId = shown.artistId
                            if (artistId != null) {
                                Text(
                                    name, color = accent, fontSize = 16.sp, fontWeight = FontWeight.SemiBold,
                                    modifier = Modifier.clickable(onClickLabel = "Open the artist") {
                                        openAlbumArtist(artistId, name, tracks)
                                    }.padding(4.dp),
                                )
                            } else {
                                Text(name, color = SecondaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold)
                            }
                        }
                        val seconds = tracks.sumOf { it.duration ?: 0 }
                        val summary = if (albumPage == null) listOfNotNull(shown.year?.toString())
                        else listOfNotNull(shown.year?.toString(), MusicCount.songs(tracks.size), seconds.takeIf { it > 0 }?.let(MusicCount::minutes))
                        if (summary.isNotEmpty()) Text(summary.joinToString(" · "), color = SecondaryText, fontSize = 13.sp)
                        Spacer(Modifier.height(8.dp))
                        MusicPlayButtons(tracks) {}
                    }
                }
                when {
                    pageLoading -> item(key = "page-loading") { MusicSpinner() }
                    albumPage == null -> item(key = "page-retry") {
                        MusicRetryMessage("Couldn't load ${page.album.title}. Tap to try again.") { pageAttempt++ }
                    }
                    else -> itemsIndexed(tracks, key = { _, t -> "a-${t.id}" }) { index, track ->
                        MusicTrackRow(
                            track = track, isCurrent = current?.id == track.id, isPlaying = playing, actions = actions,
                            number = index + 1,
                            onTap = { if (current?.id == track.id) MusicPlayer.togglePlayPause() else MusicPlayer.play(tracks, index) },
                        )
                    }
                }
            }
            null -> {
                item(key = "search") { MusicSearchField(query) { query = it } }
                if (query.isBlank()) {
                    val windowWord = window.title.lowercase()
                    if (musicScope == MusicScope.Trending) {
                        // Songs your follows posted on Nostr (Audio plan B3).
                        item(key = "nostr-follows") {
                            com.nostrvault.ui.screens.audio.NostrMusicSection(actions, shownTrending.map { it.id.lowercase() }.toSet())
                        }
                        item(key = "publish-song") { com.nostrvault.ui.screens.audio.publish.PublishSongButton() }
                        if (shownRecents.isNotEmpty()) item(key = "your-artists") {
                            ArtistRow("Your artists", shownRecents)
                        }
                        val topArtists = MusicTrendingRows.artists(shownTrending)
                        if (topArtists.isNotEmpty()) item(key = "top-artists") {
                            ArtistRow("Top artists $windowWord", topArtists)
                        }
                        val topAlbums = MusicTrendingRows.albums(shownTrending)
                        if (topAlbums.isNotEmpty()) item(key = "top-albums") {
                            Column {
                                MusicSectionTitle("Top albums $windowWord")
                                LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                    items(topAlbums, key = { it.id }) { album ->
                                        CollectionTile(album.title, album.artist ?: "Album", album.artUrl, RoundedCornerShape(10.dp), 130.dp) {
                                            MusicFeedState.open(MusicPage.Album(album))
                                        }
                                    }
                                }
                            }
                        }
                        item(key = "header") { MusicSectionTitle("Trending songs $windowWord") }
                    } else {
                        // Songs your follows posted on Nostr, here too (Audio plan B3, as on Apple).
                        item(key = "nostr-follows") {
                            com.nostrvault.ui.screens.audio.NostrMusicSection(actions, shownTrending.map { it.id.lowercase() }.toSet())
                        }
                        item(key = "publish-song") { com.nostrvault.ui.screens.audio.publish.PublishSongButton() }
                        if (shownFollowed.isNotEmpty()) item(key = "followed-artists") {
                            ArtistRow("Artists you follow", shownFollowed)
                        }
                        if (shownTrending.isNotEmpty()) item(key = "header") { MusicSectionTitle("Their songs") }
                    }
                } else {
                    item(key = "header") { MusicSectionTitle("Songs") }
                }
                if (collections.isNotEmpty()) {
                    item(key = "collections") {
                        Column {
                            MusicSectionTitle("Albums and artists")
                            LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                                items(collections, key = { it.key }) { result ->
                                    when (result) {
                                        is WavlakeSearchResult.Album -> CollectionTile(result.title, "Album", result.artUrl, RoundedCornerShape(10.dp)) {
                                            MusicFeedState.open(MusicPage.Album(WavlakeAlbum(id = result.id, title = result.title, artUrl = result.artUrl)))
                                        }
                                        is WavlakeSearchResult.Artist -> CollectionTile(result.name, "Artist", result.artUrl, CircleShape) {
                                            MusicFeedState.open(MusicPage.Artist(WavlakeArtist(id = result.id, name = result.name, artUrl = result.artUrl)))
                                        }
                                        is WavlakeSearchResult.Track -> Unit
                                    }
                                }
                            }
                            Spacer(Modifier.height(8.dp))
                        }
                    }
                }
                itemsIndexed(tracksOf, key = { _, t -> t.id }) { index, track ->
                    MusicTrackRow(
                        track = track,
                        isCurrent = current?.id == track.id,
                        isPlaying = playing,
                        actions = actions,
                        onTap = {
                            if (current?.id == track.id) MusicPlayer.togglePlayPause() else MusicPlayer.play(tracksOf, index)
                        },
                    )
                }
                item(key = "status") {
                    val browsing = query.isBlank()
                    // A kept listing stays up while it refreshes, without a spinner.
                    val spinning = if (browsing) listingLoading && listing.isEmpty else loading
                    val message = if (browsing) listing.message else error
                    when {
                        spinning -> MusicSpinner()
                        message != null -> Text(
                            text = message, color = SecondaryText, fontSize = 14.sp,
                            modifier = Modifier.fillMaxWidth().padding(24.dp)
                                .clickable(enabled = query.isBlank()) { loadAttempt++ },
                        )
                    }
                }
            }
        }
        item(key = "credit") {
            val ctx = LocalContext.current
            Text(
                text = "Music from Wavlake",
                color = SecondaryText, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.fillMaxWidth().padding(16.dp)
                    .clickable { com.nostrvault.ui.components.NostrWebLinks.open(ctx, "https://wavlake.com") },
            )
        }
    }
}

/** Where things sit in an artist page's list, for scrolling to a song. */
object MusicArtistRows {
    /**
     * The list index of song [songIndex]: after the search field (when the
     * toolbar picked the artist), the heading, the albums row (when there
     * are albums) and the "Songs" title.
     */
    fun songItemIndex(songIndex: Int, hasSearch: Boolean, hasAlbums: Boolean): Int =
        (if (hasSearch) 1 else 0) + 1 + (if (hasAlbums) 1 else 0) + 1 + songIndex
}

/**
 * The album's artist: opened from that artist's page, Back is the way
 * there; otherwise the artist opens on top.
 */
private fun openAlbumArtist(id: String, name: String, tracks: List<WavlakeTrack>) {
    val path = MusicFeedState.path.value
    val previous = path.getOrNull(path.size - 2) as? MusicPage.Artist
    if (previous?.artist?.id == id) {
        MusicFeedState.goBack()
    } else {
        val art = tracks.firstOrNull { it.artistId == id }?.artistArtUrl
        MusicFeedState.open(MusicPage.Artist(WavlakeArtist(id = id, name = name, artUrl = art)))
    }
}

@Composable
private fun MusicSearchField(query: String, onChange: (String) -> Unit) {
    OutlinedTextField(
        value = query,
        onValueChange = onChange,
        placeholder = { Text("Search songs, albums, artists") },
        leadingIcon = { Icon(Icons.Filled.Search, contentDescription = null) },
        trailingIcon = {
            if (query.isNotEmpty()) IconButton(onClick = { onChange("") }) {
                Icon(Icons.Filled.Close, contentDescription = "Clear search")
            }
        },
        singleLine = true,
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Search),
        shape = RoundedCornerShape(12.dp),
        modifier = Modifier.fillMaxWidth(),
    )
}

/** Round artist pictures in a sideways row; tap one for their page. */
@Composable
private fun ArtistRow(title: String, artists: List<WavlakeArtist>) {
    Column {
        MusicSectionTitle(title)
        LazyRow(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
            items(artists, key = { it.id }) { artist ->
                CollectionTile(artist.name, "Artist", artist.artUrl, CircleShape, 96.dp) {
                    MusicFeedState.open(MusicPage.Artist(artist))
                }
            }
        }
    }
}
