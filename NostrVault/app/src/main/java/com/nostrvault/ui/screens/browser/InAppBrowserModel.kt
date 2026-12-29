package com.nostrvault.ui.screens.browser

import android.annotation.SuppressLint
import android.content.Context
import android.content.MutableContextWrapper
import android.graphics.Color
import android.os.Handler
import android.os.Looper
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.ViewGroup
import android.webkit.CookieManager
import android.webkit.PermissionRequest
import android.webkit.WebChromeClient
import android.webkit.WebSettings
import android.webkit.WebStorage
import android.webkit.WebView
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import androidx.webkit.WebViewCompat
import androidx.webkit.WebViewFeature
import com.nostrvault.fips.FipsUrl
import com.nostrvault.fips.MeshPage
import com.nostrvault.fips.MeshPageRules
import com.nostrvault.fips.MeshPortRoute
import com.nostrvault.fips.MeshSiteFetcher
import com.nostrvault.fips.MeshSiteIngress
import com.nostrvault.fips.MeshTunnel
import com.nostrvault.ui.screens.browser.BrowserQuestions.Kind as Kinds

/**
 * One in-app browser: its WebView and what the chrome shows (iOS/Mac: InAppBrowserModel.swift).
 *
 * The WebView has no JavaScript interface (no bridge into the app), no file or content access, no
 * permissions, [MeshGuardScript] in every frame, and [FipsWebViewClient] deciding every load. Cookies, storage
 * and cache are wiped when it closes.
 */
@SuppressLint("SetJavaScriptEnabled", "ClickableViewAccessibility")
class InAppBrowserModel(context: Context, door: (String, Int) -> MeshSiteIngress, private val ownDevices: () -> Set<String>) {
    enum class Kind { Mesh, Web }

    var address by mutableStateOf("")
        private set
    var title by mutableStateOf("")
        private set
    var kind by mutableStateOf(Kind.Web)
        private set
    var isLoading by mutableStateOf(false)
        private set
    var progress by mutableFloatStateOf(0f)
        private set
    var canGoBack by mutableStateOf(false)
        private set
    var canGoForward by mutableStateOf(false)
        private set
    /** The page on screen as a saved site's address; null for one that can't be saved ([SavedSite.addressFor]). */
    var addressToSave by mutableStateOf<String?>(null)
        private set
    /** "Waiting for the mesh…" while a mesh page waits for its tree parent. */
    var meshStatus by mutableStateOf<String?>(null)
        private set
    private val questions = BrowserQuestions()

    /** An internet page the reader tapped from a mesh page, waiting on their yes. */
    val leavingMesh: String? get() = questions.url(Kinds.LeaveMesh)

    /** Another `.fips` site the reader tapped a link to, waiting on their yes ([com.nostrvault.fips.MeshPageRules]). */
    val openingMesh: String? get() = questions.url(Kinds.OpenMesh)

    /** Another port of one of the reader's own devices, from a link: only typing it opens it. */
    val mustType: String? get() = questions.url(Kinds.MustType)

    /** A link for another app (`lightning:`, an unknown scheme…), waiting on the reader's yes ([ExternalLink]). */
    val confirmingExternal: String? get() = questions.url(Kinds.External)

    /** The reader said no, or OK to a question with no yes. */
    fun dismissQuestion() = questions.dismiss()

    /** The `.fips` site the reader last typed: the one own-device port that opens ([MeshPageRules.needsTyping]). */
    private var typedSite: String? = null

    /** Links the browser does not open (`nostr:`, `mailto:`…), handed back to the app. */
    var onExternal: (String) -> Unit = {}

    private val main = Handler(Looper.getMainLooper())
    private val portRoute = context.applicationContext.let { app -> MeshPortRoute.Live { MeshTunnel.find(app) } }
    private val fetcher = MeshSiteFetcher(door, portRoute = portRoute).apply { onStatus = { s -> main.post { meshStatus = s } } }
    private val guardInstalled = WebViewFeature.isFeatureSupported(WebViewFeature.DOCUMENT_START_SCRIPT) && MeshProxy.isSupported
    private val touch = context.applicationContext.let { app -> BrowserTouch { BrowserTouch.assisted(app) } }
    private val client = FipsWebViewClient(fetcher, guardInstalled, ownDevices, takeTouch = { touch.take() })

    /**
     * The WebView's context: the browser activity while it shows, the application while the page is minimized
     * ([WebAudioSession]), so a finished activity is not kept alive by a playing page. Select pop-ups and JS
     * dialogs need an activity, so it goes back to one on [attach].
     */
    private val host = MutableContextWrapper(context)

    /** Minimized: the activity's onPause must not pause the page's media. */
    var minimized = false
        private set

    /** The page's view: a new one when its process ends ([pageGone]). */
    var webView: WebView by mutableStateOf(newWebView())
        private set

    /** The page's process ended while it was on screen: say so, and open it again only when the reader asks. */
    var pageStopped by mutableStateOf(false)
        private set

    private fun newWebView(): WebView = WebView(host).apply {
        setBackgroundColor(Color.BLACK)
        settings.apply {
            javaScriptEnabled = true
            domStorageEnabled = true
            allowFileAccess = false
            allowContentAccess = false
            setGeolocationEnabled(false)
            mediaPlaybackRequiresUserGesture = true
            mixedContentMode = WebSettings.MIXED_CONTENT_NEVER_ALLOW
            // target=_blank and window.open load here: one page at a time.
            setSupportMultipleWindows(false)
            javaScriptCanOpenWindowsAutomatically = false
            builtInZoomControls = true
            displayZoomControls = false
            loadWithOverviewMode = true
            useWideViewPort = true
        }
        CookieManager.getInstance().setAcceptThirdPartyCookies(this, false)
        webViewClient = client
        // Only noted, never used up: the page gets them as always.
        setOnTouchListener { _, event -> if (event.actionMasked == MotionEvent.ACTION_DOWN) touch.note(); false }
        setOnKeyListener { _, _, event -> if (event.action == KeyEvent.ACTION_DOWN) touch.note(); false }
        webChromeClient = object : WebChromeClient() {
            override fun onProgressChanged(view: WebView, newProgress: Int) {
                this@InAppBrowserModel.progress = newProgress / 100f
                this@InAppBrowserModel.isLoading = newProgress < 100
                refreshNav()
            }
            override fun onReceivedTitle(view: WebView, t: String?) { this@InAppBrowserModel.title = t.orEmpty() }
            // Camera, microphone, MIDI, protected media: never from a page in here.
            override fun onPermissionRequest(request: PermissionRequest) = request.deny()
        }
        if (guardInstalled) WebViewCompat.addDocumentStartJavaScript(this, MeshGuardScript.SOURCE, setOf("*"))
    }

    /** The page dropped while the app was off screen, opened again on return ([BrowserBackgroundDrop]). */
    private var dropped: String? = null
    private var closed = false
    private val onScreenListener: (Boolean) -> Unit = { on ->
        main.post { if (on) reopenAfterBackground() else dropForBackground() }
    }

    init {
        com.nostrvault.data.remote.AppOnScreen.addListener(onScreenListener)
        client.onExternal = { handOff(it) }
        client.onLeaveMesh = { questions.ask(Kinds.LeaveMesh, it) }
        client.onOpenMesh = { questions.ask(Kinds.OpenMesh, it) }
        client.onMustType = { questions.ask(Kinds.MustType, it) }
        client.onPage = { url -> pageChanged(url) }
        client.onArrived = { url -> addressToSave = SavedSite.addressFor(url) }
        client.onFinished = { isLoading = false; refreshNav() }
        client.onGone = { pageGone(it) }
    }

    private fun refreshNav() {
        canGoBack = webView.canGoBack()
        val list = webView.copyBackForwardList()
        canGoForward = webView.canGoForward() &&
            BrowserBackgroundDrop.canGoForwardTo(list.getItemAtIndex(list.currentIndex + 1)?.url)
    }

    private fun pageChanged(url: String) {
        refreshNav()
        if (url.startsWith("about:") || url.startsWith("data:")) return
        kind = if (FipsUrl.meshNpub(url) != null) Kind.Mesh else Kind.Web
        address = url
    }

    /** Opens [url] here: a `.fips` site over the mesh, an http(s) page on the web. */
    fun open(url: String) = open(url, saved = null)

    /** [saved] is the address of the saved site the reader tapped, for this one load ([MeshPageRules.opens]). */
    private fun open(url: String, saved: String?) {
        dropped = null
        pageStopped = false
        when (val route = FipsUrl.route(url, inApp = true)) {
            is FipsUrl.Route.Mesh -> {
                kind = Kind.Mesh; address = route.url
                if (MeshPageRules.opens(route.url, typedSite, ownDevices(), saved)) {
                    client.allowMesh(route.url)
                    webView.loadUrl(route.url)
                } else webView.loadDataWithBaseURL(null, MeshPage.html(MeshPage.TypeAddress, route.url), "text/html", "utf-8", null)
            }
            is FipsUrl.Route.Web -> {
                kind = Kind.Web; address = route.url
                // The reader asked for it: allowed even from a mesh page.
                client.allowedOnce = route.url
                client.allowMesh(route.url)
                webView.loadUrl(route.url)
            }
            FipsUrl.Route.RefusedFips -> {
                kind = Kind.Mesh; address = url
                webView.loadDataWithBaseURL(null, MeshPage.html(MeshPage.Refused, url), "text/html", "utf-8", null)
            }
            FipsUrl.Route.System -> handOff(url)
        }
    }

    /** A tap in the reader's own list of saved sites: counts as typing that exact address. Only the app's list calls this, never a page. */
    internal fun openSaved(site: SavedSite) = open(site.address, saved = site.address)

    /** The Mesh browser: no page yet, the address bar ready for a `.fips` site. */
    fun startBlank() { kind = Kind.Mesh }

    /** Nothing opened yet: the saved sites show instead of a page. */
    val hasNoPage: Boolean get() = address.isEmpty()

    /** The address bar's Go. False for text that is not an address. */
    fun submit(text: String): Boolean {
        val url = FipsUrl.typedUrl(text) ?: return false
        (FipsUrl.route(url, inApp = true) as? FipsUrl.Route.Mesh)?.let { typedSite = it.url }
        open(url)
        return true
    }

    /** `mailto:`, `tel:`, `nostr:` go straight to their app; any other scheme asks first. */
    private fun handOff(url: String) {
        if (ExternalLink.opensDirectly(url)) onExternal(url) else questions.ask(Kinds.External, url)
    }

    /** The reader said yes to opening [confirmingExternal] in another app. */
    fun openExternal() {
        val url = questions.accept(Kinds.External) ?: return
        onExternal(url)
    }

    /** The reader said yes to leaving the mesh for [leavingMesh]. */
    fun leaveMesh() {
        val url = questions.accept(Kinds.LeaveMesh) ?: return
        open(url)
    }

    /** The reader said yes to opening [openingMesh]. */
    fun openMesh() {
        val url = questions.accept(Kinds.OpenMesh) ?: return
        open(url)
    }

    fun reloadOrStop() = when {
        pageStopped -> reopenStopped()
        isLoading -> webView.stopLoading()
        else -> webView.reload()
    }

    /** By [open], so a mesh page is judged anew. */
    fun reopenStopped() = open(address)

    /** [gone]'s process ended: it can only be destroyed. A new view takes its place, empty. */
    private fun pageGone(gone: WebView) {
        if (closed || gone !== webView) return
        (gone.parent as? ViewGroup)?.removeView(gone)
        webView = newWebView()
        gone.destroy()
        questions.dismiss()
        isLoading = false
        progress = 0f
        refreshNav()
        // Dropped off screen: it opens again by itself on return ([reopenAfterBackground]).
        pageStopped = dropped == null && !hasNoPage
    }

    fun goBack() = step(-1)
    fun goForward() = step(1)

    /** Back and forward go where the reader already was, even off the mesh. */
    private fun step(by: Int) {
        val list = webView.copyBackForwardList()
        val item = list.getItemAtIndex(list.currentIndex + by) ?: return
        if (by > 0 && !BrowserBackgroundDrop.canGoForwardTo(item.url)) return
        client.allowedOnce = item.url
        client.allowMesh(item.url)
        webView.goBackOrForward(by)
    }

    /** What Share hands out. */
    val shareUrl: String? get() = address.takeIf { it.isNotEmpty() }

    /** The page for the default browser: web pages only. A mesh page there would resolve its npub through DNS. */
    val systemBrowserUrl: String?
        get() = address.takeIf { kind == Kind.Web && FipsUrl.route(it, inApp = true) is FipsUrl.Route.Web }

    /** The browser is on screen again (activity onResume). */
    fun resume() {
        webView.onResume()
        client.claimProxy()
    }

    /**
     * Another screen covers the browser (activity onPause): animations and media pause. Scripts keep running, so a
     * second browser closes this one ([InAppBrowserActivity]).
     */
    fun pause() {
        if (!minimized) webView.onPause()
    }

    /** Minimize: off the screen and off the activity, still running and still loud enough to keep its renderer. */
    fun detach() {
        minimized = true
        (webView.parent as? ViewGroup)?.removeView(webView)
        host.baseContext = host.applicationContext
        webView.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, false)
    }

    /** Reopened in a new browser activity: the same page, not reloaded. */
    fun attach(activity: Context) {
        minimized = false
        host.baseContext = activity
        webView.setRendererPriorityPolicy(WebView.RENDERER_PRIORITY_IMPORTANT, true)
    }

    /** The browser is closing: stop loads, and keep nothing it stored. */
    fun close() {
        closed = true
        dropped = null
        com.nostrvault.data.remote.AppOnScreen.removeListener(onScreenListener)
        webView.stopLoading()
        webView.loadUrl("about:blank")
        webView.clearHistory()
        webView.clearCache(true)
        webView.clearFormData()
        CookieManager.getInstance().removeAllCookies(null)
        CookieManager.getInstance().flush()
        WebStorage.getInstance().deleteAllData()
        webView.destroy()
        // The override is WebView-wide: it goes with this browser only if this browser set it.
        MeshProxy.release(client)
    }

    /** The app left the screen: the page goes blank so it runs nothing and its renderer can be taken back. */
    fun dropForBackground() {
        val page = BrowserBackgroundDrop.pageToDrop(webView.url, closed, minimized, dropped != null) ?: return
        dropped = page
        webView.stopLoading()
        webView.loadUrl(BrowserBackgroundDrop.BLANK)
        isLoading = false
        progress = 0f
    }

    /** The app is back: the dropped page opens again, fresh. */
    fun reopenAfterBackground() {
        if (closed) return
        val page = dropped ?: return
        dropped = null
        val list = webView.copyBackForwardList()
        val back = list.getItemAtIndex(list.currentIndex - 1)?.url
        client.allowedOnce = page
        client.allowMesh(page)
        when (val step = BrowserBackgroundDrop.reopen(page, webView.url, back)) {
            BrowserBackgroundDrop.Reopen.GoBack -> webView.goBack()
            is BrowserBackgroundDrop.Reopen.Load -> webView.loadUrl(step.url)
        }
    }
}
