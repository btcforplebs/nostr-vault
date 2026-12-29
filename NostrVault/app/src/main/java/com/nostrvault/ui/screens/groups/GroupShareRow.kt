package com.nostrvault.ui.screens.groups

import android.content.ClipData
import android.content.ClipboardManager
import android.content.Context
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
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
 * shows the group's page; an invite-only group still needs a code or an admin.
 * Apple twin: Views/Groups/GroupShareSection.swift.
 */
internal object GroupShare {
    fun text(ref: GroupRef, name: String, viewModel: GroupsViewModel): String =
        GroupLink.shareText(name, ref, viewModel.groups.relayKey(ref.relayUrl))

    fun share(context: Context, text: String, title: String = "Share group") {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_TEXT, text)
        }
        context.startActivity(Intent.createChooser(send, title))
    }

    fun copy(context: Context, text: String) {
        context.getSystemService(ClipboardManager::class.java)?.setPrimaryClip(ClipData.newPlainText("Group link", text))
    }
}

/** Share and Copy group link, in Group settings. */
@Composable
internal fun GroupShareRow(ref: GroupRef, name: String, viewModel: GroupsViewModel) {
    val context = LocalContext.current
    val accent = LocalNostrVaultColors.current.primary
    var copied by remember { mutableStateOf(false) }
    Column(Modifier.fillMaxWidth().padding(top = 20.dp).clip(RoundedCornerShape(12.dp)).background(SecondaryGroupedBg)) {
        Column(
            Modifier.fillMaxWidth().clickable { GroupShare.share(context, GroupShare.text(ref, name, viewModel)) }
                .padding(horizontal = 16.dp, vertical = 12.dp),
        ) {
            Text("Share group", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold)
            Text("A link that opens this group, for anyone", color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 2.dp))
        }
        HorizontalDivider(Modifier.padding(horizontal = 16.dp))
        Text(
            if (copied) "Copied" else "Copy group link", color = accent, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.fillMaxWidth().clickable { GroupShare.copy(context, GroupShare.text(ref, name, viewModel)); copied = true }
                .padding(horizontal = 16.dp, vertical = 12.dp),
        )
    }
}
