package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupMemberWebCheck
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WizardOrange

/**
 * The join screen's warning about who is in a group ([GroupMemberWebCheck]):
 * "12 members are outside your web · 2 people you blocked or muted are here",
 * or, when the relay hides the member list ([members] null), that it can't be
 * checked. Shows nothing when every member is inside your web. Never blocks Join.
 * Apple twin: Views/Groups/GroupMemberWebWarning.swift.
 */
@Composable
fun GroupMemberWebWarning(members: List<String>?, viewModel: GroupsViewModel) {
    val trusted by viewModel.memberTrust.collectAsState()
    val blocked by viewModel.blocked.collectAsState()
    if (members == null) {
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 10.dp)) {
            Icon(NostrVaultIcons.PeopleOutline, null, tint = SecondaryText, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(GroupMemberWebCheck.HIDDEN_LINE, color = SecondaryText, fontSize = 13.sp)
        }
        return
    }
    val ready by viewModel.webReady.collectAsState()
    if (!ready) {
        // iOS #3277: counted before the web loads, nearly everyone reads as outside it.
        Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.padding(top = 10.dp)) {
            Icon(NostrVaultIcons.PeopleOutline, null, tint = SecondaryText, modifier = Modifier.size(16.dp))
            Spacer(Modifier.width(6.dp))
            Text(GroupMemberWebCheck.CHECKING_LINE, color = SecondaryText, fontSize = 13.sp)
        }
        return
    }
    val counts = remember(members, trusted, blocked) {
        GroupMemberWebCheck.counts(members, trusted, blocked, viewModel.ownAccounts())
    } ?: return
    val line = GroupMemberWebCheck.line(counts) ?: return
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.padding(top = 10.dp).testTag("group-preview-web-warning"),
    ) {
        Icon(
            if (counts.blocked > 0) NostrVaultIcons.Blocked else NostrVaultIcons.Alert, null,
            tint = WizardOrange, modifier = Modifier.size(16.dp),
        )
        Spacer(Modifier.width(6.dp))
        Text(line, color = WizardOrange, fontSize = 13.sp)
    }
}
