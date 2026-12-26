package com.nostrvault.ui.components

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.ui.theme.BorderStrong
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.Ink
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryGroupedBg
import com.nostrvault.ui.theme.ZapOrange

/** What [LightningInvoiceCard] shows inside a chat bubble. */
internal data class MessageInvoice(
    val amount: String,
    /** "Expires in 40 min", "Expired" or "Paid". */
    val status: String,
    /** What it is for, in the payee's words. */
    val memo: String?,
    /** Why it can't be paid now, or what to know first. */
    val note: String?,
    val failed: Boolean,
    val expired: Boolean,
    /** The Pay button's words; null draws no Pay button. */
    val pay: String?,
    val payEnabled: Boolean,
    val copied: Boolean,
)

/**
 * [LightningInvoiceCard] as a message shows it: one height, whatever it says
 * and whatever a payment does. It only draws; [onPay] asks to confirm there.
 */
@Composable
internal fun MessageInvoiceView(invoice: MessageInvoice, onPay: () -> Unit, onCopy: () -> Unit, modifier: Modifier = Modifier) {
    Surface(
        shape = RoundedCornerShape(8.dp),
        color = TertiaryGroupedBg,
        border = BorderStroke(1.dp, BorderStrong),
        modifier = modifier.fillMaxWidth(),
    ) {
        Column(Modifier.padding(10.dp)) {
            CardSpace(SHAPE) {
                Column {
                    CardText("Lightning invoice", SHAPE.lines[0], color = SecondaryText)
                    CardText(invoice.amount, SHAPE.lines[1], color = if (invoice.expired) SecondaryText else PrimaryText)
                    CardText(invoice.status, SHAPE.lines[2], color = if (invoice.expired) ErrorRed.copy(alpha = 0.85f) else SecondaryText)
                    // Two lines for the memo and the note; either alone may take both, a failure always does.
                    val memo = invoice.memo?.takeIf { !invoice.failed }
                    val alone = memo == null || invoice.note == null
                    memo?.let { CardText(it.replace('\n', ' '), SHAPE.lines[3], color = PrimaryText, maxLines = if (alone) 2 else 1) }
                    invoice.note?.let {
                        CardText(
                            it, SHAPE.lines[3], maxLines = if (alone) 2 else 1,
                            color = if (invoice.failed) ErrorRed.copy(alpha = 0.85f) else SecondaryText,
                        )
                    }
                }
            }
            Spacer(Modifier.height(8.dp))
            Row(horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                invoice.pay?.let { MessagePill(it, lit = invoice.payEnabled, onTap = onPay.takeIf { invoice.payEnabled }) }
                MessagePill(if (invoice.copied) "Copied" else "Copy", lit = false, onTap = onCopy)
            }
        }
    }
}

/** A button inside a message's card; [onTap] null is one that can't be tapped now. */
@Composable
internal fun RowScope.MessagePill(text: String, lit: Boolean, onTap: (() -> Unit)?) {
    Box(
        contentAlignment = Alignment.Center,
        modifier = Modifier
            .weight(1f)
            .heightIn(min = 36.dp)
            .clip(CircleShape)
            .background(if (lit) ZapOrange else Ink.copy(alpha = 0.08f))
            .then(if (onTap != null) Modifier.tapNotHold(onTap) else Modifier)
            .padding(horizontal = 8.dp, vertical = 8.dp),
    ) {
        CardText(
            text, PILL,
            color = if (lit) Color.Black else if (onTap != null) PrimaryText else SecondaryText,
        )
    }
}

private val PILL = CardShape.Line(14.sp, 20.sp, FontWeight.SemiBold)

/** What it is, the amount, the time left, and two lines for what it is for. */
private val SHAPE = CardShape(
    spacing = 0.dp,
    lines = listOf(
        CardShape.Line(12.sp, 16.sp, FontWeight.SemiBold),
        CardShape.Line(20.sp, 26.sp, FontWeight.Bold),
        CardShape.Line(12.sp, 16.sp),
        CardShape.Line(13.sp, 18.sp, count = 2),
    ),
)
