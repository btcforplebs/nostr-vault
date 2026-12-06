package com.nostrvault.service.audio

import java.net.URI

/**
 * One audio file, published: where it is and what it is. Every event that points at it (an F4 episode, a 36787 song)
 * carries one `audio`/`fallback` per server plus a NIP-92 `imeta`, so a dead server has fallbacks (F4 design §1a).
 * Apple twin `PublishedAudio` in AudioPublishPlan.swift.
 */
data class PublishedAudio(
    /** Public https URLs, the first upload first. */
    val urls: List<String>,
    val mime: String,
    val sha256: String,
    val size: Long,
    /** Seconds, when known. */
    val duration: Int? = null,
) {
    val primary: String? get() = urls.firstOrNull()
    val fallbacks: List<String> get() = urls.drop(1)

    /** NIP-92 `imeta` with one `fallback` per mirror. */
    val imeta: List<String>
        get() {
            val p = primary ?: return emptyList()
            val t = mutableListOf("imeta", "url $p", "m $mime", "x $sha256", "size $size")
            duration?.let { t += "duration $it" }
            fallbacks.forEach { t += "fallback $it" }
            return t
        }
}

/**
 * The pure rules of "publish audio" (F4 design §1a): which servers, in what order, what each row says, and when the
 * event may go out. The network half is [AudioPublishService]. Apple twin `AudioPublishPlan.swift`.
 */
object AudioPublishPlan {
    /** The Vault keeps blobs up to this size (`haven-go/blob_spool.go`). */
    const val VAULT_CAP: Long = 256L * 1024 * 1024

    /** The Vault refused the copy, said before any public server answers. */
    const val VAULT_MISSED = "Your Vault didn't take a copy."

    /** The same, once a public server has the file. */
    const val VAULT_MISSED_PUBLIC_HAS_IT = "Your Vault didn't take a copy. The public servers still have it."

    /**
     * Public servers to upload to, in the owner's order, once each. Mesh (`fipsmesh://`), `.fips`, LAN and loopback
     * addresses are not public URLs and never go in an event.
     */
    fun publicServers(servers: List<String>): List<String> {
        val seen = HashSet<String>()
        val out = ArrayList<String>()
        for (raw in servers) {
            val s = raw.trim().trim('/')
            val uri = runCatching { URI(s) }.getOrNull() ?: continue
            if (uri.scheme?.lowercase() != "https") continue
            val host = uri.host?.lowercase() ?: continue
            if (!isPublicHost(host)) continue
            if (seen.add(s.lowercase())) out += s
        }
        return out
    }

    fun isPublicHost(host: String): Boolean {
        if (host == "localhost" || listOf(".local", ".fips", ".lan", ".internal", ".home.arpa").any(host::endsWith)) return false
        val parts = host.split(".").mapNotNull(String::toIntOrNull)
        if (parts.size == 4 && host.split(".").size == 4) {
            val (a, b) = parts
            // IPv4 private, loopback, link-local and CGNAT (Tailscale) ranges.
            return !(a == 10 || a == 127 || (a == 169 && b == 254) || (a == 192 && b == 168) ||
                (a == 172 && b in 16..31) || (a == 100 && b in 64..127))
        }
        return host.contains(".") && !host.contains(":")
    }

    /** A row on the upload screen, one per server. */
    sealed class Status {
        data object Waiting : Status()
        data object Sending : Status()
        data class Done(val url: String) : Status()
        data class Failed(val why: String) : Status()

        val symbol: String
            get() = when (this) {
                Waiting, Sending -> "⏳"
                is Done -> "✅"
                is Failed -> "❌"
            }
    }

    /** Why the Vault copy is skipped, or null to keep one (call 9: over the cap, public servers only). */
    fun vaultSkip(size: Long): String? =
        if (size > VAULT_CAP) "Over 256 MB: your Vault can't keep it. It goes to your public servers only." else null

    /** The event may go out once one public server has the file. */
    fun canPublish(rows: Map<String, Status>): Boolean = rows.values.any { it is Status.Done }

    /** The finished URLs in server order: the event's `audio`/`fallback` list. */
    fun hostedUrls(order: List<String>, rows: Map<String, Status>): List<String> =
        order.mapNotNull { (rows[it] as? Status.Done)?.url }

    /** The MIME type for a file extension, for the event and the upload. */
    fun mime(forExtension: String): String? = when (forExtension.lowercase()) {
        "mp3" -> "audio/mpeg"
        "m4a", "mp4", "aac" -> "audio/mp4"
        "ogg", "oga" -> "audio/ogg"
        "opus" -> "audio/opus"
        "wav" -> "audio/wav"
        "flac" -> "audio/flac"
        else -> null
    }

    /** The MIME type a picker reported, when it's one we publish; else from the name. */
    fun mime(reported: String?, name: String): String? {
        val fromName = mime(forExtension = name.substringAfterLast('.', ""))
        if (fromName != null) return fromName
        val r = reported?.lowercase() ?: return null
        return when (r) {
            "audio/mpeg", "audio/mp4", "audio/ogg", "audio/opus", "audio/wav", "audio/flac" -> r
            "audio/x-m4a", "audio/aac", "audio/m4a" -> "audio/mp4"
            "audio/x-wav", "audio/wave" -> "audio/wav"
            else -> null
        }
    }
}
