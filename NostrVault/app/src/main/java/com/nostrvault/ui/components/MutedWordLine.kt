package com.nostrvault.ui.components

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.outlined.VisibilityOff
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedNote
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg

/**
 * Feed notes shown with Show although a muted word hides them, kept until
 * the app restarts (Logen 2026-12-13 61e5f4b6). Only word-only hides land
 * here: a muted person, thread or hashtag never gets a Show.
 * iOS/Mac (Ted) and web (Tara) keep the same rule.
 */
object RevealedMutedNotes {
    private val ids = mutableStateMapOf<String, Unit>()

    fun isRevealed(id: String): Boolean = id in ids

    fun reveal(id: String) { ids[id] = Unit }
}

/**
 * Whether [note] draws as [MutedWordLine]: hidden only by a muted word and
 * not yet revealed with Show. Recomposes when the mute list or the revealed
 * set changes.
 */
@Composable
fun rememberHiddenByMutedWord(note: FeedNote): Boolean {
    val mutes = rememberFeedMuteCheck()
    if (mutes.isEmpty || LocalMutedThreadShown.current) return false
    val wordOnly = remember(mutes, note.id, note.content) { mutes.hidesByWordOnly(note) }
    return wordOnly && !RevealedMutedNotes.isRevealed(note.id)
}

/** The slim line a feed note hidden only by a muted word shows; Show reveals it in place. */
@Composable
fun MutedWordLine(noteId: String, modifier: Modifier = Modifier) =
    MutedLine(MUTED_WORD_TEXT, "feed.mutedWord", { RevealedMutedNotes.reveal(noteId) }, modifier)

/** One slim line saying what is hidden, with Show. */
@Composable
internal fun MutedLine(text: String, tag: String, onShow: () -> Unit, modifier: Modifier = Modifier) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = modifier
            .fillMaxWidth()
            .clip(RoundedCornerShape(8.dp))
            .background(TertiaryGroupedBg)
            .clickable(onClick = onShow)
            .padding(horizontal = 10.dp, vertical = 8.dp)
            .testTag(tag),
    ) {
        Icon(
            Icons.Outlined.VisibilityOff,
            contentDescription = null,
            tint = SecondaryText,
            modifier = Modifier.size(14.dp),
        )
        Spacer(Modifier.width(8.dp))
        Text(text = text, color = SecondaryText, fontSize = 13.sp, modifier = Modifier.weight(1f))
        Text(
            text = "Show",
            color = LocalNostrVaultColors.current.primary,
            fontSize = 13.sp,
            fontWeight = FontWeight.SemiBold,
        )
    }
}

/** Same words as Apple and web. */
const val MUTED_WORD_TEXT = "Hidden: muted word"
