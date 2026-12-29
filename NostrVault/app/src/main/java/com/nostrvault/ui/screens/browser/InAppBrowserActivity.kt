package com.nostrvault.ui.screens.browser

import android.content.Context
import android.content.Intent
import android.os.Bundle
import android.util.Log
import android.widget.Toast
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import com.nostrvault.fips.FipsUrl
import com.nostrvault.fips.MeshSiteDoor
import com.nostrvault.ui.components.NostrWebLinks
import com.nostrvault.ui.theme.NostrVaultTheme
import dagger.hilt.android.AndroidEntryPoint
import java.lang.ref.WeakReference
import javax.inject.Inject

/**
 * Hosts [InAppBrowserScreen] over whatever screen the link was tapped on (iOS: a full-screen cover). Its own
 * activity, so every link tap, from any screen, sheet or dialog, opens it the same way: [InAppBrowser.open].
 *
 * One browser is open at a time. A second one (a link tapped in the app opened over the first) closes the first:
 * a hidden WebView keeps running its page's scripts, and a mesh page out of sight must not run while the web page
 * on screen has the WebView-wide [MeshProxy] off.
 */
@AndroidEntryPoint
class InAppBrowserActivity : ComponentActivity() {
    @Inject lateinit var door: MeshSiteDoor

    private var model: InAppBrowserModel? = null
    /** The page went to [WebAudioSession]: finishing must not close it. */
    private var handedOff = false

    override fun onCreate(savedInstanceState: Bundle?) {
        enableEdgeToEdge()
        super.onCreate(savedInstanceState)
        val url = intent.getStringExtra(EXTRA_URL)
        val reopened = if (intent.getBooleanExtra(EXTRA_REOPEN, false)) WebAudioSession.takeForReopen() else null
        // A page kept playing that is gone by now: nothing to show again.
        if (reopened == null && intent.getBooleanExtra(EXTRA_REOPEN, false)) { finish(); return }
        // One page at a time: a minimized page closes before another opens.
        if (reopened == null) WebAudioSession.close()
        open?.get()?.takeIf { it !== this }?.retire()
        open = WeakReference(this)
        val model = reopened?.also { it.attach(this) }
            ?: orNoWebView { InAppBrowserModel(this, door::ingress, door::ownDevices) }
            ?: return openWithoutWebView(url)
        this.model = model
        model.onExternal = { link ->
            finish()
            // nostr: comes back into the app through its own intent filter; mailto:, lightning: go to their apps.
            runCatching { startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(link)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)) }
        }
        setContent {
            NostrVaultTheme(oledMode = true) {
                InAppBrowserScreen(
                    model = model,
                    onClose = ::finish,
                    onMinimize = if (WebAudioSession.minimizeEnabled) ({ minimize(model) }) else null,
                    onShare = { share(it) },
                    onOpenInBrowser = { NostrWebLinks.openInSystemBrowser(this, it) },
                )
            }
        }
        if (reopened == null) { if (url != null) model.open(url) else model.startBlank() }
    }

    /** No WebView on this phone: a web page goes to the browser there is. A `.fips` one goes nowhere, as its npub would reach DNS. */
    private fun openWithoutWebView(url: String?) {
        val web = url?.let { FipsUrl.route(it, inApp = true) } as? FipsUrl.Route.Web
        // The browser app by name: a plain VIEW of a nostr web link would come straight back to this app.
        val opened = web != null && runCatching {
            startActivity(Intent(Intent.ACTION_VIEW, android.net.Uri.parse(web.url)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                .apply { selector = Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_APP_BROWSER) })
        }.isSuccess
        if (!opened) Toast.makeText(this, "Pages can't open here: Android System WebView is missing or turned off.", Toast.LENGTH_LONG).show()
        finish()
    }

    /** Keeps a page that plays ([WebAudioSession]); one that never played closes as Done does. */
    private fun minimize(page: InAppBrowserModel) {
        WebAudioSession.minimize(page) { kept ->
            if (kept) {
                handedOff = true
                // The WebView leaves this screen before the activity goes.
                setContent {}
                model = null
            }
            finish()
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        WebAudioSession.close()
        intent.getStringExtra(EXTRA_URL)?.let { model?.open(it) }
    }

    override fun onResume() {
        super.onResume()
        model?.resume()
    }

    override fun onPause() {
        model?.pause()
        super.onPause()
    }

    /** A newer browser opened: this one's page stops now, not when the system gets round to destroying it. */
    private fun retire() {
        // The WebView leaves the screen before it is destroyed.
        setContent {}
        model?.close()
        model = null
        finish()
    }

    private fun share(url: String) {
        val send = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, url)
        runCatching { startActivity(Intent.createChooser(send, null)) }
    }

    override fun onDestroy() {
        model?.close()
        model = null
        if (open?.get() === this) open = null
        super.onDestroy()
    }

    companion object {
        private const val EXTRA_URL = "url"
        private const val EXTRA_REOPEN = "reopen"

        /** The browser open now (main thread only). */
        private var open: WeakReference<InAppBrowserActivity>? = null

        /** No [url] opens the browser empty, on the saved sites. */
        fun intent(context: Context, url: String?): Intent =
            Intent(context, InAppBrowserActivity::class.java).putExtra(EXTRA_URL, url)
                .apply { if (context !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }

        /** Shows the minimized page again (the pill's tap), on the same model: no reload. */
        fun reopenIntent(context: Context): Intent =
            Intent(context, InAppBrowserActivity::class.java).putExtra(EXTRA_REOPEN, true)
                .apply { if (context !is android.app.Activity) addFlags(Intent.FLAG_ACTIVITY_NEW_TASK) }
    }
}

/**
 * Null when the phone has no working WebView: missing, turned off, or being updated right now. WebView says so by
 * throwing, an [Error] on the first try in a process (its class fails to load), so nothing narrower catches it.
 */
internal fun <T> orNoWebView(make: () -> T): T? = try {
    make()
} catch (e: Throwable) {
    if (e is VirtualMachineError) throw e
    Log.w("InAppBrowser", "No WebView: $e")
    null
}
