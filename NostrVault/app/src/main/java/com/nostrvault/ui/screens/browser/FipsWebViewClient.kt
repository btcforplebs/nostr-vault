package com.nostrvault.ui.screens.browser

import android.graphics.Bitmap
import android.webkit.RenderProcessGoneDetail
import android.webkit.WebResourceRequest
import android.webkit.WebResourceResponse
import android.webkit.WebView
import android.webkit.WebViewClient
import com.nostrvault.fips.FipsUrl
import com.nostrvault.fips.MeshPage
import com.nostrvault.fips.MeshPageRules
import com.nostrvault.fips.MeshSiteFetcher
import java.io.ByteArrayInputStream

/**
 * The in-app browser's rules for where a page may go (iOS/Mac: InAppBrowserNavigation + FipsSchemeHandler).
 *
 * - `http://<npub>.fips/…` keeps its real origin and every request to it, the page and its subresources, is
 *   answered here from the mesh door ([MeshSiteFetcher]). A `.fips` URL never reaches the network.
 * - A mesh page reaches no internet host by itself: its subresources to any other host are answered empty here
 *   (and refused before that by the page's policy, [FipsUrl.meshPolicy]); a top-level load off the mesh is asked
 *   about natively first, and one the app did not ask for (a script, a form, a refresh) is dropped.
 * - Any other scheme (`nostr:`, `lightning:`, `mailto:`…) goes back to the app, only when the reader tapped it;
 *   all but `mailto:`, `tel:` and `nostr:` ask the reader first ([ExternalLink]).
 */
internal class FipsWebViewClient(
    private val fetcher: MeshSiteFetcher,
    /**
     * False on a WebView too old for [MeshGuardScript] or [MeshProxy]: mesh pages are refused, as WebRTC or
     * preconnects could not be stopped.
     */
    private val guardInstalled: Boolean,
    /** The npubs of the owner's own devices, this one too. */
    private val ownDevices: () -> Set<String>,
    /** Whether the reader touched the page since the last question; uses the touch up ([BrowserTouch]). */
    private val takeTouch: () -> Boolean,
    private val clock: () -> Long = { System.nanoTime() / 1_000_000 },
) : WebViewClient() {
    /** A link this view does not open (another scheme), tapped by the reader. */
    var onExternal: (String) -> Unit = {}
    /** The reader tapped a link from a mesh page to the internet: ask first. */
    var onLeaveMesh: (String) -> Unit = {}
    /** The reader tapped a link to another `.fips` site (npub or port): ask first. */
    var onOpenMesh: (String) -> Unit = {}
    /** The reader tapped a link to another port of one of their own devices: say to type it. */
    var onMustType: (String) -> Unit = {}
    /** The page on screen changed (main thread). */
    var onPage: (String) -> Unit = {}
    var onFinished: (String) -> Unit = {}
    /** The page now on screen and in history, never one still on its way (main thread). */
    var onArrived: (String) -> Unit = {}
    /** The page's own process ended, and this view with it (main thread). */
    var onGone: (WebView) -> Unit = {}

    /** The site URL of the mesh page on screen, or null on a web page. Read on WebView's intercept threads. */
    @Volatile var meshPage: String? = null
        private set

    /**
     * The one top-level internet load a mesh page may make next: what the reader typed, confirmed, or went back
     * or forward to. Used once.
     */
    @Volatile var allowedOnce: String? = null

    /** The page that last came on screen, for [MeshPageRules]; null for our own pages. Not [WebView.getUrl], which may name one still loading. */
    @Volatile private var onScreen: String? = null

    /** The mesh site the app or the reader's own Back or Forward is opening, and when: one load, from any page. */
    @Volatile private var allowedMesh: Pair<String, Long>? = null

    /** The mesh load last refused: the page shown in its place has its address, but is ours, not the site's. */
    @Volatile private var refusedMesh: String? = null

    /** The next load of the mesh site [url] is the app's or the reader's own. Nothing for a web page. */
    fun allowMesh(url: String) { allowedMesh = FipsUrl.siteUrl(url)?.let { it to clock() } }

    /** Whether a top-level load of [site] may ask it. A script's `history.back()` comes only here, never to [shouldOverrideUrlLoading]. */
    private fun mayLoad(site: String): Boolean {
        if (FipsUrl.sameSite(onScreen, site)) return true
        val (allowed, at) = allowedMesh ?: return false
        if (!FipsUrl.sameSite(allowed, site)) return false
        allowedMesh = null
        return clock() - at <= ALLOWED_MS
    }

    /** The last link taken out of an app's open-in-Safari wrapper: wrapped again, it goes to the system browser. */
    private var lastUnwrapped: String? = null

    override fun shouldOverrideUrlLoading(view: WebView, request: WebResourceRequest): Boolean {
        val url = request.url.toString()
        val isMain = request.isForMainFrame
        val fromMesh = FipsUrl.meshNpub(view.url) != null
        // x.com sends in-app browsers to `x-safari-https://…`: open the real link here.
        if (isMain) FipsUrl.unwrapAppRedirect(url)?.let { real ->
            // loadUrl never comes back here: a `.fips` link in the wrapper is judged now, and never leaves for another browser.
            if (FipsUrl.isFipsHost(FipsUrl.hostOf(real))) {
                FipsUrl.siteUrl(real)?.let { openSite(view, it, request) } ?: showPage(view, MeshPage.Refused, real)
            }
            else if (real == lastUnwrapped) { lastUnwrapped = null; onExternal(real) }
            else { lastUnwrapped = real; view.loadUrl(real) }
            return true
        }
        return when (val nav = FipsUrl.navigation(url, isMain, fromMesh)) {
            FipsUrl.Navigation.Allow -> {
                val site = if (isMain) FipsUrl.siteUrl(url) else null
                when {
                    site == null -> false
                    !mayOpen(site, request) -> true
                    // shouldInterceptRequest is never asked about a redirect's target, so it would go to DNS: load it afresh.
                    request.isRedirect -> { view.loadUrl(site); true }
                    else -> false
                }
            }
            is FipsUrl.Navigation.Load -> { openSite(view, nav.url, request); true }
            FipsUrl.Navigation.Refuse -> {
                if (isMain) showPage(view, MeshPage.Refused, url)
                true
            }
            FipsUrl.Navigation.External -> {
                // Only what the reader tapped: a page can't fire app links by itself.
                if (request.hasGesture()) onExternal(url)
                true
            }
            is FipsUrl.Navigation.LeaveMesh -> {
                // A page can fake a link tap (`a.click()`), so even a tap only asks; script and refresh leaves drop.
                if (isMain && request.hasGesture()) onLeaveMesh(nav.url)
                true
            }
        }
    }

    /** Whether a page's move to the `.fips` [site] goes ahead now. One the reader must be asked about goes to [onOpenMesh]. */
    private fun mayOpen(site: String, request: WebResourceRequest): Boolean {
        val touched = !FipsUrl.sameSite(onScreen, site) && request.hasGesture() && takeTouch()
        return when (MeshPageRules.verdict(site, onScreen, touched, ownDevices())) {
            MeshPageRules.Verdict.Open -> true
            MeshPageRules.Verdict.Ask -> { onOpenMesh(site); false }
            MeshPageRules.Verdict.MustType -> { onMustType(site); false }
            MeshPageRules.Verdict.Drop -> false
        }
    }

    private fun openSite(view: WebView, site: String, request: WebResourceRequest) {
        if (mayOpen(site, request)) view.loadUrl(site)
    }

    override fun shouldInterceptRequest(view: WebView, request: WebResourceRequest): WebResourceResponse? {
        val url = request.url.toString()
        val isMain = request.isForMainFrame
        val allowed = isMain && allowedOnce == url
        val decision = FipsUrl.request(url, isMain, meshPage, allowed)
        if (isMain) {
            if (allowed) allowedOnce = null
            if (decision is FipsUrl.Request.Mesh) {
                if (!mayLoad(decision.site)) {
                    refusedMesh = decision.site
                    return html(if (MeshPageRules.needsTyping(decision.site, ownDevices())) MeshPage.html(MeshPage.TypeAddress, decision.site)
                        else MeshPage.leaveHtml(decision.site))
                }
                refusedMesh = null
            }
            when (decision) {
                is FipsUrl.Request.Mesh -> { meshPage = decision.site; MeshProxy.set(this, mesh = true, wait = true) }
                FipsUrl.Request.Pass -> { meshPage = null; MeshProxy.set(this, mesh = false, wait = true) }
                FipsUrl.Request.Block -> {}
            }
        }
        return when (decision) {
            FipsUrl.Request.Pass -> null
            FipsUrl.Request.Block -> if (isMain && FipsUrl.isFipsHost(FipsUrl.hostOf(url))) html(MeshPage.html(MeshPage.Refused, url)) else blocked()
            is FipsUrl.Request.Mesh -> {
                if (!guardInstalled) return if (isMain) html(MeshPage.html(MeshPage.OldWebView, url)) else blocked()
                when (val reply = fetcher.fetch(decision.npub, decision.site, request.method, isMain,
                    accept = request.requestHeaders["Accept"], range = request.requestHeaders["Range"])) {
                    is MeshSiteFetcher.Reply.Body -> WebResourceResponse(reply.mime, reply.charset, reply.status, reply.reason, reply.headers, reply.stream)
                    is MeshSiteFetcher.Reply.Page -> html(reply.html, reply.status, decision.npub)
                    MeshSiteFetcher.Reply.Fail -> blocked(502)
                }
            }
        }
    }

    override fun onPageStarted(view: WebView, url: String, favicon: Bitmap?) = pageOnScreen(url)

    override fun doUpdateVisitedHistory(view: WebView, url: String, isReload: Boolean) {
        onScreen = url.takeUnless { it.startsWith("data:") || it.startsWith("about:") || FipsUrl.sameSite(refusedMesh, it) }
        // It arrived, maybe from a cache that asked nothing: the leave to load it is used up.
        if (FipsUrl.sameSite(allowedMesh?.first, url)) allowedMesh = null
        pageOnScreen(url)
        // A refused site's page is ours, so there is nothing to save.
        onArrived(onScreen.orEmpty())
    }

    /** Back/forward from the page cache never asks shouldInterceptRequest: the page on screen is the truth. */
    private fun pageOnScreen(url: String) {
        // Our own pages (data:, about:) keep the mesh rules of the page before them.
        if (!url.startsWith("data:") && !url.startsWith("about:")) {
            meshPage = FipsUrl.siteUrl(url)
            claimProxy()
        }
        onPage(url)
    }

    /** This browser is on screen again: the proxy goes back to what its page needs, whatever another set. */
    fun claimProxy() = MeshProxy.set(this, mesh = meshPage != null, wait = false)

    override fun onPageFinished(view: WebView, url: String) = onFinished(url)

    /** The page crashed, or Android took its memory back. Anything but true here ends the whole app with it. */
    override fun onRenderProcessGone(view: WebView, detail: RenderProcessGoneDetail): Boolean {
        onGone(view)
        return true
    }

    private fun showPage(view: WebView, page: MeshPage, url: String) =
        view.loadDataWithBaseURL(null, MeshPage.html(page, url), "text/html", "utf-8", null)

    private fun html(body: String, status: Int = 200, npub: String? = null): WebResourceResponse {
        val headers = buildMap {
            put("Cache-Control", "no-store")
            // A page we wrote loads nothing at all.
            put("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'" + (npub?.let { "; form-action 'none'" } ?: ""))
        }
        return WebResourceResponse("text/html", "utf-8", status, reason(status), headers, ByteArrayInputStream(body.toByteArray()))
    }

    private fun blocked(status: Int = 403) =
        WebResourceResponse("text/plain", "utf-8", status, reason(status), mapOf("Cache-Control" to "no-store"), ByteArrayInputStream(ByteArray(0)))

    private fun reason(status: Int) = when (status) {
        200 -> "OK"; 403 -> "Forbidden"; 405 -> "Method Not Allowed"; 502 -> "Bad Gateway"; else -> "Status $status"
    }

    private companion object {
        /** A load starts right after it is allowed; one that never did must not leave the way open. */
        const val ALLOWED_MS = 10_000L
    }
}
