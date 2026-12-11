package com.nostrvault.ui.screens.devices

import com.nostrvault.fips.DeviceRole
import com.nostrvault.fips.MeshCopyV2
import com.nostrvault.fips.MeshSyncState
import com.nostrvault.fips.MyDevice
import com.nostrvault.fips.MyDevicesRules
import com.nostrvault.relay.DesktopVault
import com.nostrvault.relay.DesktopVaultKind
import com.nostrvault.relay.DesktopVaultsRules
import com.nostrvault.ui.screens.settings.MeshSyncStatus

/**
 * The one "Your devices" page (RESEARCH/NV_V35_DEVICES_DASHBOARD_FLOW_2026_12_11.md §2-§4): one list where a linked
 * device and a desktop Vault are the same thing, one wording for "connected", and the plain kind names of §4. Pure, so
 * the tests read it. Apple twin: `DevicesPageLogic.swift`.
 */
object DevicesRules {
    /** What a device is, in the page's words (§4.1). The engine's roles stay as they are; this is only what it says. */
    enum class Kind(val label: String, val blurb: String) {
        COMPUTER("Computer", "Keeps everything, always on. Copies both ways."),
        HOME_BOX("Home box", "Keeps everything, always on. Copies both ways."),
        PHONE("Phone or tablet", "Another phone or tablet of yours."),
        SPARE_PHONE("Spare phone", "An old phone on a charger. Keeps your new posts and sends them on."),
        BROWSER("Browser", "Gets your new notes while Nostr Vault is open."),
    }

    fun kind(role: DeviceRole, vaultKind: DesktopVaultKind?): Kind = when (role) {
        DeviceRole.MAC -> kind(vaultKind ?: DesktopVaultKind.MAC)
        DeviceRole.PHONE -> Kind.PHONE
        DeviceRole.HOME_VAULT -> Kind.SPARE_PHONE
        DeviceRole.BROWSER -> Kind.BROWSER
    }

    fun kind(vaultKind: DesktopVaultKind): Kind = if (vaultKind == DesktopVaultKind.BOX) Kind.HOME_BOX else Kind.COMPUTER

    /** One row of the page: a linked device, a desktop Vault, or both when the Vault is that device (same ID). */
    data class Entry(val device: MyDevice?, val vault: DesktopVault?) {
        /** The device ID when there is one, so a row keeps its key when a web address is added. */
        val key: String get() = device?.npub ?: vault?.meshNpub ?: "vault:" + vault?.id.orEmpty()
        val meshNpub: String? get() = device?.npub ?: vault?.meshNpub
        val name: String get() = device?.name?.trim()?.takeIf { it.isNotEmpty() } ?: vault?.displayName ?: kind.label
        val kind: Kind get() = device?.let { kind(it.role, vault?.kind) } ?: kind(vault?.kind ?: DesktopVaultKind.MAC)
    }

    /**
     * Computers first, in the Vaults' order (it sets their order in the public lists), then a linked computer with no
     * Vault, then everything else: spare phones, phones, browsers, in the order they were added.
     */
    fun entries(devices: List<MyDevice>, vaults: List<DesktopVault>): List<Entry> {
        val out = DesktopVaultsRules.ordered(vaults).map { v -> Entry(v.meshNpub?.let { n -> devices.firstOrNull { it.npub == n } }, v) }
            .toMutableList()
        val taken = out.mapNotNull { it.meshNpub }.toSet()
        val rest = devices.filter { it.npub !in taken }
        out += rest.filter { it.role == DeviceRole.MAC }.map { Entry(it, null) }
        for (role in listOf(DeviceRole.HOME_VAULT, DeviceRole.PHONE, DeviceRole.BROWSER)) {
            out += rest.filter { it.role == role }.map { Entry(it, null) }
        }
        return out
    }

    /** One status wording (§2.2): "Connected", "Last seen 2 h ago", or "Not connected" when never seen. */
    data class Status(val text: String, val on: Boolean)

    fun status(device: MyDevice?, linkOn: Boolean, now: Long): Status = when {
        device == null -> Status(NOT_CONNECTED, false)
        device.reached && linkOn -> Status(CONNECTED, true)
        device.lastSeen > 0 -> Status("Last seen " + MyDevicesRules.lastSeenText(device.lastSeen, false, now).replaceFirstChar { it.lowercase() }, false)
        else -> Status(NOT_CONNECTED, false)
    }

    /** The row's second line: the kind and the one fact that matters for it. */
    fun detail(kind: Kind, copiedAt: Long?, waiting: Int?, now: Long): String = when (kind) {
        Kind.COMPUTER, Kind.HOME_BOX ->
            if (copiedAt == null || copiedAt <= 0) kind.label
            else "${kind.label} · copied " + MyDevicesRules.lastSeenText(copiedAt, false, now).replaceFirstChar { it.lowercase() }
        Kind.SPARE_PHONE -> if (waiting == null) kind.label else "${kind.label} · $waiting waiting"
        Kind.PHONE, Kind.BROWSER -> kind.label
    }

    /** What copying with one device is doing, in the page's words (copy, never sync). */
    data class CopyState(val copying: Boolean, val failed: Boolean, val text: String)

    /** Null when this phone has never copied with [npub] and nothing is running or waiting for it. */
    fun copyState(npub: String, sync: MeshSyncState, progress: MeshCopyV2.Line?): CopyState? {
        if (npub !in sync.lastAt && sync.running != npub && npub !in sync.queued && npub !in sync.failed) return null
        return when (MeshSyncStatus.state(npub, sync)) {
            MeshSyncStatus.State.SYNCING -> CopyState(
                true, false,
                progress?.takeIf { it.stage == "fetching" && it.bytes.second > 0 }
                    ?.let { "Copying… ${(it.bytes.first * 100 / it.bytes.second).coerceIn(0, 100)}%" } ?: "Copying…",
            )
            MeshSyncStatus.State.WAITING -> CopyState(false, false, "Waiting to copy")
            MeshSyncStatus.State.FAILED -> CopyState(
                false, true,
                if (sync.failed[npub] == "unreachable") "Couldn't reach it. Make sure it's on and Nostr Vault is open."
                else "The last copy didn't finish.",
            )
            MeshSyncStatus.State.UP_TO_DATE -> CopyState(false, false, "Up to date")
        }
    }

    /** The device page's copy line: "Up to date · copied 5 min ago", or null before the first copy. */
    fun copyLine(npub: String, sync: MeshSyncState, progress: MeshCopyV2.Line?, now: Long): String? {
        val state = copyState(npub, sync, progress) ?: return null
        val at = sync.lastAt[npub] ?: 0
        val last = if (at <= 0) "not copied yet" else "copied " + MyDevicesRules.lastSeenText(at, false, now).replaceFirstChar { it.lowercase() }
        return "${state.text} · $last"
    }

    /** What Remove says it will do. */
    fun removeFooter(kind: Kind): String = when (kind) {
        Kind.COMPUTER, Kind.HOME_BOX -> "This phone stops copying with it. Anything already on it stays there."
        Kind.SPARE_PHONE -> "New posts stop going to it. Anything already on it stays there."
        Kind.BROWSER -> "Your notes stop going to the page. Anything already on it stays there."
        Kind.PHONE -> "It leaves your list. Anything already on it stays there."
    }

    /** The mobile vault queue's line in the page's words: what waits for the spare phone. */
    fun sendLine(waiting: Int, publicPending: Int, sentAt: Long?): String = when {
        waiting > 0 -> "$waiting waiting to send"
        publicPending > 0 -> "$publicPending waiting for your photo storage to take a copy"
        sentAt != null -> "Everything sent"
        else -> "Nothing to send yet"
    }

    const val TITLE = "Your devices"
    const val NO_DEVICES = "No devices yet."
    const val CONNECTED = "Connected"
    const val NOT_CONNECTED = "Not connected"
    const val ADD = "Add a device"
    const val ADD_FOOTER = "One shows a code, the other scans it. Your Nostr key never leaves this device."
    const val MORE_OPTIONS = "More options"
    const val COPY_NOW = "Copy now"
    const val SEND_NOW = "Send now"
    const val REMOVE = "Remove this device"
    const val DEVICE_ID = "Device ID"
    const val COPY_ID = "Copy ID"
    const val PUBLIC_LISTS = "Show it in your public lists"
    const val PHOTO_STORAGE = "Photo storage"
    const val PHOTO_STORAGE_DETAIL = "Others load your photos from it"
    const val WEB_ADDRESS = "Its web address"
    const val WHAT_ITS_DOING = "What it's doing"
}

/**
 * Logen's three open questions (§6) answered with Tidy's defaults, in one place so a different answer is one line.
 * Twin of iOS `DevicesPageDefaults`.
 */
object DevicesDefaults {
    /** Q1: what Nostr Vault calls the FIPS Node app. */
    const val HELPER_APP_NAME = "Vault Link"
    /** Q2: the link switch lives in More options and turns on by itself with the first device. */
    const val LINK_SWITCH_IN_MORE_OPTIONS = true
    /** Q3: no helper-app card on Android (Nostr Vault can't use the Android app yet). */
    const val SHOW_HELPER_CARD = false
}
