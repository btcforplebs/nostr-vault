package com.nostrvault.ui.screens.relayriver

import androidx.compose.foundation.background
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.sp

/** The Relays screen, opened from the dock. The river itself comes next; this holds its place. */
@Composable
fun RelayRiverScreen() {
    Box(Modifier.fillMaxSize().background(Color.Black), contentAlignment = Alignment.Center) {
        Text("Relays", color = Color.White.copy(alpha = 0.72f), fontSize = 16.sp)
    }
}
