package com.nostrvault.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.input.TextFieldState
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.BareNostrRefs
import com.nostrvault.data.model.PlainPostCodes
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryText

/**
 * Over a composer's buttons while its [text] holds a post's code without
 * `nostr:`: Show the post puts `nostr:` in front of it ([onShow]), Keep as a
 * link leaves it and puts the bar away. No choice is a link too, and nothing
 * here holds up Post or Send. One code at a time, named when there are
 * several. For posts, replies and messages; the same bar and words in every
 * app. Apple twin: `PlainRefBar.swift`; web: `components/PlainRefBar.jsx`.
 *
 * [isShown] is false while the post or message is going out.
 */
@Composable
internal fun PlainRefBar(text: String, isShown: Boolean, onShow: (String) -> Unit, modifier: Modifier = Modifier) {
    val codes = remember(text) { PlainPostCodes.codes(text) }
    // The codes to leave as links, while they are in the text.
    var kept by rememberSaveable { mutableStateOf(emptyList<String>()) }
    LaunchedEffect(codes) { if (kept.any { it !in codes }) kept = kept.filter { it in codes } }
    val open = codes - kept.toSet()
    val code = open.firstOrNull()
    if (!isShown || code == null) return
    val label = BareNostrRefs.label(code)
    Column(modifier.widthIn(max = 560.dp).fillMaxWidth().semantics { contentDescription = "Link $label" }) {
        if (open.size > 1) {
            Text(
                label,
                color = SecondaryText,
                fontSize = 12.sp,
                fontWeight = FontWeight.Medium,
                fontFamily = FontFamily.Monospace,
                modifier = Modifier.clearAndSetSemantics {},
            )
        }
        Row(horizontalArrangement = Arrangement.spacedBy(8.dp), verticalAlignment = Alignment.CenterVertically) {
            Choice("Show the post") { onShow(code) }
            Choice("Keep as a link") { kept = kept + code }
        }
    }
}

@Composable
private fun RowScope.Choice(title: String, onClick: () -> Unit) {
    val colors = LocalNostrVaultColors.current
    Surface(
        onClick = onClick,
        shape = RoundedCornerShape(17.dp),
        color = colors.primary.copy(alpha = 0.1f),
        contentColor = colors.primaryText,
        border = BorderStroke(1.dp, colors.primary.copy(alpha = 0.35f)),
        modifier = Modifier.weight(1f),
    ) {
        Box(Modifier.heightIn(min = 34.dp).padding(horizontal = 8.dp, vertical = 4.dp), contentAlignment = Alignment.Center) {
            Text(title, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, textAlign = TextAlign.Center)
        }
    }
}

/** This text with [code] shown as the post, the cursor or selection at its place in the words. */
internal fun TextFieldValue.showingPost(code: String): TextFieldValue =
    TextFieldValue(PlainPostCodes.showing(code, text), selection.showingPost(code, text))

/** The same for a message box, in one edit. */
internal fun TextFieldState.showPost(code: String) = edit {
    val old = toString()
    val cursor = selection.showingPost(code, old)
    PlainPostCodes.ranges(code, old).asReversed().forEach { replace(it.first, it.last + 1, PlainPostCodes.shown(code)) }
    selection = cursor
}

private fun TextRange.showingPost(code: String, text: String) =
    TextRange(PlainPostCodes.cursor(start, code, text), PlainPostCodes.cursor(end, code, text))
