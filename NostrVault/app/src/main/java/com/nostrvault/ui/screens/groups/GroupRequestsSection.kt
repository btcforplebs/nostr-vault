package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupRequests
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText

/**
 * Closed groups this account asked to join that no admin has approved yet
 * (one-tap Join part 1; Logen 12-04): one "Requested" row each, above the
 * groups. A tap opens the preview, where Cancel request is. The row turns into
 * the group when the relay adds us (GroupRequests). Web twin: the requests in
 * GroupsSection.jsx.
 */
internal fun LazyListScope.groupRequestsSection(
    requests: List<GroupRequests.Request>,
    states: Map<GroupRef, GroupService.GroupState>,
    allowLoopback: Boolean,
    onClick: (GroupRef) -> Unit,
) {
    val rows = requests.mapNotNull { r -> r.ref(allowLoopback)?.let { it to r } }
    items(items = rows, key = { "group-request:" + it.first.relayUrl + "|" + it.first.groupId }) { (ref, r) ->
        val info = states[ref]?.info
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier
                .fillMaxWidth()
                .background(SecondaryGroupedBg)
                .clickable { onClick(ref) }
                .padding(horizontal = 16.dp, vertical = 18.dp),
        ) {
            GroupPicture(info?.pictureUrl, 52.dp)
            Spacer(Modifier.width(14.dp))
            Column(Modifier.weight(1f)) {
                Text(
                    info?.name ?: r.name ?: ref.groupId,
                    color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold,
                    maxLines = 1, overflow = TextOverflow.Ellipsis,
                )
                Spacer(Modifier.height(5.dp))
                Text("Requested · waiting for an admin", color = SecondaryText, fontSize = 13.sp)
            }
            Spacer(Modifier.width(8.dp))
            Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
        }
    }
}
