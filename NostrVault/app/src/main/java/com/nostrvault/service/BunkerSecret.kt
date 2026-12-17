package com.nostrvault.service

import com.nostrvault.relay.AccountBunkerConfig
import com.nostrvault.relay.HavenConfig
import java.net.URLDecoder

/**
 * A bunker link's `secret` is single-use: the connect that paired this app
 * spent it, and the signer knows this app's client key from then on. A link
 * is stored only after that connect, and stored without it ([storedForm],
 * Tron's Clave FIPS audit N7); every later connect (a launch, a sign, an
 * account switch) goes without it; sending a spent secret again can leave the
 * signer not answering at all.
 * iOS: NIP46Service+Secret.swift (spends it when the signer first answers).
 */
object BunkerSecret {
    /**
     * The link a connect sends: as written for a [pairing] (a link just
     * pasted, its secret not yet used), else without its secret.
     */
    fun forConnect(uri: String, pairing: Boolean): String = if (pairing) uri else withoutSecret(uri)

    /** [uri] with its `secret` parameter(s) removed; every other part kept as written. */
    fun withoutSecret(uri: String): String {
        val q = uri.indexOf('?')
        if (q < 0) return uri
        val kept = uri.substring(q + 1).split('&').filter { part ->
            val key = part.substringBefore('=')
            val decoded = runCatching { URLDecoder.decode(key, "UTF-8") }.getOrDefault(key)
            part.isNotEmpty() && decoded != "secret"
        }
        val head = uri.substring(0, q)
        return if (kept.isEmpty()) head else head + "?" + kept.joinToString("&")
    }

    /** [cfg] as it is stored: no secret, in the link or beside it. */
    fun storedForm(cfg: AccountBunkerConfig): AccountBunkerConfig {
        val uri = withoutSecret(cfg.bunkerURI)
        return if (uri == cfg.bunkerURI && cfg.secret.isEmpty()) cfg else cfg.copy(bunkerURI = uri, secret = "")
    }

    /** [config] with every stored bunker link in its [storedForm]; the same instance when none held a secret. */
    fun storedForm(config: HavenConfig): HavenConfig {
        val cleaned = config.accountBunkerConfigs.mapValues { storedForm(it.value) }
        return if (cleaned == config.accountBunkerConfigs) config else config.copy(accountBunkerConfigs = cleaned)
    }
}
