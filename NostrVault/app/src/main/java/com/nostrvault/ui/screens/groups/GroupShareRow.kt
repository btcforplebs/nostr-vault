package com.nostrvault.ui.screens.groups

import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupLink
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText

/**
 * Share group, for every member (one-tap Join part 1; Logen 12-04): the
 * https `/g/` link first, then the app link and the `host'id`, with no code.
 * It makes no invite code (an admin's Share invite does that). Opening the link
 * shows the group's preview; a closed group still needs a code or an admin.
 * Web twin: the Share group button in GroupInfo.
 */
@Composable
internal fun GroupShareRow(ref: GroupRef, name: String, relayKey: String?) {
    val context = LocalContext.current
    val accent = LocalNostrVaultColors.current.primary
    Column(
        Modifier.fillMaxWidth().padding(top = 20.dp).background(SecondaryGroupedBg, RoundedCornerShape(12.dp))
            .clickable {
                val send = Intent(Intent.ACTION_SEND).apply {
                    type = "text/plain"
                    putExtra(Intent.EXTRA_TEXT, GroupLink.shareText(name, ref, relayKey))
                }
                context.startActivity(Intent.createChooser(send, "Share group"))
            }
            .padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Text("Share group", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
        Text("A link that opens this group, for anyone", color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 2.dp))
    }
}
