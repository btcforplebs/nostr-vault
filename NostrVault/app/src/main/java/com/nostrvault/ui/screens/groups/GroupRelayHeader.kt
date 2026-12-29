package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.groups.RelayPageInfo
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.util.CleanMode

/**
 * The top of a relay's page: its banner (or its picture, blurred), picture,
 * name, address and about, then how much is on it. A tap on a count goes there.
 * Apple twin: Views/Groups/GroupRelayHeader.swift.
 */
@Composable
internal fun GroupRelayHeader(
    relayUrl: String,
    info: RelayPageInfo?,
    name: String,
    groupCount: Int,
    serviceCount: Int,
    onNameBottom: (Float) -> Unit,
    onGroups: () -> Unit,
    onServices: () -> Unit,
) {
    Column(Modifier.fillMaxWidth()) {
        GroupPageBanner(info?.bannerUrl, info?.iconUrl)
        Column(Modifier.padding(horizontal = 16.dp)) {
            GroupPagePicture(info?.iconUrl, NostrVaultIcons.SettingsMediaServers)
            GroupPageName(name, onNameBottom)
            SelectionContainer(Modifier.padding(top = 6.dp)) { GroupPageFact(relayUrl.removePrefix("wss://"), NostrVaultIcons.SettingsMediaServers) }
            info?.about?.takeIf { it.isNotEmpty() }?.let {
                SelectionContainer(Modifier.padding(top = 10.dp)) { Text(CleanMode.shown(it), color = PrimaryText, fontSize = 15.sp) }
            }
            if (groupCount + serviceCount > 0) Row(horizontalArrangement = Arrangement.spacedBy(8.dp), modifier = Modifier.padding(top = 14.dp)) {
                if (groupCount > 0) Chip(if (groupCount == 1) "1 group" else "$groupCount groups", NostrVaultIcons.Groups, onGroups)
                if (serviceCount > 0) Chip(if (serviceCount == 1) "1 service" else "$serviceCount services", NostrVaultIcons.SettingsMediaServers, onServices)
            }
        }
    }
}

@Composable
private fun Chip(text: String, icon: ImageVector, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.clip(CircleShape).background(SecondaryGroupedBg).clickable(role = Role.Button, onClick = onClick)
            .heightIn(min = 36.dp).padding(horizontal = 14.dp, vertical = 6.dp),
    ) {
        Icon(icon, null, tint = LocalNostrVaultColors.current.primaryText, modifier = Modifier.size(16.dp))
        Text(text, color = PrimaryText, fontSize = 14.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 8.dp))
    }
}
