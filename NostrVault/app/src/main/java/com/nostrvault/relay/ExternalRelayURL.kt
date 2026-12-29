package com.nostrvault.relay

/**
 * Normalizes a user-typed relay address: trims it, drops trailing slashes and
 * adds a scheme when none was given. Two kinds of address are accepted:
 *
 * - A relay app on this phone (Citrine): `ws://` or `wss://` on 127.0.0.1 or
 *   localhost. A bare address gets `ws://`.
 * - A relay somewhere else (Nostr Vault for Mac on a domain): `wss://` only.
 *   A bare address gets `wss://`.
 *
 * Plain `ws://` to any other host is refused: network_security_config only
 * allows cleartext to loopback, so it would validate and then silently fail.
 * `.onion` is refused too; the app has no Tor client.
 */
fun normalizeExternalRelayURL(raw: String): String? =
    normalizeExternalURL(raw, secure = "wss://", plain = "ws://")

/** Same as [normalizeExternalRelayURL] for a Blossom server (`https://`, or `http://` on this phone). */
fun normalizeExternalBlossomURL(raw: String): String? =
    normalizeExternalURL(raw, secure = "https://", plain = "http://")

/**
 * Whether [url] points at this phone or a private network: loopback, the
 * private and link-local ranges, Tailscale's 100.64/10, home-network names
 * (`.local`, `.lan`, `.ts.net`, one with no dot) and mesh names (`.fips`). A
 * URL whose host can't be read counts as one too. A link to such a host only
 * opens for its owner, so it must never be the only link a post carries.
 * Numbers count only as a whole address, so `10.example.com` is public.
 */
fun isPrivateNetworkURL(url: String): Boolean {
    val host = runCatching { java.net.URI(url).host }.getOrNull()?.lowercase()?.trimEnd('.') ?: return true
    return host == "fips" || host.endsWith(".fips") || DMInbox.isPrivateNetworkHost(host)
}

private fun normalizeExternalURL(raw: String, secure: String, plain: String): String? {
    var url = raw.trim().trimEnd('/')
    if (url.isEmpty() || url.any { it.isWhitespace() }) return null
    val lower = url.lowercase()
    if ("://" !in lower) {
        val bareHost = lower.substringBefore('/').substringBefore(':')
        url = (if (bareHost == "127.0.0.1" || bareHost == "localhost") plain else secure) + url
    } else if (!lower.startsWith(secure) && !lower.startsWith(plain)) {
        return null
    }
    val uri = runCatching { java.net.URI(url) }.getOrNull() ?: return null
    val host = uri.host?.lowercase() ?: return null
    if (host.endsWith(".onion")) return null
    val onDevice = host == "127.0.0.1" || host == "localhost"
    if (!onDevice && !url.lowercase().startsWith(secure)) return null
    return url
}
