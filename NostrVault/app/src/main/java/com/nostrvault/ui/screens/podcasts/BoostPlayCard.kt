package com.nostrvault.ui.screens.podcasts

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.background
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.SpanStyle
import androidx.compose.ui.text.buildAnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.text.withStyle
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import coil.compose.AsyncImage
import com.nostrvault.data.podcast.BoostNote
import com.nostrvault.data.podcast.BoostNoteResolver
import com.nostrvault.data.podcast.PodcastEpisodeRef
import com.nostrvault.data.podcast.PodcastPlayback
import com.nostrvault.data.podcast.PodcastShowRef
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.components.LinkPreviewCard
import com.nostrvault.ui.components.previewImageLoader
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.LocalOledMode
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.util.LinkPreviewPrefs
import dagger.hilt.EntryPoint
import dagger.hilt.InstallIn
import dagger.hilt.android.EntryPointAccessors
import dagger.hilt.components.SingletonComponent
import kotlinx.coroutines.launch
import java.net.URI

@EntryPoint
@InstallIn(SingletonComponent::class)
interface BoostPlayEntryPoint {
    fun boostNoteResolver(): BoostNoteResolver
}

/** A link's card inside a note: a boost note's episode page becomes a Play row; every other link keeps its web card. Apple twin: NoteLinkCard. */
@Composable
fun NoteLinkCard(url: String, boost: BoostNote?) {
    if (boost != null && boost.owns(url)) BoostPlayCard(boost, url) else LinkPreviewCard(url = url)
}

/**
 * The Play row under a boost note whose text has no link card for it (Boost
 * Me Bitch writes its page without "https://"; some apps write no link at
 * all). Nothing for other notes. Apple twin: BoostPlayTail.
 */
@Composable
fun BoostPlayTail(boost: BoostNote?, links: List<String>) {
    if (boost != null && links.none(boost::owns)) BoostPlayCard(boost, null)
}

/**
 * A boost note's episode / track ([BoostNote]) as a small Play row:
 * "▶ Play · Sense Of Awe - Haleen". Tap plays it and opens its show in
 * Audio › Podcasts; tapped again while it plays, it pauses. Long-press offers
 * the web page. When the episode can't be found the web page's card shows
 * instead, as before, or nothing when the row stands for no link.
 * Apple twin: BoostPlayCard.swift.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
fun BoostPlayCard(boost: BoostNote, url: String?) {
    val context = LocalContext.current
    val resolver = remember {
        EntryPointAccessors.fromApplication(context.applicationContext, BoostPlayEntryPoint::class.java).boostNoteResolver()
    }
    val states by resolver.states.collectAsState()
    val state = states[boost]
    // Off, nothing is asked of the page until Play is tapped.
    val network = LinkPreviewPrefs.loads(context)
    LaunchedEffect(boost, network) { resolver.prepare(boost, network) }

    if (state == BoostNoteResolver.State.NotFound) {
        if (url != null) LinkPreviewCard(url = url)
        return
    }

    val current by MusicPlayer.current.collectAsState()
    val playing by MusicPlayer.isPlaying.collectAsState()
    val episode = (state as? BoostNoteResolver.State.Found)?.episode
    val isCurrent = episode != null && current?.id == episode.playerId
    val isPlaying = isCurrent && playing
    var tapped by remember(boost) { mutableStateOf(false) }
    // A spinner only for a tap being answered, not for the page read while scrolling.
    val busy = tapped && state == BoostNoteResolver.State.Resolving
    val pageArtwork = (state as? BoostNoteResolver.State.Page)?.link?.artworkUrl
    val title = boost.label ?: episode?.title ?: "Boosted episode"
    // A feed whose GUID is only its own claim names its host instead of "Podcasts".
    val place = episode?.let { ep ->
        (ep.show as? PodcastShowRef.Feed)?.takeIf { resolver.claimsGuidOnly(ep) }
            ?.let { runCatching { URI(it.url).host }.getOrNull() }
    } ?: "Podcasts"
    val subtitle = listOfNotNull(episode?.showTitle ?: boost.showTitle, place).joinToString(" · ")
    val page = url ?: boost.pageUrl
    val scope = rememberCoroutineScope()
    val uri = LocalUriHandler.current
    var menu by remember { mutableStateOf(false) }
    val colors = LocalNostrVaultColors.current
    val oled = LocalOledMode.current

    fun play(ref: PodcastEpisodeRef) {
        if (PodcastPlayback.isCurrent(ref)) {
            MusicPlayer.togglePlayPause()
            return
        }
        PodcastPlayback.toggle(ref)
        PodcastsTabState.reveal(ref)
    }

    Box {
        Surface(
            shape = RoundedCornerShape(8.dp),
            color = TertiaryGroupedBg,
            border = BorderStroke(if (oled) 1.2.dp else 1.dp, colors.primary.copy(alpha = if (oled) 0.30f else 0.15f)),
            modifier = Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(8.dp))
                .combinedClickable(
                    enabled = !busy,
                    role = Role.Button,
                    onLongClick = { if (page != null) menu = true },
                    onClick = {
                        if (episode != null) {
                            play(episode)
                        } else {
                            tapped = true
                            scope.launch {
                                try {
                                    resolver.play(boost)?.let(::play)
                                } finally {
                                    tapped = false
                                }
                            }
                        }
                    },
                )
                .semantics(mergeDescendants = true) {
                    contentDescription = "${if (isPlaying) "Pause" else "Play"} $title" + if (subtitle.isEmpty()) "" else ", $subtitle"
                },
        ) {
            Row(
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.Start,
                modifier = Modifier.padding(8.dp),
            ) {
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.size(44.dp).clip(RoundedCornerShape(6.dp)).background(colors.primary.copy(alpha = 0.15f)),
                ) {
                    val art = episode?.artworkUrl
                    if (art != null) {
                        AsyncImage(model = art, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.matchParentSize())
                    } else if (pageArtwork != null) {
                        // The page picks it: the link-card image rule (guarded loader).
                        AsyncImage(
                            model = pageArtwork,
                            imageLoader = previewImageLoader(context),
                            contentDescription = null,
                            contentScale = ContentScale.Crop,
                            modifier = Modifier.matchParentSize(),
                        )
                    }
                    val onArt = art != null || pageArtwork != null
                    if (onArt) Box(Modifier.matchParentSize().background(Color.Black.copy(alpha = 0.28f)))
                    if (busy) {
                        CircularProgressIndicator(strokeWidth = 2.dp, modifier = Modifier.size(18.dp), color = if (onArt) Color.White else colors.primary)
                    } else {
                        Icon(
                            if (isPlaying) Icons.Filled.Pause else Icons.Filled.PlayArrow,
                            contentDescription = null,
                            tint = if (onArt) Color.White else colors.primary,
                            modifier = Modifier.size(22.dp),
                        )
                    }
                }
                Spacer(Modifier.width(10.dp))
                Column(Modifier.weight(1f)) {
                    Text(
                        buildAnnotatedString {
                            withStyle(SpanStyle(color = colors.primary, fontWeight = FontWeight.SemiBold)) {
                                append(if (isPlaying) "Pause" else "Play")
                            }
                            withStyle(SpanStyle(color = SecondaryText)) { append(" · ") }
                            withStyle(SpanStyle(color = if (isCurrent) colors.primary else PrimaryText)) { append(title) }
                        },
                        fontSize = 14.sp,
                        fontWeight = FontWeight.Medium,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                    Text(subtitle, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
                }
            }
        }
        DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
            DropdownMenuItem(
                text = { Text("Open web page") },
                onClick = {
                    menu = false
                    page?.let { runCatching { uri.openUri(it) } }
                },
            )
        }
    }
}
