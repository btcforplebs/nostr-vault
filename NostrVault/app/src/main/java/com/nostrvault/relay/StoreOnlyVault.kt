package com.nostrvault.relay

import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.fips.PulledInjection
import com.nostrvault.util.LocalHost

// A post for chosen relays sent to one of the owner's own Vaults. A Vault sends what the owner's apps write to it on
// to their public relays (haven-go newBlastStored), so "Posting only to…" that Vault went everywhere. Marked
// `?pulled=1` ([PulledInjection]) the Vault keeps the post and sends it nowhere.

/**
 * The address a post for chosen relays is sent to: [relay] marked store-only when it is one of the owner's Vaults,
 * else [relay] as it is. For the socket only: never saved or shown.
 */
fun HavenConfig.chosenRelayAddress(relay: String): String =
    if (isOwnVault(relay)) PulledInjection.url(relay) else relay

/**
 * This phone's Vault (loopback on its own port, so not another relay app on this phone) or a Desktop Vault by its
 * web address, on any of their paths.
 */
internal fun HavenConfig.isOwnVault(relay: String): Boolean {
    val at = place(relay) ?: return false
    if (at.port == relayPort && LocalHost.isLoopback(at.host)) return true
    return desktopVaultWssURLs.mapNotNull(::place).any {
        it.host == at.host && it.port == at.port && (at.path == it.path || at.path.startsWith("${it.path}/"))
    }
}

private class Place(val host: String, val port: Int, val path: String)

private fun place(url: String): Place? {
    val uri = RelaysFeedRelays.normalize(url)?.let { runCatching { java.net.URI(it) }.getOrNull() } ?: return null
    val port = if (uri.port != -1) uri.port else if (uri.scheme == "ws") 80 else 443
    return Place(LocalHost.normalize(uri.host ?: return null), port, uri.rawPath.orEmpty())
}
