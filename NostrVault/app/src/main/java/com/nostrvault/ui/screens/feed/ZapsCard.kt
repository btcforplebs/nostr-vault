package com.nostrvault.ui.screens.feed

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Icon
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalDensity
import androidx.compose.ui.platform.LocalLayoutDirection
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.clearAndSetSemantics
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.onClick
import androidx.compose.ui.semantics.role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.LayoutDirection
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.ZapDay
import com.nostrvault.ui.theme.*

/** The arrow of zaps you sent, brighter than the pill's colour so it reads on the card. */
internal val ZapSentTint = Color(0xFFFF7A45)

/** Text so big that two numbers no longer fit next to each other. */
@Composable
internal fun isLargeText(): Boolean = LocalDensity.current.fontScale >= 1.3f

/** What a side's number says, for the eye and for TalkBack. */
internal object ZapWords {
    fun sats(n: Long): String = "%,d".format(n)
    fun label(side: ZapSide) = if (side == ZapSide.TO_YOU) "sats zapped to you" else "sats you zapped"
    fun retry(side: ZapSide) = if (side == ZapSide.TO_YOU) "zaps to you · Try again" else "zaps you sent · Try again"
    fun spoken(side: ZapSide, n: Long?) =
        if (n == null) "Couldn’t check ${retry(side).replace(" · ", ". ")}" else "${sats(n)} ${label(side)}, last 24 hours"
}

/** The dashboard's zaps: the lightning pill, and the number of each side under it. */
@Composable
internal fun ZapsCard(day: ZapDay, onOpen: (ZapSide) -> Unit, onRetry: () -> Unit) {
    val toYou = day.satsToYou
    val sent = day.satsSent
    val large = isLargeText()
    val tap: (ZapSide) -> Unit = { side -> if ((if (side == ZapSide.TO_YOU) toYou else sent) == null) onRetry() else onOpen(side) }
    // "To you" is always the left end of the pill, so its number stays under it in any language.
    CompositionLocalProvider(LocalLayoutDirection provides LayoutDirection.Ltr) {
        Column(
            Modifier
                .fillMaxWidth()
                .clip(RoundedCornerShape(12.dp))
                .background(SecondaryGroupedBg)
                .padding(14.dp),
        ) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Icon(NostrVaultIcons.Zap, contentDescription = null, tint = ZapOrange, modifier = Modifier.size(18.dp))
                Spacer(Modifier.width(6.dp))
                Text("Zaps", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold, color = PrimaryText)
                if (!large) {
                    Spacer(Modifier.weight(1f))
                    Text("last 24 hours", style = MaterialTheme.typography.labelMedium, color = SecondaryText)
                }
            }
            if (large) Text("last 24 hours", style = MaterialTheme.typography.labelMedium, color = SecondaryText)
            ZapPill(toYou, sent, tap, Modifier.padding(top = 8.dp, bottom = 6.dp))
            // Two long numbers don't fit side by side either.
            if (large || maxOf(toYou ?: 0, sent ?: 0) >= 10_000_000) {
                ZapNumber(ZapSide.TO_YOU, toYou, atEnd = false, Modifier.fillMaxWidth()) { tap(ZapSide.TO_YOU) }
                Spacer(Modifier.height(10.dp))
                ZapNumber(ZapSide.SENT, sent, atEnd = false, Modifier.fillMaxWidth()) { tap(ZapSide.SENT) }
            } else {
                Row(horizontalArrangement = Arrangement.spacedBy(12.dp)) {
                    ZapNumber(ZapSide.TO_YOU, toYou, atEnd = false, Modifier.weight(1f)) { tap(ZapSide.TO_YOU) }
                    ZapNumber(ZapSide.SENT, sent, atEnd = true, Modifier.weight(1f)) { tap(ZapSide.SENT) }
                }
            }
            if (toYou == 0L && sent == 0L) {
                Text(
                    "No zaps in the last 24 hours", style = MaterialTheme.typography.bodySmall, color = SecondaryText,
                    textAlign = TextAlign.Center, modifier = Modifier.fillMaxWidth().padding(top = 8.dp),
                )
            }
        }
    }
}

@Composable
private fun ZapNumber(side: ZapSide, sats: Long?, atEnd: Boolean, modifier: Modifier, onClick: () -> Unit) {
    Column(
        modifier
            .clip(RoundedCornerShape(8.dp))
            .clickable(onClick = onClick)
            .heightIn(min = 48.dp)
            .clearAndSetSemantics {
                contentDescription = ZapWords.spoken(side, sats)
                role = Role.Button
                onClick { onClick(); true }
            },
        horizontalAlignment = if (atEnd) Alignment.End else Alignment.Start,
    ) {
        if (sats == null) {
            Text("Couldn’t check", fontSize = 17.sp, lineHeight = 30.sp, fontWeight = FontWeight.SemiBold, color = PrimaryText)
            Text(ZapWords.retry(side), style = MaterialTheme.typography.bodySmall, color = SecondaryText, textAlign = if (atEnd) TextAlign.End else TextAlign.Start)
        } else {
            Row(verticalAlignment = Alignment.CenterVertically) {
                ZapArrow(side, 18)
                Spacer(Modifier.width(5.dp))
                Text(ZapWords.sats(sats), fontSize = 26.sp, lineHeight = 30.sp, fontWeight = FontWeight.Bold, color = PrimaryText, maxLines = 1)
            }
            Text(ZapWords.label(side), style = MaterialTheme.typography.bodySmall, color = SecondaryText)
        }
    }
}

/** In from the outside, or out: said by the arrow too, not only by its colour. */
@Composable
internal fun ZapArrow(side: ZapSide, size: Int) = Icon(
    if (side == ZapSide.TO_YOU) NostrVaultIcons.Incoming else NostrVaultIcons.Outgoing, contentDescription = null,
    tint = if (side == ZapSide.TO_YOU) ZapOrange else ZapSentTint, modifier = Modifier.size(size.dp),
)
