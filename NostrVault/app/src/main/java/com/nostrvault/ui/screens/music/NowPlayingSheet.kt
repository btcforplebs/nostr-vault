package com.nostrvault.ui.screens.music

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.itemsIndexed
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.*
import androidx.compose.material.icons.automirrored.filled.QueueMusic
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.ui.semantics.stateDescription
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.MusicRepeatMode
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface1
import com.nostrvault.ui.theme.lightOr

/** Full player: big artwork, scrubber, shuffle / previous / play / next / repeat, the song's pages, Share and Up Next. */
@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun NowPlayingSheet(actions: MusicActions, onDismiss: () -> Unit) {
    val track by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    val hasNext by MusicPlayer.hasNext.collectAsState()
    val position by MusicPlayer.positionMs.collectAsState()
    val duration by MusicPlayer.durationMs.collectAsState()
    val shuffled by MusicPlayer.isShuffled.collectAsState()
    val repeat by MusicPlayer.repeatMode.collectAsState()
    val liveStream by MusicPlayer.liveStream.collectAsState()
    var scrub by remember { mutableStateOf<Float?>(null) }
    var showingQueue by remember { mutableStateOf(false) }
    val ctx = LocalContext.current
    val zapModel: MusicZapViewModel = androidx.hilt.lifecycle.viewmodel.compose.hiltViewModel()
    val profiles by zapModel.profiles.collectAsState()
    // The playing song's artist on Nostr, once known; Zap needs it (iOS #1084).
    var artistHex by remember { mutableStateOf<String?>(null) }
    LaunchedEffect(track?.wavlake?.id) {
        artistHex = null
        val song = track?.wavlake ?: return@LaunchedEffect
        val hex = MusicArtistKey.npub(song)?.let(zapModel::hex) ?: return@LaunchedEffect
        zapModel.loadProfile(hex)
        artistHex = hex
    }
    val t = track
    LaunchedEffect(t) { if (t == null) onDismiss() }
    if (t == null) return
    // Closes the player and opens the page in the Music feed.
    val go: (MusicPage) -> Unit = { page -> onDismiss(); MusicFeedState.reveal(page) }

    ModalBottomSheet(onDismissRequest = onDismiss, containerColor = lightOr(Surface1, Color(0xFF151518))) {
        Column(
            horizontalAlignment = Alignment.CenterHorizontally,
            modifier = Modifier.fillMaxWidth().padding(horizontal = 24.dp).padding(bottom = 32.dp),
        ) {
            // Up Next takes the artwork's place, so the controls stay put.
            Box(Modifier.height(280.dp).fillMaxWidth(), contentAlignment = Alignment.Center) {
                if (showingQueue && !t.isLive) UpNextList(shuffled = shuffled, repeat = repeat)
                else Artwork(t.artworkUrl, 280.dp, RoundedCornerShape(18.dp))
            }
            Spacer(Modifier.height(20.dp))
            if (t.isLive) LiveBadge()
            Text(t.title, color = PrimaryText, fontSize = 22.sp, fontWeight = FontWeight.Bold, textAlign = TextAlign.Center, maxLines = 2)
            // The artist and album open their pages.
            val artistPage = t.wavlake?.let(MusicPage::artistOf)
            val albumPage = t.wavlake?.let(MusicPage::albumOf)
            if (artistPage != null) {
                PageLinkText(t.artist, 16.sp, FontWeight.SemiBold, "Open the artist") { go(artistPage) }
            } else {
                Text(t.artist, color = SecondaryText, fontSize = 16.sp)
            }
            val albumTitle = t.wavlake?.albumTitle
            if (albumPage != null && albumTitle != null && albumTitle != t.title) {
                PageLinkText(albumTitle, 13.sp, FontWeight.Normal, "Open the album") { go(albumPage) }
            }
            Spacer(Modifier.height(16.dp))
            if (!t.isLive) {
                val dur = duration.coerceAtLeast(1)
                Slider(
                    value = scrub ?: (position.toFloat() / dur).coerceIn(0f, 1f),
                    onValueChange = { scrub = it },
                    onValueChangeFinished = { scrub?.let { MusicPlayer.seekTo((it * dur).toLong()) }; scrub = null },
                )
                Row(Modifier.fillMaxWidth()) {
                    Text(formatTime(((scrub?.times(dur))?.toLong() ?: position) / 1000), color = SecondaryText, fontSize = 12.sp)
                    Spacer(Modifier.weight(1f))
                    Text(formatTime(duration / 1000), color = SecondaryText, fontSize = 12.sp)
                }
            }
            // Episodes and web pages skip by seconds (Audio plan B2); songs keep
            // shuffle and repeat around the usual three; live has only play/pause.
            if (t.skipsBySeconds && !t.isLive) com.nostrvault.ui.screens.audio.AudioSkipTransport(t) else Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = if (t.isLive) Arrangement.Center else Arrangement.SpaceBetween,
                modifier = Modifier.fillMaxWidth(),
            ) {
                if (!t.isLive) MusicModeButton(
                    icon = Icons.Filled.Shuffle, isOn = shuffled, label = "Shuffle",
                    value = if (shuffled) "On" else "Off", onClick = MusicPlayer::toggleShuffle,
                )
                if (!t.isLive) IconButton(onClick = MusicPlayer::previous, modifier = Modifier.size(56.dp)) {
                    Icon(Icons.Filled.SkipPrevious, contentDescription = "Previous", tint = PrimaryText, modifier = Modifier.size(34.dp))
                }
                IconButton(onClick = MusicPlayer::togglePlayPause, modifier = Modifier.size(72.dp)) {
                    Icon(
                        if (playing) Icons.Filled.PauseCircle else Icons.Filled.PlayCircle,
                        contentDescription = if (playing) "Pause" else "Play",
                        tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(68.dp),
                    )
                }
                if (!t.isLive) IconButton(onClick = MusicPlayer::next, enabled = hasNext, modifier = Modifier.size(56.dp)) {
                    Icon(Icons.Filled.SkipNext, contentDescription = "Next", tint = if (hasNext) PrimaryText else SecondaryText, modifier = Modifier.size(34.dp))
                }
                if (!t.isLive) MusicModeButton(
                    icon = if (repeat == MusicRepeatMode.ONE) Icons.Filled.RepeatOne else Icons.Filled.Repeat,
                    isOn = repeat != MusicRepeatMode.OFF, label = "Repeat",
                    value = when (repeat) {
                        MusicRepeatMode.OFF -> "Off"
                        MusicRepeatMode.ALL -> "All"
                        MusicRepeatMode.ONE -> "This song"
                    },
                    onClick = MusicPlayer::cycleRepeat,
                )
            }
            // Streaming sats and Boost (F4 S2): episodes and Nostr songs only.
            // Always called: an open Boost sheet stays with its own song when a live stream or a clip comes next.
            val streams = !t.isLive && !t.isVideo && !t.isWeb
            if (streams) Spacer(Modifier.height(12.dp))
            com.nostrvault.ui.screens.audio.StreamPill(t, shown = streams)
            Spacer(Modifier.height(16.dp))
            FlowRow(
                horizontalArrangement = Arrangement.spacedBy(10.dp, Alignment.CenterHorizontally),
                verticalArrangement = Arrangement.Center,
            ) {
                // In a voice room: play the song on screen into the room (room music step 2).
                com.nostrvault.ui.screens.groups.PlayInRoomButton({ com.nostrvault.ui.screens.groups.RoomMusicChoices.of(t) }, chip = true)
                t.wavlake?.let { song ->
                    MusicPage.artistOf(song)?.let { page ->
                        AssistChip(onClick = { go(page) }, label = { Text("Artist") },
                            leadingIcon = { Icon(Icons.Filled.Mic, null) })
                    }
                    MusicPage.albumOf(song)?.let { page ->
                        AssistChip(onClick = { go(page) }, label = { Text("Album") },
                            leadingIcon = { Icon(Icons.Filled.Album, null) })
                    }
                    // The artist mentioned (nostr:npub, a p tag) whenever they have a key (iOS #1084).
                    AssistChip(onClick = { onDismiss(); MusicArtistKey.share(song, actions.onShare) }, label = { Text("Share") },
                        leadingIcon = { Icon(Icons.Filled.Share, null) })
                    // Zap the artist, once their key is known and their profile takes zaps.
                    artistHex?.takeIf { takesZaps(profiles[it]) }?.let { hex ->
                        com.nostrvault.ui.screens.audio.AudioZapPill(hex = hex, name = song.artist, zapModel = zapModel)
                    }
                    song.artistNpub?.let(actions.npubToHex)?.let { hex ->
                        AssistChip(onClick = { onDismiss(); actions.onOpenProfile(hex) }, label = { Text("On Nostr") },
                            leadingIcon = { Icon(Icons.Filled.Person, null) })
                    }
                }
                // The video back: the player takes the sound, so this pauses.
                liveStream?.let { stream ->
                    AssistChip(onClick = { onDismiss(); com.nostrvault.ui.components.LiveStreamRouter.open(stream) }, label = { Text("Watch") },
                        leadingIcon = { Icon(Icons.Filled.OndemandVideo, null) })
                }
                // A Nostr song: pay its author and name the song's address (Audio plan B8).
                (t.source as? com.nostrvault.service.audio.AudioSource.NostrTrack)?.let { src ->
                    // Share a Nostr song: post about it, copy its naddr, or hand it to another app (Music tab check fix 4).
                    com.nostrvault.ui.screens.audio.NostrSongMenu(src.address, t.title, t.artist,
                        onPostAbout = { onDismiss(); actions.onShare(it) }, chip = true)
                    com.nostrvault.data.audio.AudioCommentTarget.track(src.address)?.let { target ->
                        val author = target.author.orEmpty()
                        LaunchedEffect(author) { zapModel.loadProfile(author) }
                        val splits = com.nostrvault.service.audio.SongZapSplits.forAddress(src.address)
                        if (splits.isNotEmpty()) com.nostrvault.ui.screens.audio.SongZapSplitPill(
                            splits, t.artist, zapModel, com.nostrvault.data.audio.AudioZapItem(target), compact = false,
                        ) else if (takesZaps(profiles[author])) com.nostrvault.ui.screens.audio.AudioZapPill(
                            hex = author, name = t.artist, zapModel = zapModel,
                            item = com.nostrvault.data.audio.AudioZapItem(target),
                        ) else if (profiles[author] != null) {
                            // Loaded, but no lightning address: say so instead of hiding the zap (Music tab check 2026-12-07).
                            val note = com.nostrvault.ui.screens.audio.cantTakeZapsNote(t.artist)
                            Text(com.nostrvault.ui.screens.audio.CANT_TAKE_ZAPS_SHORT, color = SecondaryText, fontSize = 12.sp,
                                modifier = Modifier.padding(horizontal = 4.dp, vertical = 8.dp).semantics { contentDescription = note })
                        }
                    }
                }
                // An episode: pay its podcaster and name the episode (NIP-73), as the episode page does.
                t.podcast?.let { com.nostrvault.ui.screens.audio.AudioEpisodeZapPill(it, zapModel) }
                t.hostPubkey?.let { host ->
                    AssistChip(onClick = { onDismiss(); actions.onOpenProfile(host) }, label = { Text("Host") },
                        leadingIcon = { Icon(Icons.Filled.Person, null) })
                }
                // Comments and likes on a Nostr song or an episode (Audio plan B7).
                com.nostrvault.ui.screens.audio.AudioCommentsButton(com.nostrvault.ui.screens.audio.audioCommentTarget(t))
                if (!t.isLive) MusicModeButton(
                    icon = Icons.AutoMirrored.Filled.QueueMusic, isOn = showingQueue, label = "Up Next",
                    value = if (showingQueue) "Showing" else "Hidden", onClick = { showingQueue = !showingQueue },
                )
            }
            t.pageUrl?.let { page ->
                TextButton(onClick = { com.nostrvault.ui.components.NostrWebLinks.open(ctx, page) }) {
                    Text(if (t.isLive) "Open stream" else "Open on Wavlake", color = SecondaryText)
                }
            }
        }
    }
}

/** The songs after this one, in play order; tap one to play it now. iOS: NowPlayingView.upNext. */
@Composable
private fun UpNextList(shuffled: Boolean, repeat: MusicRepeatMode) {
    val queue by MusicPlayer.queueState.collectAsState()
    val index by MusicPlayer.index.collectAsState()
    val upcoming = queue.drop(index + 1)
    val accent = LocalNostrVaultColors.current.primary
    Column(Modifier.fillMaxSize()) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(bottom = 8.dp)) {
            Text("Up Next", color = PrimaryText, fontSize = 17.sp, fontWeight = FontWeight.Bold, modifier = Modifier.weight(1f))
            if (shuffled) {
                Icon(Icons.Filled.Shuffle, contentDescription = null, tint = accent, modifier = Modifier.size(14.dp))
                Spacer(Modifier.width(4.dp))
                Text("Shuffled", color = accent, fontSize = 12.sp, fontWeight = FontWeight.SemiBold)
            }
        }
        if (upcoming.isEmpty()) {
            Box(Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                Text(
                    if (repeat == MusicRepeatMode.ALL) "The queue starts over after this song." else "Nothing after this song.",
                    color = SecondaryText, fontSize = 14.sp,
                )
            }
        } else {
            LazyColumn(Modifier.fillMaxSize()) {
                itemsIndexed(upcoming) { offset, item ->
                    Row(
                        verticalAlignment = Alignment.CenterVertically,
                        modifier = Modifier
                            .fillMaxWidth()
                            .clickable(onClickLabel = "Play this song now") { MusicPlayer.jump(index + 1 + offset) }
                            .padding(vertical = 4.dp),
                    ) {
                        Artwork(item.artworkUrl, 40.dp, RoundedCornerShape(6.dp))
                        Spacer(Modifier.width(10.dp))
                        Column(Modifier.weight(1f)) {
                            Text(item.title, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis)
                            Text(item.artist, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                        }
                        item.durationSec?.takeIf { it > 0 }?.let { Text(formatTime(it.toLong()), color = SecondaryText, fontSize = 12.sp) }
                    }
                }
            }
        }
    }
}

@Composable
private fun PageLinkText(
    text: String,
    size: androidx.compose.ui.unit.TextUnit,
    weight: FontWeight,
    hint: String,
    onClick: () -> Unit,
) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.clickable(onClickLabel = hint, onClick = onClick).padding(horizontal = 4.dp, vertical = 2.dp),
    ) {
        Text(text, color = LocalNostrVaultColors.current.primaryText, fontSize = size, fontWeight = weight, maxLines = 1, overflow = TextOverflow.Ellipsis)
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, contentDescription = null, tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(16.dp))
    }
}

/** Shuffle or repeat: accent on a soft accent disc when on. */
@Composable
private fun MusicModeButton(
    icon: androidx.compose.ui.graphics.vector.ImageVector,
    isOn: Boolean,
    label: String,
    value: String,
    onClick: () -> Unit,
) {
    val accent = LocalNostrVaultColors.current.primary
    IconButton(
        onClick = onClick,
        modifier = Modifier
            .size(44.dp)
            .clip(CircleShape)
            .background(accent.copy(alpha = if (isOn) 0.18f else 0f))
            .semantics { stateDescription = value },
    ) {
        Icon(icon, contentDescription = label, tint = if (isOn) accent else SecondaryText, modifier = Modifier.size(22.dp))
    }
}
