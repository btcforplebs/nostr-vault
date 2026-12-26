package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.LazyListScope
import androidx.compose.foundation.lazy.items
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.groups.GroupMember
import com.nostrvault.data.model.groups.GroupPage
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.GroupService
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.WindowBackground
import kotlinx.coroutines.launch

/**
 * Everyone in a group: admins, who you follow, then the rest. Admins remove
 * someone here. Apple twin: Views/Groups/GroupPeopleView.swift.
 */
@Composable
internal fun GroupPeopleView(
    ref: GroupRef,
    people: GroupPage.People,
    state: GroupService.GroupState?,
    isAdmin: Boolean,
    profiles: Map<String, FeedProfile>,
    web: GroupPageWeb,
    viewModel: GroupsViewModel,
    onProfile: (String) -> Unit,
    onBack: () -> Unit,
) {
    val removal = rememberGroupMemberRemoval(ref, isAdmin, profiles, viewModel)
    fun LazyListScope.section(title: String, list: List<GroupMember>, note: (GroupMember) -> String) {
        if (list.isEmpty()) return
        item(key = title) { Text(title, color = SecondaryText, fontSize = 13.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 14.dp, top = 18.dp, bottom = 4.dp)) }
        items(list, key = { it.pubkey }) { member ->
            GroupPersonRow(member.pubkey, note(member), profiles, web, viewModel, onProfile, removal.ask?.takeIf { member.pubkey != viewModel.groups.account }?.let { ask -> { ask(member.pubkey) } })
        }
    }
    Scaffold(topBar = { GroupSubPageBar("People", onBack) }, containerColor = WindowBackground) { padding ->
        LazyColumn(Modifier.fillMaxSize().padding(padding)) {
            removal.failure?.let { why -> item(key = "failure") { Text(why, color = ErrorRed, fontSize = 13.sp, modifier = Modifier.padding(14.dp)) } }
            section("Admins", people.admins, GroupPage::role)
            section("You follow", people.follows) { it.roles.joinToString(", ") }
            section("Everyone else", people.others) { it.roles.joinToString(", ") }
            if (state?.members == null && state?.metadataLoaded == true) item(key = "hidden") {
                Text("Members hidden by the relay.", color = SecondaryText, fontSize = 14.sp, modifier = Modifier.padding(14.dp))
            }
        }
    }
}

/** An admin's Remove: [ask] shows the confirm (null for everyone else), and [failure] says why the last one didn't work. */
internal class GroupMemberRemoval(val ask: ((String) -> Unit)?, val failure: String?)

@Composable
internal fun rememberGroupMemberRemoval(ref: GroupRef, isAdmin: Boolean, profiles: Map<String, FeedProfile>, viewModel: GroupsViewModel): GroupMemberRemoval {
    var removing by remember { mutableStateOf<String?>(null) }
    var failure by remember { mutableStateOf<String?>(null) }
    val scope = rememberCoroutineScope()
    removing?.let { pk ->
        GroupRemoveMemberDialog(
            name = viewModel.memberName(pk, profiles),
            onConfirm = {
                removing = null
                failure = null
                scope.launch { failure = viewModel.groups.admin.remove(ref, pk)?.let { "Not removed: $it" } }
            },
            onDismiss = { removing = null },
        )
    }
    // Never yourself: Leave does that.
    return GroupMemberRemoval(if (isAdmin) { pk -> if (pk != viewModel.groups.account) removing = pk } else null, failure)
}
