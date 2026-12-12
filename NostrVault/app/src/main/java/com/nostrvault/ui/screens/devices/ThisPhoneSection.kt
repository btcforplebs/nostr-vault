package com.nostrvault.ui.screens.devices

import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.nostrvault.fips.FipsStatus
import com.nostrvault.ui.theme.ErrorRed
import com.nostrvault.ui.theme.WarningYellow

/**
 * Your devices › This phone (devices flow §2.2): Keep everything on this phone, Only on Wi-Fi, and Use as a spare
 * phone at home, once (the spare-phone switch was also on Mesh › Share With Others, with a subtitle that disagreed).
 * Bound to the same state as before (FipsMeshViewModel). Apple twin: `ThisDeviceSection.swift`.
 */
@Composable
internal fun ThisPhoneSection(viewModel: FipsMeshViewModel, status: FipsStatus) {
    val shareRelay by viewModel.shareRelay.collectAsState()
    val pausedUntil by viewModel.pausedUntil.collectAsState()
    val fullCopy by viewModel.fullCopy.collectAsState()
    val wifiOnly by viewModel.fullCopyWifiOnly.collectAsState()
    MeshSection(YourDevicesRules.THIS_PHONE_HEADER, footer = if (shareRelay) YourDevicesRules.POWER_NOTICE + " " + SPARE_PHONE_LIMITS else null) {
        val locked = YourDevicesRules.fullCopyLocked(mobileVault = shareRelay)
        MeshSwitchRow(
            YourDevicesRules.FULL_COPY,
            if (locked) YourDevicesRules.FULL_COPY_LOCKED_LINE else YourDevicesRules.FULL_COPY_SUBTITLE,
            fullCopy, enabled = !locked, onChange = viewModel::setFullCopy,
        )
        if (fullCopy) {
            MeshDivider()
            MeshSwitchRow(YourDevicesRules.WIFI_ONLY, YourDevicesRules.WIFI_ONLY_SUBTITLE, wifiOnly, onChange = viewModel::setFullCopyWifiOnly)
        }
        MeshDivider()
        MeshSwitchRow(YourDevicesRules.ALWAYS_ON_VAULT, YourDevicesRules.ALWAYS_ON_SUBTITLE, shareRelay, enabled = viewModel.isAvailable, onChange = viewModel::setShareRelay)
        if (shareRelay && status.running) {
            MeshDivider()
            val until = pausedUntil
            StatusDot(sharingLine(status, until != null), true, Modifier.padding(vertical = 14.dp), warning = until != null)
            if (until != null) {
                Text(pausedLine(until), color = WarningYellow, fontSize = 13.sp, modifier = Modifier.padding(bottom = 14.dp))
            }
        }
    }
    if (!viewModel.isAvailable) MeshFooter(NOT_AVAILABLE, ErrorRed)
}

internal const val NOT_AVAILABLE =
    "This build can't connect to your devices on this phone's processor, so the spare-phone switch and Add a device can't work here."

/** "Sharing · served 3 requests, 12 MB", or "Sharing paused" while others wait. */
internal fun sharingLine(status: FipsStatus, paused: Boolean): String {
    if (paused) return "Sharing paused"
    val n = status.servedRequests
    return "Sharing · served $n ${if (n == 1L) "request" else "requests"}, ${bytesLabel(status.servedBytes)}"
}

/** The orange line under a paused spare phone, with the time others can read again. */
internal fun pausedLine(untilMs: Long, zone: java.time.ZoneId = java.time.ZoneId.systemDefault(), locale: java.util.Locale = java.util.Locale.getDefault()): String {
    val at = java.time.Instant.ofEpochMilli(untilMs).atZone(zone)
    val text = java.time.format.DateTimeFormatter.ofLocalizedDateTime(java.time.format.FormatStyle.MEDIUM, java.time.format.FormatStyle.SHORT).withLocale(locale).format(at)
    return "Paused for people who aren't your devices: they used today's limit. Your own devices still reach this phone. Others can read again $text."
}

/** Where a new photo goes, said once on a spare phone's page (Logen 2026-11-05: the route is fixed, so no picker). */
internal const val PHOTOS_ROUTE_LINE = "New photos are saved on this phone first. If you have a spare phone, a copy goes " +
    "to it, and the spare phone puts it in your photo storage for you. If this phone has its own photo storage, it " +
    "uploads there itself."

/** What people who aren't your devices may read from a spare phone (the old Share With Others footer). */
internal const val SPARE_PHONE_LIMITS = "Your devices reach it in full. People who aren't your devices can read your " +
    "public notes and photos, never your messages: at most 1 GB a day for all of them together, and 256 MB each."
