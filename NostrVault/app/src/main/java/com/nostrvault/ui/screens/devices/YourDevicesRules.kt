package com.nostrvault.ui.screens.devices

import com.nostrvault.fips.HomeVaultSender

/**
 * The rules behind Your devices' This phone and copy buttons, pure for the tests: when Copy now and Send now are on,
 * the full-copy switch, and which own device is public on the web. Twin of iOS `YourDevicesLogic`. The list itself is
 * [DevicesRules].
 */
object YourDevicesRules {
    /** The same rule as the button in MacSyncSection, plus a desktop vault the relay knows how to reach. */
    fun desktopSyncEnabled(configuredMac: String, checkRunning: Boolean, checkRequested: Boolean, relayReady: Boolean): Boolean =
        configuredMac.isNotEmpty() && !checkRunning && !checkRequested && relayReady

    /** The same rule as Mesh › Sync, which shows Send now only while something waits. */
    fun mobileSendEnabled(state: HomeVaultSender.State): Boolean = state.waiting > 0 || state.publicPending > 0

    // Full copy (multi-Mac rules §3). Twins of iOS YourDevicesLogic.

    /**
     * Whether this phone keeps every own note and file: mobile vault mode always does, else the switch, which is on
     * unless the owner turned it off (Logen's pick 1, 2026-11-12: new and existing phones start on).
     */
    fun keepsFullCopy(mobileVault: Boolean, stored: Boolean?): Boolean = mobileVault || stored != false

    /** Mobile vault mode turns the switch on and locks it. */
    fun fullCopyLocked(mobileVault: Boolean): Boolean = mobileVault

    const val FULL_COPY_LOCKED_LINE = "A spare phone keeps everything."

    /** Whether a catch-up moves files, not only notes: never for a light phone; on Wi-Fi only while that is on (default). */
    fun catchUpMovesFiles(fullCopy: Boolean, wifiOnly: Boolean?, onWiFi: Boolean): Boolean =
        fullCopy && (onWiFi || wifiOnly == false)

    /** The host of an https/wss URL or bare domain, lowercased, without port or path; null without one. */
    fun host(text: String): String? {
        var t = text.trim().lowercase()
        if (t.isEmpty()) return null
        if (!t.contains("://")) t = "https://$t"
        return runCatching { java.net.URI(t).host }.getOrNull()?.takeIf { it.isNotEmpty() }
    }

    /**
     * Which own device is public on the web: the one whose domain is the first of the owner's https entries in the
     * newest 10063 that is one of theirs (multi-Mac rules §3.3). [domains]: each own device's domain by mesh npub.
     */
    fun webDevice(serverList: List<String>, domains: Map<String, String>, prefer: String? = null): String? {
        // Two devices with the same domain: [prefer] (this device) wins, else the lower npub, never map order.
        val byHost = mutableMapOf<String, String>()
        domains.forEach { (npub, domain) ->
            host(domain)?.let { h ->
                val held = byHost[h]
                byHost[h] = when {
                    held == null -> npub
                    prefer != null && (held == prefer || npub == prefer) -> prefer
                    else -> minOf(held, npub)
                }
            }
        }
        return serverList.asSequence()
            .filter { it.lowercase().startsWith("https://") }
            .mapNotNull { host(it)?.let(byHost::get) }
            .firstOrNull()
    }

    const val THIS_PHONE_HEADER = "This phone"
    const val ALWAYS_ON_VAULT = "Use as a spare phone at home"
    const val ALWAYS_ON_SUBTITLE = "For an old phone on a charger. Keeps your posts and sends them on."
    const val FULL_COPY = "Keep everything on this phone"
    const val FULL_COPY_SUBTITLE = "Every photo and file from your other devices shows up here. Off: notes only, files when you open them."
    const val WIFI_ONLY = "Only on Wi-Fi"
    const val WIFI_ONLY_SUBTITLE = "Catching up on files waits for Wi-Fi. What you add here always goes out right away."
    /**
     * The power notice under the switch, worded for Android (Logen 2026-11-12): iPhone's says charger, app open,
     * screen kept on, pauses when you leave the app; Android runs it in the background, so it says charger and
     * background (as docs/mesh/home-vault: it keeps serving while your vault runs, and after a restart).
     */
    const val POWER_NOTICE = "Leave this phone on a charger. As a spare phone it keeps running in the background while " +
        "your vault runs, and after a restart."
}
