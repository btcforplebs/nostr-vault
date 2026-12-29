package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontFamily
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.service.groups.RelayPageStore
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText
import com.nostrvault.util.CleanMode

/**
 * Where the group lives: a tap opens the relay's page, a long press copies the
 * group's address. Apple twin: Views/Groups/GroupPageRelayCard.swift.
 */
@OptIn(ExperimentalFoundationApi::class)
@Composable
internal fun GroupPageRelayCard(ref: GroupRef, viewModel: GroupsViewModel, onRelay: () -> Unit) {
    val pages by viewModel.groups.relayPages.entries.collectAsState()
    val context = LocalContext.current
    var menu by remember { mutableStateOf(false) }
    GroupPageSection("Relay") {
        GroupPageCard {
            Box {
                Row(
                    verticalAlignment = Alignment.CenterVertically,
                    modifier = Modifier.combinedClickable(
                        role = Role.Button, onClickLabel = "Open relay page",
                        onLongClickLabel = "Copy address", onLongClick = { menu = true }, onClick = onRelay,
                    ).padding(14.dp),
                ) {
                    GroupPageMark(NostrVaultIcons.SettingsMediaServers)
                    Column(Modifier.weight(1f).padding(horizontal = 12.dp)) {
                        Text(
                            CleanMode.shown(RelayPageStore.name(ref.relayUrl, pages[ref.relayUrl]?.info)),
                            color = PrimaryText, fontSize = 15.sp, fontWeight = FontWeight.SemiBold, maxLines = 1, overflow = TextOverflow.Ellipsis,
                        )
                        Text(ref.shareId, color = SecondaryText, fontSize = 12.sp, fontFamily = FontFamily.Monospace, maxLines = 2, overflow = TextOverflow.Ellipsis)
                    }
                    Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = TertiaryText, modifier = Modifier.size(18.dp))
                }
                DropdownMenu(expanded = menu, onDismissRequest = { menu = false }) {
                    DropdownMenuItem(
                        text = { Text("Copy address") }, leadingIcon = { Icon(NostrVaultIcons.Copy, null, Modifier.size(18.dp)) },
                        onClick = { menu = false; GroupShare.copy(context, ref.shareId) },
                    )
                }
            }
        }
    }
}
