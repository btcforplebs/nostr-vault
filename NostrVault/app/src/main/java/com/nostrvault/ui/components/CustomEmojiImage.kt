package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.size
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.SecondaryText
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.unit.Dp
import androidx.compose.ui.unit.TextUnit
import androidx.compose.ui.unit.dp
import coil.compose.AsyncImage
import coil.request.ImageRequest
import com.nostrvault.service.CustomEmoji

/**
 * A NIP-30 custom emoji's image, square, read out as its shortcode, drawn from
 * the vault's copy when Save copies kept one ([EmojiLocalCopies]). When the
 * image can't load (offline, a dead link) its shortcode shows instead, so a
 * slot is never blank.
 */
@Composable
fun CustomEmojiImage(emoji: CustomEmoji, size: Dp, modifier: Modifier = Modifier) {
    val context = LocalContext.current
    // The vault's own copy first (Save copies), the link only without one.
    val copies by com.nostrvault.service.emoji.EmojiLocalCopies.byUrl.collectAsState()
    val source: Any = copies[emoji.url] ?: emoji.url
    var failed by remember(source) { mutableStateOf(false) }
    Box(
        contentAlignment = Alignment.Center,
        modifier = modifier
            .size(size)
            .semantics { contentDescription = emoji.content },
    ) {
        if (failed) {
            Text(
                text = emoji.shortcode,
                color = SecondaryText,
                fontSize = (size.value * 0.3f).coerceAtLeast(7f).sp,
                maxLines = 1,
                overflow = TextOverflow.Ellipsis,
            )
        } else {
            AsyncImage(
                // iOS #3847: decoded at 96 px, and a file over 2 MB is not downloaded (ImageByteCap).
                model = remember(source) {
                    ImageRequest.Builder(context).data(source).size(CustomEmoji.DECODE_PX)
                        .addHeader(com.nostrvault.service.ImageByteCap.HEADER, CustomEmoji.MAX_FILE_BYTES.toString())
                        .build()
                },
                contentDescription = null,
                contentScale = ContentScale.Fit,
                onError = { failed = true },
                modifier = Modifier.size(size),
            )
        }
    }
}

/**
 * One reaction as the app draws it: [custom]'s image when it has one, else
 * [emoji] as text. [fontSize] sizes both, so a custom emoji sits in a row
 * of Unicode ones at the same height.
 */
@Composable
fun ReactionGlyph(emoji: String, custom: CustomEmoji?, fontSize: TextUnit, modifier: Modifier = Modifier) {
    if (custom != null) {
        CustomEmojiImage(custom, size = (fontSize.value * 1.25f).dp, modifier = modifier)
    } else {
        Text(emoji, fontSize = fontSize, modifier = modifier)
    }
}
