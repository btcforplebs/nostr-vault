package com.nostrvault.ui.components

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.util.LruCache
import androidx.compose.foundation.Image
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.text.InlineTextContent
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.Placeholder
import androidx.compose.ui.text.PlaceholderVerticalAlign
import androidx.compose.ui.unit.em
import coil.imageLoader
import com.nostrvault.service.CustomEmoji
import com.nostrvault.service.emoji.EmojiLocalCopies
import java.io.File
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/*
 * Pictures a message may show without asking for them: read from a file this
 * device already has, never fetched.
 */

/** [url]'s picture from the image cache, at least [px] on its short side when it is that big; null when it isn't there. */
@OptIn(coil.annotation.ExperimentalCoilApi::class)
internal fun savedPicture(context: Context, url: String, px: Int, maxBytes: Long = Long.MAX_VALUE): Bitmap? =
    context.imageLoader.diskCache?.openSnapshot(url)?.use { decode(it.data.toFile(), px, maxBytes) }

private fun decode(file: File, px: Int, maxBytes: Long): Bitmap? {
    if (file.length() > maxBytes) return null
    val size = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    BitmapFactory.decodeFile(file.path, size)
    var sample = 1
    while (minOf(size.outWidth, size.outHeight) / (sample * 2) >= px) sample *= 2
    return BitmapFactory.decodeFile(file.path, BitmapFactory.Options().apply { inSampleSize = sample })
}

/** Emoji already read, so a message scrolled back to draws them at once. */
private val readEmoji = LruCache<String, ImageBitmap>(200)

private fun readEmoji(context: Context, url: String, copy: File?): ImageBitmap? = readEmoji.get(url) ?: runCatching {
    copy?.let { decode(it, CustomEmoji.DECODE_PX, CustomEmoji.MAX_FILE_BYTES) }
        ?: savedPicture(context, url, CustomEmoji.DECODE_PX, CustomEmoji.MAX_FILE_BYTES)
}.getOrNull()?.asImageBitmap()?.also { readEmoji.put(url, it) }

/** The pictures of [emoji] this device has, by link: the vault's copies (your own sets) and the image cache. */
@Composable
internal fun rememberMessageEmoji(emoji: List<CustomEmoji>): Map<String, ImageBitmap> {
    if (emoji.isEmpty()) return emptyMap()
    val context = LocalContext.current
    val copies by EmojiLocalCopies.byUrl.collectAsState()
    val pictures by produceState(emoji.mapNotNull { e -> readEmoji.get(e.url)?.let { e.url to it } }.toMap(), emoji, copies) {
        value = withContext(Dispatchers.IO) {
            emoji.mapNotNull { e -> readEmoji(context, e.url, copies[e.url])?.let { e.url to it } }.toMap()
        }
    }
    return pictures
}

/** The inline pictures for a message's text, a little over a line tall as in a post, by link. */
internal fun messageEmojiContent(pictures: Map<String, ImageBitmap>): Map<String, InlineTextContent> = pictures.mapValues { (_, picture) ->
    InlineTextContent(Placeholder(1.25.em, 1.25.em, PlaceholderVerticalAlign.TextCenter)) { name ->
        Image(picture, contentDescription = name, contentScale = ContentScale.Fit, modifier = Modifier.fillMaxSize())
    }
}
