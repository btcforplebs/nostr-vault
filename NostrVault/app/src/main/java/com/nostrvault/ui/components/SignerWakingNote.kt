package com.nostrvault.ui.components

import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.PhoneAndroid
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.service.SignerWaking

/**
 * Under a signer sign-in that is waiting: says the FIPS signer is waking
 * instead of leaving a spinner that looks stuck. Shows only while
 * [SignerWaking.waking] is set. iOS: SignerWakingNote.swift.
 */
@Composable
fun SignerWakingNote(color: Color, modifier: Modifier = Modifier) {
    val waking by SignerWaking.waking.collectAsState()
    if (!waking) return
    Row(verticalAlignment = Alignment.Top, modifier = modifier.padding(top = 8.dp).testTag("signer.waking")) {
        Icon(Icons.Filled.PhoneAndroid, contentDescription = null, tint = color, modifier = Modifier.size(14.dp))
        Spacer(Modifier.width(6.dp))
        Text(
            "Waking your signer… A locked phone can take up to two minutes. Keep this screen open.",
            color = color,
            fontSize = 12.sp,
        )
    }
}
