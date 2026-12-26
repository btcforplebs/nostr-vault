package com.nostrvault.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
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
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.LocalUriHandler
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.MediaPolicy
import com.nostrvault.fips.FipsPreviews
import com.nostrvault.fips.FipsPreviewsEntryPoint
import com.nostrvault.fips.MeshPageRules
import com.nostrvault.service.rememberLowData
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.LocalOledMode
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.Surface3
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.ui.theme.TertiaryText
import com.nostrvault.util.LinkPreviewPrefs
import dagger.hilt.android.EntryPointAccessors

/** What a `.fips` card says under its address before it has a page to show. The words are the same on iPhone and Mac. */
internal fun fipsCardLine(state: FipsPreviews.State?): String = when (state) {
    null -> "Tap to load"
    FipsPreviews.State.Loading, is FipsPreviews.State.Loaded -> "Loading…"
    FipsPreviews.State.Unreached -> "Couldn't reach this site"
    FipsPreviews.State.Nothing -> "No preview on this site"
    FipsPreviews.State.MeshOff -> "The mesh is off"
}

/**
 * A `.fips` link's card. Drawing it asks nothing of anyone: the site's owner would see this device's FIPS address, so
 * the page is read only once the card is tapped ([FipsPreviews]). Loaded, a tap opens the link; before that the
 * arrow does. When nothing could be shown the card says why, and a tap tries again.
 */
@Composable
internal fun FipsLinkCard(url: String, modifier: Modifier = Modifier) {
    val site = remember(url) { FipsPreviews.siteOf(url) }
    if (site == null) {
        // Another port, or not an npub: there is nothing a card may load.
        LinkFallbackCard(url, modifier)
        return
    }
    val context = LocalContext.current.applicationContext
    val previews = remember { EntryPointAccessors.fromApplication(context, FipsPreviewsEntryPoint::class.java).fipsPreviews() }
    val states by previews.states.collectAsState()
    val state = states[site]
    val address = remember(site) { MeshPageRules.shown(site) }
    if (state is FipsPreviews.State.Loaded) {
        FilledLinkCard(
            url = url,
            title = state.page.title,
            description = state.page.description,
            site = state.page.siteName ?: address,
            picture = if (state.picture == null && !state.loadingPicture) null else { shape ->
                state.picture?.let { Image(it, contentDescription = null, contentScale = ContentScale.Crop, modifier = shape) }
                    ?: Box(shape.background(Surface3))
            },
            modifier = modifier,
        )
        return
    }
    // Low data shows no card pictures, so none is fetched.
    val picture = MediaPolicy.loadsDecor(rememberLowData())
    val line = fipsCardLine(state)
    val oled = LocalOledMode.current
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(
            if (oled) 0.8.dp else 0.5.dp,
            LocalNostrVaultColors.current.primary.copy(alpha = if (oled) 0.18f else 0.12f),
        ),
        modifier = modifier
            .fillMaxWidth()
            .clickable(
                enabled = state != FipsPreviews.State.Loading,
                role = Role.Button,
                onClickLabel = if (state == null) "Load preview" else "Try again",
            ) { previews.load(site, picture) { LinkPreviewPrefs.loads(context) } }
            .semantics(mergeDescendants = true) { contentDescription = "Link to $address. $line" },
    ) {
        // As tall as the loaded card, so nothing below moves.
        CardSpace(CardShape.LINK, Modifier.padding(10.dp), Alignment.CenterStart) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(
                    NostrVaultIcons.LinkIcon,
                    contentDescription = null,
                    tint = LocalNostrVaultColors.current.primary,
                    modifier = Modifier.padding(start = 2.dp).size(16.dp),
                )
                Spacer(Modifier.width(8.dp))
                Column(Modifier.weight(1f)) {
                    Text(address, color = PrimaryText, fontSize = 13.sp, fontWeight = FontWeight.Medium, maxLines = 1, overflow = TextOverflow.Ellipsis)
                    Spacer(Modifier.height(2.dp))
                    Text(
                        if (state == null || state == FipsPreviews.State.Loading) line else "$line · Try again",
                        color = SecondaryText,
                        fontSize = 12.sp,
                        lineHeight = 16.sp,
                        // Two with large text; the room held for the loaded card fits them.
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
                OpenArrow(url)
            }
        }
    }
}

/** Opens [url] as a tap on any link does, without loading its preview. */
@Composable
private fun OpenArrow(url: String) {
    val uriHandler = LocalUriHandler.current
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .size(48.dp)
            .clickable(role = Role.Button) { try { uriHandler.openUri(url) } catch (_: Exception) {} }
            .semantics { contentDescription = "Open link" },
    ) {
        Text("↗", color = TertiaryText, fontSize = 15.sp)
    }
}
