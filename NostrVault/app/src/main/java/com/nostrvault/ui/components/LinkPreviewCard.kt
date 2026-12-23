package com.nostrvault.ui.components

import com.nostrvault.util.findAllOnce
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import android.util.LruCache
import coil.compose.AsyncImage
import com.nostrvault.ui.theme.*
import androidx.core.text.HtmlCompat
import com.nostrvault.util.LinkPreviewPrefs
import com.nostrvault.util.UrlSafety
import com.nostrvault.util.YouTubeLink
import androidx.compose.foundation.background
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import android.content.Context
import coil.ImageLoader
import coil.imageLoader
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import java.net.URL
import java.util.concurrent.TimeUnit

/**
 * OpenGraph link preview card shown below note content, one per non-media URL.
 *
 * The URL itself is no longer in the note text (#170 parity), so this card is
 * the only trace of the link: while the page loads, and when it has no
 * OpenGraph data or cannot be reached, a domain-only card still opens it.
 *
 * Fetches OG metadata (title, description, image, siteName) via HTML meta tags.
 * Layout: 72dp image | title (13sp bold, 2 lines) + description (12sp, 2 lines) + domain (10sp).
 * Cached in a companion-level map to avoid repeated fetches.
 */
@Composable
fun LinkPreviewCard(
    url: String,
    modifier: Modifier = Modifier,
) {
    // A stream link plays in place, like a quoted stream does. Its data comes
    // from relays, not from the linked site, so the preview switch leaves it be.
    remember(url) { liveStreamCoordinate(url) }?.let { coordinate ->
        LiveStreamReferenceCard(coordinate, fallbackUrl = url, modifier = modifier)
        return
    }
    // Settings → Privacy → Load link previews off: no request to any site.
    if (!LinkPreviewPrefs.loads(LocalContext.current)) {
        LinkFallbackCard(url, modifier)
        return
    }
    // A Wavlake song plays right here instead of opening a web page.
    com.nostrvault.data.music.WavlakeLink.trackId(url)?.let { trackId ->
        com.nostrvault.ui.screens.music.WavlakeTrackCard(trackId, modifier, fallbackUrl = url)
        return
    }
    // A YouTube video: thumbnail from its ID, title from oEmbed, no page scrape.
    YouTubeLink.videoId(url)?.let { videoId ->
        YouTubePreviewCard(videoId, url, modifier)
        return
    }
    val colors = LocalNostrVaultColors.current
    val uriHandler = LocalUriHandler.current
    var metadata by remember(url) { mutableStateOf(ogMetadataCache.get(url)) }
    var fetched by remember(url) { mutableStateOf(ogMetadataCache.get(url) != null) }

    // Fetch OG metadata on first composition
    LaunchedEffect(url) {
        if (!fetched) {
            fetched = true
            val result = fetchOgMetadata(url)
            ogMetadataCache.put(url, result)
            metadata = result
        }
    }

    val meta = metadata
    if (meta == null || (meta.title.isNullOrBlank() && meta.description.isNullOrBlank() && meta.imageUrl.isNullOrBlank())) {
        // Loading and failed are as tall as loaded, so nothing below moves (CardSpace).
        LinkFallbackCard(url, modifier, holds = CardShape.LINK)
        return
    }

    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(
            // Embedded in a note, so it tracks NoteCard's OLED bump
            // rather than sitting fainter than the card it lives inside.
            if (LocalOledMode.current) 0.8.dp else 0.5.dp,
            colors.primary.copy(alpha = if (LocalOledMode.current) 0.18f else 0.12f),
        ),
        modifier = modifier
            .fillMaxWidth()
            .clickable {
                try { uriHandler.openUri(url) } catch (_: Exception) {}
            },
    ) {
        CardSpace(CardShape.LINK, Modifier.padding(10.dp)) { Row(verticalAlignment = Alignment.Top) {
            // Image thumbnail; none in Low data (MediaPolicy.loadsDecor).
            if (!meta.imageUrl.isNullOrBlank() && com.nostrvault.data.model.MediaPolicy.loadsDecor(com.nostrvault.service.rememberLowData())) {
                AsyncImage(
                    model = meta.imageUrl,
                    // og:image is another URL the linked page chose: the guarded
                    // loader refuses it if it reaches a private address.
                    imageLoader = previewImageLoader(LocalContext.current),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier
                        .size(72.dp)
                        .clip(RoundedCornerShape(6.dp)),
                )
                Spacer(Modifier.width(10.dp))
            }

            Column(modifier = Modifier.weight(1f)) {
                // Title
                if (!meta.title.isNullOrBlank()) {
                    Text(
                        text = com.nostrvault.util.CleanMode.shown(meta.title!!),
                        color = PrimaryText,
                        fontWeight = FontWeight.SemiBold,
                        fontSize = 13.sp,
                        lineHeight = 17.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }

                // Description
                if (!meta.description.isNullOrBlank()) {
                    if (!meta.title.isNullOrBlank()) Spacer(Modifier.height(2.dp))
                    Text(
                        text = com.nostrvault.util.CleanMode.shown(meta.description!!),
                        color = SecondaryText,
                        fontSize = 12.sp,
                        lineHeight = 16.sp,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        // Two lines under a short title, one under a long one.
                        modifier = Modifier.weight(1f, fill = false),
                    )
                }

                // Domain
                Spacer(Modifier.height(2.dp))
                Text(
                    text = meta.siteName ?: extractDomain(url),
                    color = TertiaryText,
                    fontSize = 10.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        } }
    }
}

/**
 * A YouTube link as a full-width 16:9 card: the i.ytimg thumbnail (built from the ID, no lookup) with a play
 * glyph, then the oEmbed title and channel. If oEmbed fails the thumbnail stays and the title reads "YouTube".
 * The tap opens the link as before; nothing of YouTube's player loads in the app.
 */
@Composable
private fun YouTubePreviewCard(videoId: String, url: String, modifier: Modifier) {
    val colors = LocalNostrVaultColors.current
    val uriHandler = LocalUriHandler.current
    var oembed by remember(videoId) { mutableStateOf(youTubeOembedCache.get(videoId)) }
    LaunchedEffect(videoId) {
        if (oembed == null) {
            val result = fetchYouTubeOembed(videoId)
            // A failure is not cached: the next showing tries again.
            if (result.title != null) youTubeOembedCache.put(videoId, result)
            oembed = result
        }
    }
    val title = oembed?.title ?: "YouTube"
    val channel = oembed?.author
    val shorts = remember(url) { YouTubeLink.isShorts(url) }
    val oled = LocalOledMode.current
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(
            if (oled) 0.8.dp else 0.5.dp,
            colors.primary.copy(alpha = if (oled) 0.18f else 0.12f),
        ),
        modifier = modifier
            .widthIn(max = 560.dp)
            .fillMaxWidth()
            .semantics(mergeDescendants = true) {
                contentDescription = "YouTube video: $title" + (channel?.let { ", by $it" } ?: "")
            }
            .clickable(role = Role.Button, onClickLabel = "Open link") {
                try { uriHandler.openUri(url) } catch (_: Exception) {}
            },
    ) {
        Column {
            Box(
                contentAlignment = Alignment.Center,
                modifier = Modifier.fillMaxWidth().aspectRatio(16f / 9f).background(Surface2),
            ) {
                if (com.nostrvault.data.model.MediaPolicy.loadsDecor(com.nostrvault.service.rememberLowData())) AsyncImage(
                    model = YouTubeLink.thumbnailUrl(videoId),
                    contentDescription = null,
                    contentScale = ContentScale.Crop,
                    modifier = Modifier.matchParentSize(),
                )
                Box(
                    contentAlignment = Alignment.Center,
                    modifier = Modifier.size(48.dp).clip(CircleShape).background(Color.Black.copy(alpha = 0.55f)),
                ) {
                    Icon(NostrVaultIcons.PlayArrow, contentDescription = null, tint = Color.White, modifier = Modifier.size(28.dp))
                }
                if (shorts) {
                    Text(
                        text = "Shorts",
                        color = Color.White,
                        fontSize = 11.sp,
                        fontWeight = FontWeight.SemiBold,
                        modifier = Modifier
                            .align(Alignment.TopStart)
                            .padding(8.dp)
                            .clip(RoundedCornerShape(4.dp))
                            .background(Color.Black.copy(alpha = 0.6f))
                            .padding(horizontal = 6.dp, vertical = 2.dp),
                    )
                }
            }
            CardSpace(CardShape.VIDEO_CAPTION, Modifier.padding(horizontal = 10.dp, vertical = 8.dp)) { Column {
                // While oEmbed is loading, a grey bar as on Apple; "YouTube" only once the fetch came back empty.
                if (oembed == null) Box(
                    Modifier.padding(vertical = 2.dp).fillMaxWidth(0.7f).height(15.dp)
                        .clip(RoundedCornerShape(4.dp)).background(Surface3),
                ) else Text(
                    text = com.nostrvault.util.CleanMode.shown(title),
                    color = PrimaryText,
                    fontWeight = FontWeight.SemiBold,
                    fontSize = 15.sp,
                    lineHeight = 19.sp,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(2.dp))
                Text(
                    text = listOfNotNull(channel?.let { com.nostrvault.util.CleanMode.shown(it) }, "youtube.com").joinToString(" · "),
                    color = TertiaryText,
                    fontSize = 12.sp,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
            } }
        }
    }
}

private val youTubeOembedCache = LruCache<String, YouTubeLink.Oembed>(200)

/** youtube.com/oembed for [videoId]: no cookies, no referrer, no redirects followed, 16 KB read cap. */
private suspend fun fetchYouTubeOembed(videoId: String): YouTubeLink.Oembed = withContext(Dispatchers.IO) {
    val empty = YouTubeLink.Oembed(null, null)
    val target = YouTubeLink.oembedUrl(videoId)
    if (!UrlSafety.isSafeRemoteUrl(target)) return@withContext empty
    try {
        // Same guarded client as the OG page: checked-once DNS, public peer only, no redirects.
        val request = Request.Builder().url(target)
            .header("User-Agent", "NostrVault/1.0")
            .header("Accept", "application/json")
            .build()
        ogPageHttp.newCall(request).execute().use { resp ->
            if (resp.code != 200) return@withContext empty
            val body = resp.body?.charStream()?.buffered()?.use { reader ->
                val sb = StringBuilder()
                val buf = CharArray(4096)
                while (sb.length < 16_384) {
                    val n = reader.read(buf)
                    if (n < 0) break
                    sb.append(buf, 0, n)
                }
                sb.toString()
            } ?: return@withContext empty
            YouTubeLink.parseOembed(body) ?: empty
        }
    } catch (_: Exception) {
        empty
    }
}

/** Link icon, the domain, an ↗ arrow: the link with nothing fetched about it. */
@Composable
fun LinkFallbackCard(url: String, modifier: Modifier = Modifier) = LinkFallbackCard(url, modifier, holds = null)

/** [holds]: the card this one stands in for, whose height it keeps. Null draws one line. */
@Composable
internal fun LinkFallbackCard(url: String, modifier: Modifier, holds: CardShape?) {
    val colors = LocalNostrVaultColors.current
    val uriHandler = LocalUriHandler.current
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(
            if (LocalOledMode.current) 0.8.dp else 0.5.dp,
            colors.primary.copy(alpha = if (LocalOledMode.current) 0.18f else 0.12f),
        ),
        modifier = modifier
            .fillMaxWidth()
            .semantics(mergeDescendants = true) { contentDescription = "Link to ${linkDomain(url)}" }
            .clickable {
                try { uriHandler.openUri(url) } catch (_: Exception) {}
            },
    ) {
        val inset = Modifier.padding(horizontal = 12.dp, vertical = 10.dp)
        if (holds == null) {
            LinkFallbackRow(url, inset)
        } else {
            CardSpace(holds, inset, Alignment.CenterStart) { LinkFallbackRow(url) }
        }
    }
}

@Composable
private fun LinkFallbackRow(url: String, modifier: Modifier = Modifier) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = modifier) {
        Icon(
            imageVector = NostrVaultIcons.LinkIcon,
            contentDescription = null,
            tint = LocalNostrVaultColors.current.primary,
            modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(
            text = linkDomain(url),
            color = PrimaryText,
            fontSize = 13.sp,
            fontWeight = FontWeight.Medium,
            maxLines = 1,
            overflow = TextOverflow.Ellipsis,
            modifier = Modifier.weight(1f),
        )
        Text(text = "↗", color = TertiaryText, fontSize = 13.sp)
    }
}

// ── OG Metadata ──────────────────────────────────────────────────

data class OgMetadata(
    val title: String?,
    val description: String?,
    val imageUrl: String?,
    val siteName: String?,
)

/**
 * Bounded in-memory cache for OG metadata. LruCache is internally synchronized and
 * size-capped, replacing an unbounded HashMap that grew one entry per distinct link
 * ever scrolled past (and was written concurrently from composition coroutines).
 */
private val ogMetadataCache = LruCache<String, OgMetadata>(200)

/** The host a link points at, without `www.`, for cards and chips. */
fun linkDomain(url: String): String = extractDomain(url)

private fun extractDomain(url: String): String {
    return try {
        URL(url).host.removePrefix("www.")
    } catch (_: Exception) {
        url.removePrefix("https://").removePrefix("http://").substringBefore("/")
    }
}

/**
 * Fetch OpenGraph metadata from a URL by parsing HTML meta tags.
 * Returns an OgMetadata with whatever could be extracted.
 */
private const val MAX_OG_REDIRECTS = 5

/**
 * Client for the OG page, its og:image and YouTube oEmbed. The name is looked
 * up once (UrlSafety.CheckedDns) and refused before any connect if an answer
 * is internal, so a rebinding name (public, then 127.0.0.1 or the LAN) is
 * never dialled; every hop must also have connected to a public address
 * (UrlSafety.reachedPublicInterceptor).
 */
private val previewHttp: OkHttpClient by lazy {
    com.nostrvault.service.ImageHttp.root.newBuilder()
        .dns(UrlSafety.CheckedDns())
        .connectTimeout(5, TimeUnit.SECONDS)
        .readTimeout(5, TimeUnit.SECONDS)
        .addNetworkInterceptor(UrlSafety.reachedPublicInterceptor())
        .build()
}

/** The page fetch follows redirects itself so each hop's URL is re-checked too. */
private val ogPageHttp: OkHttpClient by lazy {
    previewHttp.newBuilder().followRedirects(false).followSslRedirects(false).build()
}

private val previewLoaderLock = Any()
@Volatile private var previewImageLoaderInstance: ImageLoader? = null

/** Coil loader for og:image: the app's caches, the guarded client. */
internal fun previewImageLoader(context: Context): ImageLoader {
    previewImageLoaderInstance?.let { return it }
    return synchronized(previewLoaderLock) {
        previewImageLoaderInstance ?: run {
            val appLoader = context.applicationContext.imageLoader
            ImageLoader.Builder(context.applicationContext)
                .memoryCache(appLoader.memoryCache)
                .diskCache(appLoader.diskCache)
                .okHttpClient { previewHttp }
                .build()
                .also { previewImageLoaderInstance = it }
        }
    }
}

private suspend fun fetchOgMetadata(url: String): OgMetadata = withContext(Dispatchers.IO) {
    val empty = OgMetadata(null, null, null, null)
    try {
        // SSRF guard: never fetch internal/private hosts (the app runs a local
        // relay/Blossom/bridge on localhost). Follow redirects manually so each
        // hop is re-validated — auto-follow could bounce a public URL to 127.0.0.1.
        // The client also checks the address each hop actually connected to.
        var current = url
        var response: Response? = null
        var hops = 0
        while (true) {
            if (!UrlSafety.isSafeRemoteUrl(current)) return@withContext empty
            val request = Request.Builder().url(current)
                .header("User-Agent", "NostrVault/1.0")
                .build()
            val resp = ogPageHttp.newCall(request).execute()
            if (resp.code in 300..399) {
                val location = resp.header("Location")
                resp.close()
                if (location == null || ++hops > MAX_OG_REDIRECTS) return@withContext empty
                // Resolve relative redirects against the current URL.
                current = try { URL(URL(current), location).toString() } catch (_: Exception) { return@withContext empty }
                continue
            }
            response = resp
            break
        }

        val activeResp = response ?: return@withContext empty
        val html = activeResp.use { resp ->
            val body = resp.body ?: return@withContext empty
            body.charStream().buffered().use { reader ->
                val sb = StringBuilder()
                val buf = CharArray(4096)
                var total = 0
                while (total < 32_768) { // Read max 32KB
                    val n = reader.read(buf)
                    if (n < 0) break
                    sb.append(buf, 0, n)
                    total += n
                    // Stop early if we've passed </head>
                    if (sb.contains("</head>", ignoreCase = true)) break
                }
                sb.toString()
            }
        }

        val title = decodeEntities(
            extractMetaContent(html, "og:title")
                ?: extractMetaContent(html, "twitter:title")
                ?: extractHtmlTitle(html)
        )
        val description = decodeEntities(
            extractMetaContent(html, "og:description")
                ?: extractMetaContent(html, "twitter:description")
        )
        val rawImageUrl = extractMetaContent(html, "og:image")
            ?: extractMetaContent(html, "twitter:image")
        // Guard the image URL too — it is handed to Coil, a second internal-fetch vector.
        val imageUrl = rawImageUrl?.takeIf { UrlSafety.isSafeRemoteUrl(it) }
        val siteName = decodeEntities(extractMetaContent(html, "og:site_name"))

        OgMetadata(title, description, imageUrl, siteName)
    } catch (_: Exception) {
        empty
    }
}

/**
 * Decode the HTML character references in an OpenGraph value.
 *
 * OpenGraph values are HTML attribute contents, so they arrive encoded
 * ("Bob&#39;s blog"). The platform parser handles both named and numeric forms,
 * so there is no table to keep. It also collapses whitespace and drops any
 * stray markup, which is what a one-line preview wants anyway. Blank after
 * decoding is treated as absent rather than shown as an empty line.
 */
private fun decodeEntities(value: String?): String? {
    if (value.isNullOrBlank()) return null
    return HtmlCompat.fromHtml(value, HtmlCompat.FROM_HTML_MODE_LEGACY)
        .toString()
        .trim()
        .takeIf { it.isNotEmpty() }
}

private val META_REGEX = Regex(
    """<meta[^>]*(?:property|name)=["']([^"']+)["'][^>]*content=["']([^"']+)["']""",
    setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
)
private val META_REGEX_REVERSE = Regex(
    """<meta[^>]*content=["']([^"']+)["'][^>]*(?:property|name)=["']([^"']+)["']""",
    setOf(RegexOption.IGNORE_CASE, RegexOption.DOT_MATCHES_ALL),
)
private val TITLE_REGEX = Regex(
    """<title[^>]*>([^<]+)</title>""",
    RegexOption.IGNORE_CASE,
)

private fun extractMetaContent(html: String, property: String): String? {
    for (match in META_REGEX.findAllOnce(html)) {
        if (match.groupValues[1].equals(property, ignoreCase = true)) {
            return match.groupValues[2].trim().takeIf { it.isNotBlank() }
        }
    }
    for (match in META_REGEX_REVERSE.findAllOnce(html)) {
        if (match.groupValues[2].equals(property, ignoreCase = true)) {
            return match.groupValues[1].trim().takeIf { it.isNotBlank() }
        }
    }
    return null
}

private fun extractHtmlTitle(html: String): String? {
    return TITLE_REGEX.find(html)?.groupValues?.get(1)?.trim()?.takeIf { it.isNotBlank() }
}
