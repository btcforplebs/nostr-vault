package com.nostrvault.ui.screens.settings

import android.content.Context
import android.net.ConnectivityManager
import android.net.Network
import android.net.NetworkCapabilities
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.*
import androidx.compose.material3.*
import androidx.compose.runtime.*
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.semantics.LiveRegionMode
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.liveRegion
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.relay.RelayMatrix
import com.nostrvault.ui.screens.settings.RelaysPageModel.Health
import com.nostrvault.ui.screens.settings.RelaysPageModel.Words
import com.nostrvault.ui.theme.*

/**
 * Settings › Relays' health line (plan §3): one line at the top saying in plain words whether it all works, with one
 * button when it doesn't. A live region, so TalkBack hears a change once. Twin of web `RelaysHealth.jsx`.
 */
@Composable
internal fun RelaysHealthLine(health: RelaysPageModel.HealthLine, accent: Color, fixLocked: Boolean, onFix: (RelaysPageModel.Fix) -> Unit, onCheck: () -> Unit) {
    val color = when (health.dot) {
        RelaysPageModel.Dot.OK -> SuccessGreen
        RelaysPageModel.Dot.PROBING -> TertiaryText
        RelaysPageModel.Dot.SLOW -> SlowAmber
        RelaysPageModel.Dot.DOWN -> ErrorRed
    }
    Column(Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            modifier = Modifier.semantics(mergeDescendants = true) { liveRegion = LiveRegionMode.Polite },
        ) {
            Box(Modifier.size(10.dp).padding(0.dp)) { androidx.compose.foundation.Canvas(Modifier.matchParentSize()) { drawCircle(color) } }
            Text(health.text, color = PrimaryText, fontSize = 16.sp, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(start = 10.dp))
        }
        if (health.fix != null || health.check) {
            Row(Modifier.padding(start = 20.dp, top = 8.dp), horizontalArrangement = Arrangement.spacedBy(8.dp)) {
                health.fix?.let { fix ->
                    Button(onClick = { onFix(fix) }, enabled = !fixLocked, colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent)) {
                        Text(Health.FIX)
                    }
                }
                if (health.check) OutlinedButton(onClick = onCheck) { Text(Health.CHECK_AGAIN, color = accent) }
            }
        }
    }
}

/**
 * The fix's one confirm: which relays, what they'll carry, and whether other unsaved changes go out with them. When a
 * list it publishes was found nowhere, [noList] ("No relay list found anywhere. Publish this one?") is asked here too,
 * so the fix still takes one confirm (Logen 98fe1822).
 */
@Composable
internal fun RelaysFixDialog(
    added: List<String>, fix: RelaysPageModel.Fix, others: Int, accent: Color, onConfirm: () -> Unit, onDismiss: () -> Unit, noList: String? = null,
) {
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text(Health.confirmTitle(added.map(RelayMatrix::label))) },
        text = {
            Column {
                Text(Health.confirmBody(fix))
                if (noList != null) Text(noList, fontWeight = FontWeight.SemiBold, modifier = Modifier.padding(top = 8.dp))
                if (others > 0) Text(Health.confirmAlso(others), color = SecondaryText, fontSize = 13.sp, modifier = Modifier.padding(top = 8.dp))
            }
        },
        confirmButton = { TextButton(onClick = onConfirm) { Text(Health.CONFIRM, color = accent) } },
        dismissButton = { TextButton(onClick = onDismiss) { Text(Health.CANCEL) } },
    )
}

/** Your Vault (plan §1.1 section 4): the relay inside this app, never a relay choice; then any desktop Vault entries. */
@Composable
internal fun RelaysVaultRow(status: RelayCardStatus) {
    val color = when (status) {
        RelayCardStatus.RUNNING -> SuccessGreen
        RelayCardStatus.STARTING, RelayCardStatus.IMPORTING -> SlowAmber
        RelayCardStatus.STOPPED -> ErrorRed
        RelayCardStatus.EXTERNAL -> SecondaryText
    }
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 10.dp)
            .semantics(mergeDescendants = true) { contentDescription = "${Words.VAULT_HERE}, ${status.label}" },
    ) {
        Icon(NostrVaultIcons.Relay, contentDescription = null, tint = LocalNostrVaultColors.current.primary, modifier = Modifier.size(20.dp))
        Text(Words.VAULT_HERE, color = PrimaryText, fontSize = 15.sp, modifier = Modifier.weight(1f).padding(start = 10.dp))
        Box(Modifier.size(8.dp)) { androidx.compose.foundation.Canvas(Modifier.matchParentSize()) { drawCircle(color) } }
        Text(status.label, color = color, fontSize = 14.sp, modifier = Modifier.padding(start = 6.dp))
    }
}

/** One Recommended row: host, why it's picked, Add. */
@Composable
internal fun RelaysPickRow(url: String, sub: String, badge: Boolean, accent: Color, locked: Boolean, onAdd: () -> Unit) {
    Row(verticalAlignment = Alignment.CenterVertically, modifier = Modifier.fillMaxWidth().padding(horizontal = 16.dp, vertical = 6.dp)) {
        Column(Modifier.weight(1f)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                Text(RelayMatrix.label(url), color = PrimaryText, fontSize = 15.sp, maxLines = 1, overflow = TextOverflow.Ellipsis, modifier = Modifier.weight(1f, fill = false))
                if (badge) RecommendedTag(accent)
            }
            Text(sub, color = SecondaryText, fontSize = 12.sp, maxLines = 1, overflow = TextOverflow.Ellipsis)
        }
        Button(
            onClick = onAdd, enabled = !locked,
            colors = ButtonDefaults.buttonColors(containerColor = accent, contentColor = OnAccent),
            modifier = Modifier.semantics { contentDescription = "${Words.ADD_BUTTON} ${RelayMatrix.label(url)}" },
        ) { Text(Words.ADD_BUTTON) }
    }
}

/** A plain navigation row: title, subtitle, chevron. */
@Composable
internal fun RelaysLinkRow(title: String, sub: String, onClick: () -> Unit) {
    Row(
        verticalAlignment = Alignment.CenterVertically,
        modifier = Modifier.fillMaxWidth().clickable(onClick = onClick).padding(horizontal = 16.dp, vertical = 12.dp),
    ) {
        Column(Modifier.weight(1f)) {
            Text(title, color = PrimaryText, fontSize = 16.sp)
            Text(sub, color = SecondaryText, fontSize = 12.sp)
        }
        Icon(NostrVaultIcons.Navigate, contentDescription = null, tint = SecondaryText, modifier = Modifier.size(20.dp))
    }
}

/** Whether the phone has a network at all: the health line's "You're offline". */
@Composable
internal fun rememberOnline(): Boolean {
    val context = LocalContext.current
    val cm = remember { context.getSystemService(Context.CONNECTIVITY_SERVICE) as? ConnectivityManager }
    fun now() = cm?.activeNetwork?.let { cm.getNetworkCapabilities(it) }?.hasCapability(NetworkCapabilities.NET_CAPABILITY_INTERNET) ?: true
    var online by remember { mutableStateOf(now()) }
    DisposableEffect(cm) {
        val callback = object : ConnectivityManager.NetworkCallback() {
            override fun onAvailable(network: Network) { online = true }
            override fun onLost(network: Network) { online = now() }
        }
        runCatching { cm?.registerDefaultNetworkCallback(callback) }
        onDispose { runCatching { cm?.unregisterNetworkCallback(callback) } }
    }
    return online
}

/** Amber for slow relays and thin lists. */
internal val SlowAmber = ZapOrange
