package com.nostrvault.fips

import java.net.URLDecoder
import java.text.Normalizer
import okhttp3.HttpUrl.Companion.toHttpUrlOrNull

/**
 * Addresses for the in-app browser: which links open in it, and how a `<npub>.fips` site maps onto the mesh
 * door (iOS/Mac: Models/FipsURL.swift).
 *
 * A `.fips` address names a node by its npub; nothing is looked up. Android keeps the site's real origin,
 * `http://<npub>.fips/…`, and answers every request to it from the WebView's `shouldInterceptRequest`
 * through `NvFipsIngress` (the door), so root-relative links resolve against the site. iOS shows the same
 * page under its own `nvfips://` scheme instead, because WKWebView can't intercept http. A `.fips` URL must
 * never reach DNS: there it would only leak the npub and load whatever a resolver answered (FipsHostGuard).
 * A port other than 80 is read through FIPS Node's tunnel at the site's own fd address ([MeshPortRoute]).
 */
object FipsUrl {
    /** The port the mesh door serves (fips-v2 `MESH_PORT`). Other ports go through FIPS Node ([MeshPortRoute]). */
    const val MESH_PORT = 80

    private val npubRegex = Regex("^npub1[02-9ac-hj-np-z]{58}$")

    /** Any host under `.fips`, npub or not (case-insensitive, trailing dot too). */
    fun isFipsHost(host: String?): Boolean {
        val h = host?.lowercase()?.trimEnd('.') ?: return false
        return h == "fips" || h.endsWith(".fips")
    }

    /** The npub a `.fips` host names: `<npub>.fips` only. Hosts-file names (`site.fips`) are not supported. */
    fun npubInFipsHost(host: String?): String? {
        val h = host?.lowercase()?.removeSuffix(".") ?: return null
        if (!h.endsWith(".fips")) return null
        return h.removeSuffix(".fips").takeIf { npubRegex.matches(it) }
    }

    /** A URL's parts as written. [authority] is null when it names no host (`mailto:`, `data:`). */
    private class Parts(val scheme: String, val authority: String?, val path: String, val query: String?, val fragment: String?) {
        private val hostAndPort = authority?.let(::plainAuthority).orEmpty()
        // An IPv6 host has colons of its own, inside its brackets.
        private val hostEnd = hostAndPort.indexOfAny(charArrayOf(':', '/', '\\', '?', '#'), if (hostAndPort.startsWith("[")) hostAndPort.indexOf(']') + 1 else 0)
            .let { if (it < 0) hostAndPort.length else it }
        val host: String? = hostAndPort.substring(0, hostEnd).ifEmpty { null }
        /** What follows the host, without its colon: "" for no port. */
        val port: String = hostAndPort.substring(hostEnd).removePrefix(":")
    }

    private val schemeRegex = Regex("^[A-Za-z][A-Za-z0-9+.-]*(?=:)")
    private val webSchemes = setOf("http", "https", "ws", "wss")

    /**
     * [url] split where a browser splits it, whatever characters it holds. `java.net.URI` refuses a whole URL over one
     * raw `|` or `{`, which a WebView leaves in it, and then a `.fips` host would go unseen. Null without a scheme.
     */
    private fun split(url: String): Parts? {
        // A browser trims the ends and drops line breaks and tabs.
        val text = url.trim { it <= ' ' }.filterNot { it == '\t' || it == '\n' || it == '\r' }
        val scheme = schemeRegex.find(text)?.value ?: return null
        val web = scheme.lowercase() in webSchemes
        val afterScheme = text.substring(scheme.length + 1)
        val rest = when {
            // Any number of slashes, either way round, opens an http(s) host.
            web -> afterScheme.trimStart('/', '\\')
            afterScheme.startsWith("//") -> afterScheme.substring(2)
            else -> null
        }
        val authority = rest?.takeWhile { it != '/' && it != '?' && it != '#' && !(web && it == '\\') }
        val tail = rest?.substring(authority.orEmpty().length) ?: afterScheme
        val beforeFragment = tail.substringBefore('#')
        val path = beforeFragment.substringBefore('?')
        return Parts(
            scheme.lowercase(), authority, if (web) path.replace('\\', '/') else path,
            query = if ('?' in beforeFragment) beforeFragment.substringAfter('?') else null,
            fragment = if ('#' in tail) tail.substringAfter('#') else null,
        )
    }

    /**
     * The host and port in [authority], without a name and password, read as a browser reads them: `site%2Efips`,
     * `site\u3002fips` and full-width letters are all `site.fips`.
     */
    private fun plainAuthority(authority: String): String {
        val bytes = java.io.ByteArrayOutputStream()
        var i = 0
        while (i < authority.length) {
            val code = if (authority[i] == '%' && i + 2 < authority.length) authority.substring(i + 1, i + 3).toIntOrNull(16) else null
            if (code != null && authority[i + 1] != '+' && authority[i + 1] != '-') { bytes.write(code); i += 3; continue }
            val end = i + Character.charCount(authority.codePointAt(i))
            bytes.write(authority.substring(i, end).toByteArray())
            i = end
        }
        val plain = bytes.toByteArray().decodeToString().substringAfterLast('@')
        if (plain.all { it.code in 0x21..0x7E }) return plain
        return Normalizer.normalize(plain, Normalizer.Form.NFKC).replace('\u3002', '.').filterNot(::drawsNothing)
    }

    /** What a browser leaves out of a host name: soft hyphens, joiners, variation selectors, control characters. */
    private fun drawsNothing(c: Char): Boolean = c <= ' ' || c.isISOControl() || c.category == CharCategory.FORMAT ||
        c == '\u034F' || c in '\u180B'..'\u180F' || c in '\uFE00'..'\uFE0F'

    private fun schemeOf(url: String): String = split(url)?.scheme.orEmpty()

    /** The host of a URL that names one, read as a browser reads it. Null for `mailto:`, `data:`, junk. */
    fun hostOf(url: String): String? = split(url)?.host

    /** [text] with spaces and control characters percent-encoded, as a browser sends them; the rest stays as it is. */
    private fun sendable(text: String): String =
        if (text.none { it <= ' ' || it == '\u007F' }) text
        else text.map { if (it <= ' ' || it == '\u007F') "%%%02X".format(it.code) else it.toString() }.joinToString("")

    /**
     * `http(s)://<npub>.fips[:port]/a?b#c` as the browser loads it: `http://<npub>.fips[:port]/a?b#c`, port 80
     * left out. Null for a host that is not an npub. https is read as http: the mesh session is already
     * end-to-end encrypted to that npub, and the door speaks plain HTTP. User info is dropped.
     */
    fun siteUrl(url: String): String? {
        val parts = split(url)?.takeIf { it.scheme == "http" || it.scheme == "https" } ?: return null
        val npub = npubInFipsHost(parts.host) ?: return null
        val number = if (parts.port.isEmpty()) MESH_PORT else parts.port.takeIf { p -> p.all { it in '0'..'9' } }?.toIntOrNull()
        if (number == null || number !in 1..65535) return null
        val port = if (number == MESH_PORT) "" else ":$number"
        val query = parts.query?.let { "?$it" } ?: ""
        val fragment = parts.fragment?.let { "#$it" } ?: ""
        return "http://$npub.fips$port" + sendable(parts.path.ifEmpty { "/" } + query + fragment)
    }

    /** The npub a page URL reads from over the mesh, or null for anything else. */
    fun meshNpub(url: String?): String? = url?.let { siteUrl(it) }?.let { npubInFipsHost(hostOf(it)) }

    /** The port a site URL names: its own, or [MESH_PORT]. */
    fun portOf(site: String): Int = split(site)?.port?.toIntOrNull() ?: MESH_PORT

    /**
     * Whether two `http(s)://<npub>.fips[:port]/…` URLs are one site: the same npub **and** port. One node may
     * serve several sites, each on its own port, and a page may read its own only. False when either is not one.
     */
    fun sameSite(a: String?, b: String?): Boolean {
        if (a == null || b == null) return false
        val npub = meshNpub(a) ?: return false
        return npub == meshNpub(b) && portOf(a) == portOf(b)
    }

    /**
     * The loopback door request for a site URL: `<base><path>?<query>`, where `base` is the engine's
     * `http://127.0.0.1:<port>/<token>`. The fragment stays in the page. Null when either is not one.
     */
    fun doorUrl(base: String, site: String): String? {
        val b = split(base) ?: return null
        if (b.scheme != "http" || (b.host != "127.0.0.1" && b.host != "[::1]")) return null
        val s = split(siteUrl(site) ?: return null) ?: return null
        if (portOf(site) != MESH_PORT) return null
        val root = base.trimEnd('/')
        return root + s.path + (s.query?.let { "?$it" } ?: "")
    }

    /** The `Host` the site gets: its own name (and port, when not 80), as a browser on a FIPS daemon sends it. */
    fun hostHeader(site: String): String? = meshNpub(site)?.let { npub ->
        val port = portOf(site)
        if (port == MESH_PORT) "$npub.fips" else "$npub.fips:$port"
    }

    /**
     * A mesh reply's `Location`, made safe: a relative one resolves against the page (so it stays on the site),
     * an absolute `.fips` one becomes its site URL, any other absolute URL is kept (it leaves the mesh, which the
     * navigation rules then handle). Null for a `.fips` target the door can't serve, so it never reaches DNS.
     */
    fun redirectTarget(location: String, from: String): String? {
        // Only http(s) comes out of this, and it takes the characters a browser takes.
        val text = from.toHttpUrlOrNull()?.resolve(location.trim())?.toString() ?: return null
        return if (isFipsHost(hostOf(text))) siteUrl(text) else text
    }

    // Link taps

    sealed interface Route {
        /** A `.fips` site: the browser, over the mesh. */
        data class Mesh(val url: String) : Route
        /** An http(s) page on the internet: the browser. */
        data class Web(val url: String) : Route
        /** A `.fips` address the browser can't open (not an npub): refused, never sent to DNS. */
        data object RefusedFips : Route
        /** Everything else (mailto:, lightning:, nostr:…), or the toggle is off: the system. */
        data object System : Route
    }

    /**
     * Where a tapped link goes. [inApp] is "Open links in Nostr Vault". Even with it off, a `.fips` link never
     * goes to the system browser: that would resolve the npub through DNS.
     */
    fun route(url: String, inApp: Boolean): Route {
        val scheme = schemeOf(url)
        if (scheme != "http" && scheme != "https") return Route.System
        if (isFipsHost(hostOf(url))) return siteUrl(url)?.let { Route.Mesh(it) } ?: Route.RefusedFips
        return if (inApp) Route.Web(url.trim()) else Route.System
    }

    // Inside the browser

    sealed interface Navigation {
        data object Allow : Navigation
        /** A `.fips` site in another shape (https, :80, user info): load its plain site URL instead. */
        data class Load(val url: String) : Navigation
        /** A `.fips` address the door can't serve, or a top-level `data:`/`blob:` page: refused, never sent to DNS. */
        data object Refuse : Navigation
        /** Another scheme (`nostr:`, `lightning:`, `mailto:`…): back to the app, if the reader tapped it. */
        data object External : Navigation
        /** An internet page asked for from a mesh page: only after the reader confirms it (the site sees the IP). */
        data class LeaveMesh(val url: String) : Navigation
    }

    /**
     * Where a navigation inside the browser may go (WebViewClient.shouldOverrideUrlLoading). A `.fips` URL never
     * reaches the network: top-level it is served over the mesh, in a frame or as a websocket it is refused (the
     * door is HTTP only). From a mesh page ([fromMesh]) nothing goes to the internet by itself: a frame
     * is refused, a page waits for the reader ([Navigation.LeaveMesh]).
     */
    fun navigation(url: String, isMainFrame: Boolean, fromMesh: Boolean): Navigation {
        when (val scheme = schemeOf(url)) {
            "http", "https", "ws", "wss" -> {
                if (!isFipsHost(hostOf(url))) {
                    if (!fromMesh) return Navigation.Allow
                    return if (isMainFrame && scheme.startsWith("http")) Navigation.LeaveMesh(url) else Navigation.Refuse
                }
                if (!isMainFrame || !scheme.startsWith("http")) return Navigation.Refuse
                val site = siteUrl(url) ?: return Navigation.Refuse
                return if (site == url) Navigation.Allow else Navigation.Load(site)
            }
            LEAVE_SCHEME -> {
                val target = leaveTarget(url)
                if (!isMainFrame || target == null) return Navigation.Refuse
                if (isFipsHost(hostOf(target))) return siteUrl(target)?.let { Navigation.Load(it) } ?: Navigation.Refuse
                return Navigation.LeaveMesh(target)
            }
            "about" -> return Navigation.Allow
            "data", "blob" -> return if (isMainFrame) Navigation.Refuse else Navigation.Allow
            "javascript", "file", "content", "intent", "" -> return Navigation.Refuse
            else -> return Navigation.External
        }
    }

    /**
     * A mesh page's off-mesh link, as the page script hands it over the moment it is clicked:
     * `nvleave:<percent-encoded http(s) URL>`. A browser may open a connection to a clicked http(s) link's host
     * before the app is asked; to this scheme it opens none.
     */
    const val LEAVE_SCHEME = "nvleave"

    fun leaveTarget(url: String): String? {
        if (schemeOf(url) != LEAVE_SCHEME) return null
        val text = try { URLDecoder.decode(url.trim().substring(LEAVE_SCHEME.length + 1).replace("+", "%2B"), "UTF-8") } catch (_: Exception) { return null }
        return text.takeIf { isWebLink(it) }
    }

    private const val APP_REDIRECT_PREFIX = "x-safari-"

    /**
     * An app's "open this in Safari" wrapper (X sends in-app browsers to `x-safari-https://redirect.x.com/…`):
     * the real http(s) link inside it, or null for anything else. A `url=` http(s) target wins over the
     * wrapper's own address. iOS/Mac: FipsURL.unwrapAppRedirect.
     */
    fun unwrapAppRedirect(url: String): String? {
        val text = url.trim()
        if (!text.startsWith(APP_REDIRECT_PREFIX, ignoreCase = true)) return null
        val rest = text.substring(APP_REDIRECT_PREFIX.length)
        val inner = rest.substringBefore(':').lowercase() + ":" + rest.substringAfter(':', "")
        if (!isWebLink(inner)) return null
        val target = split(inner)?.query?.split('&')
            ?.firstOrNull { it.startsWith("url=") }
            ?.let { try { URLDecoder.decode(it.removePrefix("url=").replace("+", "%2B"), "UTF-8") } catch (_: Exception) { null } }
        return target?.takeIf { isWebLink(it) } ?: inner
    }

    private fun isWebLink(url: String): Boolean {
        val s = schemeOf(url)
        return (s == "http" || s == "https") && !hostOf(url).isNullOrEmpty()
    }

    // Every request the page makes (WebViewClient.shouldInterceptRequest)

    sealed interface Request {
        /** Read it over the mesh from [npub]: the door for port 80, FIPS Node's tunnel for another ([site]'s port). */
        data class Mesh(val npub: String, val site: String) : Request
        /** Answer with nothing: it must not reach the network. */
        data object Block : Request
        /** The internet, as any browser. */
        data object Pass : Request
    }

    /**
     * What one request may do. [meshPage] is the site URL of the mesh page on screen, or null on a web page.
     * - A `.fips` request never passes: a page's own site, npub and port ([sameSite]), or a top-level load reads
     *   over the mesh; any other `.fips` request, a web page's included, is blocked, so a web page can't make the
     *   engine dial an npub.
     * - On a mesh page nothing reaches an internet host: every subresource is blocked, and a top-level load only
     *   passes when the app asked for it ([allowedTopLevel]: the reader typed it or confirmed leaving the mesh).
     */
    fun request(url: String, isMainFrame: Boolean, meshPage: String?, allowedTopLevel: Boolean): Request {
        val scheme = schemeOf(url)
        val host = hostOf(url)
        if (scheme == "http" || scheme == "https" || scheme == "ws" || scheme == "wss") {
            if (isFipsHost(host)) {
                val npub = npubInFipsHost(host)
                val site = siteUrl(url)
                if (npub == null || site == null) return Request.Block
                return if (isMainFrame || sameSite(site, meshPage)) Request.Mesh(npub, site) else Request.Block
            }
            if (meshPage == null) return Request.Pass
            return if (isMainFrame && allowedTopLevel) Request.Pass else Request.Block
        }
        // data:, blob: and the like never hit the network; anything else stays off a mesh page.
        return if (meshPage == null || scheme == "data" || scheme == "blob") Request.Pass else Request.Block
    }

    /**
     * The policy every mesh page is served with, on top of the site's own: it may load from its own site only,
     * npub and [port] (no other host, no websocket: a `ws://<npub>.fips` would go to DNS, as WebView never intercepts sockets),
     * and post forms nowhere. Inline script and style stay allowed: the policy is about where bytes go.
     */
    fun meshPolicy(npub: String, port: Int): String {
        val self = "http://$npub.fips" + if (port == MESH_PORT) "" else ":$port"
        return "default-src $self data: blob: 'unsafe-inline' 'unsafe-eval'; " +
            "connect-src $self; form-action $self; frame-src $self; worker-src $self blob:; " +
            "base-uri $self; object-src 'none'"
    }

    /** The site's response headers that the browser keeps. */
    private val droppedHeaders = setOf(
        "content-length", "content-encoding", "transfer-encoding", "connection", "keep-alive",
        // A site over the mesh can't set what WebView would keep after the page: HSTS, Alt-Svc, cookies.
        "strict-transport-security", "alt-svc", "set-cookie", "set-cookie2",
        // Link: preconnect / preload hints to other hosts, which no rule here could stop.
        "link", "refresh", "x-dns-prefetch-control", "content-type",
    )

    /**
     * A mesh reply's headers for the WebView: the site's own minus [droppedHeaders], with [meshPolicy] added to
     * any policy the site sent (two policies both hold) and DNS prefetch off.
     */
    fun meshHeaders(npub: String, port: Int, site: Map<String, String>): Map<String, String> {
        val out = LinkedHashMap<String, String>()
        var sitePolicy: String? = null
        for ((k, v) in site) {
            val key = k.lowercase()
            if (key in droppedHeaders) continue
            if (key == "content-security-policy") { sitePolicy = v; continue }
            out[k] = v
        }
        out["Content-Security-Policy"] = listOfNotNull(sitePolicy, meshPolicy(npub, port)).joinToString(", ")
        out["X-DNS-Prefetch-Control"] = "off"
        out["Cache-Control"] = "no-store"
        return out
    }

    /**
     * What the reader typed in the address bar, as a URL to open: a bare `<npub>.fips/…` gets http, `example.com`
     * gets https. Null for blank input or text with a space.
     */
    fun typedUrl(text: String): String? {
        val t = text.trim()
        if (t.isEmpty() || t.contains(' ')) return null
        val scheme = schemeOf(t)
        if ((scheme == "http" || scheme == "https") && !hostOf(t).isNullOrEmpty()) return t
        val hostPart = t.substringBefore('/').substringBefore(':')
        val url = (if (isFipsHost(hostPart)) "http://" else "https://") + t
        return url.takeIf { !hostOf(it).isNullOrEmpty() }
    }

    /** Text safe inside HTML element content and quoted attributes. */
    fun htmlEscaped(text: String): String = buildString(text.length) {
        for (c in text) when (c) {
            '&' -> append("&amp;")
            '<' -> append("&lt;")
            '>' -> append("&gt;")
            '"' -> append("&quot;")
            '\'' -> append("&#39;")
            else -> append(c)
        }
    }
}
