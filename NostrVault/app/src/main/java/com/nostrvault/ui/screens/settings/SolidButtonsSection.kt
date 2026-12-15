package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.OnAccent

/**
 * Settings › Appearance › Buttons: the Solid Buttons switch ([com.nostrvault.ui.theme.SolidChrome]).
 * Twin of Apple's SolidButtonsSettingsSection.
 */
@Composable
internal fun SolidButtonsSection(on: Boolean, onChange: (Boolean) -> Unit) {
    SettingHeading("Buttons")
    Spacer(Modifier.height(8.dp))
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth(),
    ) {
        RowLabel("Solid Buttons", help = null, modifier = Modifier.weight(1f))
        Switch(
            checked = on,
            onCheckedChange = onChange,
            colors = SwitchDefaults.colors(
                checkedThumbColor = OnAccent,
                checkedTrackColor = LocalNostrVaultColors.current.primary,
            ),
            modifier = Modifier.testTag("appearance.solidButtons"),
        )
    }
    Caption("On, bars, pills, menus and floating buttons get a solid fill and a clear edge instead of see-through glass.")
}
