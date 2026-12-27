package com.nostrvault.service.nsitehost

import java.io.ByteArrayOutputStream
import java.io.File
import java.nio.ByteBuffer
import java.nio.charset.CharacterCodingException
import java.security.MessageDigest
import java.time.Instant
import java.time.ZoneId
import java.time.format.DateTimeFormatter
import java.time.format.FormatStyle
import java.util.Locale

/**
 * The pure parts of hosting an nsite (NIP-5A: a folder of static files, each a blob, and a signed manifest mapping
 * paths to hashes) from this phone over the FIPS mesh. Same rules as the iPhone: `NsiteHostLogic.swift`.
 */
object NsiteHostLogic {
    /** The root site's port; named sites count up from 12001. All inside FIPS Node's app range, 1024-16383. */
    const val ROOT_PORT = 8080
    val NAMED_PORTS = 12001..16383

    /** Sites on at once. FIPS Node gives an app 8 ports; one stays free, as on the iPhone. */
    const val MAX_ON = 7
    const val MAX_ON_LINE = "$MAX_ON sites can be on at once. Turn one off first."

    const val ROOT_SITE_KIND = 15128
    const val NAMED_SITE_KIND = 35128

    /** Only an account that signs with a remote signer hosts a site (Logen 2026-12-20). The signing is the Mac's. */
    fun mayHost(signingMode: String): Boolean = signingMode == "nip46"
    const val NEEDS_REMOTE_SIGNER = "To host a site, sign in with a remote signer."

    /** The link to give out: FIPS Node's own key, never the account's, and http (the mesh carries the encryption). */
    fun link(nodeNpub: String, port: Int): String? {
        if (!nodeNpub.startsWith("npub1") || nodeNpub.length <= 10 || !nodeNpub.all { it in 'a'..'z' || it in '0'..'9' }) return null
        return "http://$nodeNpub.fips:$port/"
    }

    // The manifest

    data class Manifest(
        /** The `d` tag; empty for the root site. */
        val d: String,
        val title: String?,
        val version: NsiteVersion,
    )

    /** Path to sha256 from a manifest's tags. Malformed tags are skipped. */
    fun pathMap(tags: List<List<String>>): Map<String, String> = buildMap {
        for (t in tags) {
            if (t.size < 3 || t[0] != "path" || !t[1].startsWith("/")) continue
            val sha = t[2].lowercase(Locale.ROOT)
            if (isSha(sha)) put(t[1], sha)
        }
    }

    fun isSha(s: String): Boolean = s.length == 64 && s.all { it in '0'..'9' || it in 'a'..'f' }

    /** Null when the event is not a site: another kind, a root with a `d`, a named site without one, or no files. */
    fun manifest(id: String, kind: Int, createdAt: Long, tags: List<List<String>>): Manifest? {
        val d = tags.firstOrNull { it.firstOrNull() == "d" }?.let { it.getOrElse(1) { "" } }
        when (kind) {
            ROOT_SITE_KIND -> if (d != null) return null
            NAMED_SITE_KIND -> if (d.isNullOrEmpty()) return null
            else -> return null
        }
        val paths = pathMap(tags)
        if (paths.isEmpty()) return null
        val title = tags.firstOrNull { it.size > 1 && it[0] == "title" && it[1].isNotEmpty() }?.get(1)
        return Manifest(d.orEmpty(), title, NsiteVersion(id, createdAt, paths))
    }

    /** The newest manifest of each site, the root first, then by `d`, so ports are handed out in a steady order. */
    fun newest(all: List<Manifest>): List<Manifest> {
        val best = HashMap<String, Manifest>()
        for (m in all) {
            val have = best[m.d]
            if (have == null || m.version.isNewerThan(have.version)) best[m.d] = m
        }
        return best.values.sortedBy { it.d }
    }

    /** A signed delete request (kind 5): the events and the addresses it names. */
    data class Deletion(val createdAt: Long, val ids: Set<String>, val addresses: Set<String>)

    /** Where a site lives, as a delete request names it: "35128:<account>:blog", "15128:<account>:" for the root. */
    fun address(account: String, d: String): String = "${if (d.isEmpty()) ROOT_SITE_KIND else NAMED_SITE_KIND}:$account:$d"

    /**
     * Whether [site] was deleted: its version named by id, or its address by a request no older than that version
     * (NIP-09: an address covers only the versions there were when it was signed).
     */
    fun isDeleted(site: NsiteSite, deletions: List<Deletion>): Boolean {
        val address = address(site.account, site.d)
        return deletions.any { del ->
            site.version.id in del.ids ||
                del.createdAt >= site.version.createdAt && del.addresses.any { it == address || (site.d.isEmpty() && "$it:" == address) }
        }
    }

    /** The distinct blobs a manifest needs, sorted (two paths may share one). */
    fun blobs(paths: Map<String, String>): List<String> = paths.values.distinct().sorted()

    /** The version to serve: the newest one only once every file of it is here, until then the one already served. */
    fun phoneVersion(serving: NsiteVersion, newest: NsiteVersion, held: Set<String>): NsiteVersion =
        if (newest.isNewerThan(serving) && held.containsAll(blobs(newest.paths))) newest else serving

    // Lines on the page, as the iPhone's

    fun filesLine(onPhone: Int, total: Int): String = when {
        total == 0 -> "Your site has no files."
        onPhone >= total -> if (total == 1) "Its 1 file is on this phone." else "All $total of its files are on this phone."
        else -> "$onPhone of $total files are on this phone. The rest show as not found until they sync."
    }

    fun comingLine(here: Int, total: Int): String =
        "A new version is on its way: $here of $total files are here. This one stays up until then."

    /** Under a site's name: "9 files, 1.2 MB, updated Dec 22, 2026". */
    fun detailLine(site: NsiteSite, locale: Locale = Locale.getDefault(), zone: ZoneId = ZoneId.systemDefault()): String {
        val n = site.version.paths.size
        val date = DateTimeFormatter.ofLocalizedDate(FormatStyle.MEDIUM).withLocale(locale)
        return listOfNotNull(
            "$n file${if (n == 1) "" else "s"}",
            site.bytes.takeIf { it > 0 }?.let { size(it, locale) },
            // A far-off date in a manifest must not take the page down.
            runCatching { "updated " + date.format(Instant.ofEpochSecond(site.version.createdAt).atZone(zone)) }.getOrNull(),
        ).joinToString(", ")
    }

    private fun size(bytes: Long, locale: Locale): String = when {
        bytes < 1_000 -> "$bytes bytes"
        bytes < 1_000_000 -> "${(bytes + 500) / 1_000} KB"
        bytes < 1_000_000_000 -> String.format(locale, "%.1f MB", bytes / 1e6)
        else -> String.format(locale, "%.2f GB", bytes / 1e9)
    }

    // Requests

    sealed interface Route {
        /** 200 (or 404 with the site's own 404 page) with this blob. */
        data class Blob(val sha256: String, val status: Int, val contentType: String, val withBody: Boolean) : Route
        data class Plain(val status: Int, val text: String, val withBody: Boolean) : Route
    }

    /** What a request head gets, before any file is read. Only the manifest is looked at, never the disk. */
    fun route(head: String, paths: Map<String, String>): Route {
        val parts = head.substringBefore("\r\n").split(' ').filter { it.isNotEmpty() }
        if (parts.size != 3 || !parts[2].startsWith("HTTP/1.")) return Route.Plain(400, "Bad request\n", true)
        val (method, target) = parts
        if (method != "GET" && method != "HEAD") return Route.Plain(405, "Only GET\n", true)
        val withBody = method == "GET"
        for (path in candidates(target)) {
            paths[path]?.let { return Route.Blob(it, 200, mimeType(path), withBody) }
        }
        paths[NOT_FOUND_PATH]?.let { return Route.Blob(it, 404, mimeType(NOT_FOUND_PATH), withBody) }
        return Route.Plain(404, "Not found\n", withBody)
    }

    /** NIP-5A: a missing path is answered with the site's own /404.html. */
    private const val NOT_FOUND_PATH = "/404.html"

    /**
     * The manifest paths to try for a request target, in order: `/` and `/dir/` are `index.html`; `/about` also tries
     * `/about/index.html` and `/about.html`. Empty when the target is bad.
     */
    fun candidates(target: String): List<String> {
        val path = target.takeWhile { it != '?' && it != '#' }
        if (!path.startsWith("/")) return emptyList()
        val decoded = percentDecode(path) ?: return emptyList()
        if ('\u0000' in decoded || '\\' in decoded) return emptyList()
        val segments = decoded.split('/').filter { it.isNotEmpty() }
        if (segments.any { it == ".." || it == "." }) return emptyList()
        if (segments.isEmpty()) return listOf("/index.html")
        val joined = "/" + segments.joinToString("/")
        if (decoded.endsWith("/")) return listOf("$joined/index.html")
        return if ('.' in segments.last()) listOf(joined) else listOf(joined, "$joined/index.html", "$joined.html")
    }

    /** Null for a broken escape or bytes that aren't UTF-8. `+` stays a plus: this is a path, not a form. */
    private fun percentDecode(s: String): String? {
        val out = ByteArrayOutputStream(s.length)
        var i = 0
        while (i < s.length) {
            if (s[i] != '%') {
                val end = s.indexOf('%', i).let { if (it < 0) s.length else it }
                out.write(s.substring(i, end).toByteArray())
                i = end
                continue
            }
            val hi = s.getOrNull(i + 1)?.let { Character.digit(it, 16) } ?: -1
            val lo = s.getOrNull(i + 2)?.let { Character.digit(it, 16) } ?: -1
            if (hi < 0 || lo < 0) return null
            out.write(hi * 16 + lo)
            i += 3
        }
        return try {
            Charsets.UTF_8.newDecoder().decode(ByteBuffer.wrap(out.toByteArray())).toString()
        } catch (_: CharacterCodingException) {
            null
        }
    }

    /** A reply head. One request per connection, then close. */
    fun head(status: Int, contentType: String, length: Long): ByteArray =
        ("HTTP/1.1 $status ${reason(status)}\r\nContent-Type: $contentType\r\nContent-Length: $length\r\n" +
            "Cache-Control: no-cache\r\nX-Content-Type-Options: nosniff\r\nConnection: close\r\n\r\n").toByteArray()

    private fun reason(status: Int): String = when (status) {
        200 -> "OK"
        400 -> "Bad Request"
        404 -> "Not Found"
        405 -> "Method Not Allowed"
        502 -> "Bad Gateway"
        else -> "Error"
    }

    fun mimeType(path: String): String = when (path.substringAfterLast('/').substringAfterLast('.', "").lowercase(Locale.ROOT)) {
        "html", "htm" -> "text/html; charset=utf-8"
        "css" -> "text/css; charset=utf-8"
        "js", "mjs" -> "text/javascript; charset=utf-8"
        "json", "map" -> "application/json"
        "webmanifest" -> "application/manifest+json"
        "txt", "md" -> "text/plain; charset=utf-8"
        "xml" -> "application/xml"
        "svg" -> "image/svg+xml"
        "png" -> "image/png"
        "jpg", "jpeg" -> "image/jpeg"
        "gif" -> "image/gif"
        "webp" -> "image/webp"
        "avif" -> "image/avif"
        "ico" -> "image/x-icon"
        "woff" -> "font/woff"
        "woff2" -> "font/woff2"
        "ttf" -> "font/ttf"
        "otf" -> "font/otf"
        "mp4" -> "video/mp4"
        "webm" -> "video/webm"
        "mp3" -> "audio/mpeg"
        "ogg" -> "audio/ogg"
        "wav" -> "audio/wav"
        "pdf" -> "application/pdf"
        "wasm" -> "application/wasm"
        else -> "application/octet-stream"
    }

    fun sha256(file: File): String {
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buf = ByteArray(1 shl 16)
            while (true) {
                val n = input.read(buf)
                if (n < 0) break
                digest.update(buf, 0, n)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) }
    }
}
