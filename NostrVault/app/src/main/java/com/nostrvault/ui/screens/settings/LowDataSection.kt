package com.nostrvault.ui.screens.settings

import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.Role
import androidx.compose.ui.semantics.selected
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.data.model.MediaPolicy.LowDataMode
import com.nostrvault.service.LowData
import com.nostrvault.service.LowDataEntryPoint
import com.nostrvault.ui.theme.LocalNostrVaultColors
import com.nostrvault.ui.theme.NostrVaultIcons
import com.nostrvault.ui.theme.PrimaryText
import com.nostrvault.ui.theme.SecondaryGroupedBg
import com.nostrvault.ui.theme.SecondaryText
import com.nostrvault.ui.theme.TertiaryText
import dagger.hilt.android.EntryPointAccessors

/**
 * Settings › Feed › Data Use: Low Data Auto, On or Off (NV 3.5 media engine).
 * Auto turns it on on a metered network or with Data Saver. What it changes is
 * [com.nostrvault.data.model.MediaPolicy]: small copies of photos, a tap for
 * photos over 5 MB, video stills only, no banners or link-card pictures.
 * Apple twin: `LowDataSettingsSection.swift`.
 */
@Composable
fun LowDataSection() {
    val context = LocalContext.current
    val store = remember(context) {
        EntryPointAccessors.fromApplication(context.applicationContext, LowDataEntryPoint::class.java).configStore()
    }
    LowData.ensureStarted(context)
    val config by store.config.collectAsState()
    val onNow by LowData.on.collectAsState()
    val picked = LowDataMode.normalized(config.lowDataMode)
    fun pick(mode: LowDataMode) {
        if (mode == picked) return
        store.update { it.copy(lowDataMode = mode.raw) }
    }

    Text(
        text = "Data Use",
        color = SecondaryText,
        fontSize = 13.sp,
        fontWeight = FontWeight.SemiBold,
        modifier = Modifier.padding(bottom = 8.dp),
    )
    Surface(shape = RoundedCornerShape(12.dp), color = SecondaryGroupedBg, modifier = Modifier.fillMaxWidth()) {
        Column {
            LowDataChoice("Auto", "On with a metered network or Data Saver" + if (onNow && picked == LowDataMode.AUTO) " (on now)" else "", LowDataMode.AUTO, picked, ::pick)
            HorizontalDivider(color = TertiaryText.copy(alpha = 0.2f))
            LowDataChoice("On", "Always save data", LowDataMode.ON, picked, ::pick)
            HorizontalDivider(color = TertiaryText.copy(alpha = 0.2f))
            LowDataChoice("Off", "Load media as usual", LowDataMode.OFF, picked, ::pick)
        }
    }
    Text(
        text = "Low Data loads small copies of photos, asks before files over 5 MB, and shows video stills without loading the clip.",
        color = TertiaryText,
        fontSize = 12.sp,
        modifier = Modifier.padding(start = 4.dp, top = 6.dp),
    )
}

@Composable
private fun LowDataChoice(title: String, detail: String, mode: LowDataMode, picked: LowDataMode, onPick: (LowDataMode) -> Unit) {
    val on = mode == picked
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier
            .fillMaxWidth()
            .clickable(role = Role.RadioButton) { onPick(mode) }
            .semantics { selected = on }
            .padding(horizontal = 16.dp, vertical = 10.dp)
            .testTag("media.lowData.${mode.raw}"),
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 15.sp)
            Text(detail, color = SecondaryText, fontSize = 12.sp, modifier = Modifier.padding(top = 2.dp))
        }
        if (on) {
            Icon(
                NostrVaultIcons.Check,
                contentDescription = null,
                tint = LocalNostrVaultColors.current.primary,
                modifier = Modifier.padding(start = 12.dp).size(20.dp),
            )
        }
    }
}
