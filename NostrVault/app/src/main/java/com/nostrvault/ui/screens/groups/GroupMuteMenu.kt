package com.nostrvault.ui.screens.groups

import androidx.compose.foundation.layout.size
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import com.nostrvault.service.groups.GroupMuteRule
import androidx.compose.material.icons.filled.Notifications
import com.nostrvault.service.groups.GroupMuteSetting
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons

/**
 * A group's notification choices (On / Mentions only / Mute 1 h / 8 h / until
 * turned back on), from a Groups row's long-press and Group info's
 * Notifications row. The setting in force carries the check; a timed mute's
 * check sits on the length it was set for only while it lasts.
 * Apple twin: the GroupInboxSection context menu (Tal).
 */
@Composable
internal fun GroupMuteMenu(
    expanded: Boolean,
    current: GroupMuteSetting?,
    onPick: (GroupMuteSetting) -> Unit,
    onDismiss: () -> Unit,
) {
    val now = System.currentTimeMillis() / 1000
    val shown = GroupMuteRule.effective(current, now)
    DropdownMenu(expanded = expanded, onDismissRequest = onDismiss) {
        GroupMuteRule.choices(now).forEachIndexed { index, (label, setting) ->
            val checked = GroupMuteRule.isChoice(index, shown, now)
            DropdownMenuItem(
                text = { Text(label) },
                // As Apple's GroupMuteMenuItems: a check on the current choice, else its bell / @ / bell-slash.
                leadingIcon = {
                    if (checked) Icon(NostrVaultIcons.Check, contentDescription = "Current", tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(18.dp))
                    else Icon(
                        when (setting.mode) {
                            GroupMuteSetting.Mode.ON -> androidx.compose.material.icons.Icons.Filled.Notifications // bell
                            GroupMuteSetting.Mode.MENTIONS -> NostrVaultIcons.At
                            GroupMuteSetting.Mode.MUTED -> NostrVaultIcons.NotificationsMuted
                        },
                        contentDescription = null, modifier = Modifier.size(18.dp),
                    )
                },
                onClick = { onDismiss(); onPick(setting) },
            )
        }
    }
}
