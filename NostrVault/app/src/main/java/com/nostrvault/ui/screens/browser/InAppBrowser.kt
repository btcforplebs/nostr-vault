package com.nostrvault.ui.screens.browser

import android.content.Context
import androidx.compose.ui.platform.UriHandler
import com.nostrvault.fips.FipsUrl

/**
 * Where a tapped link opens (iOS/Mac: InAppBrowser.swift). A `.fips` site always opens here over the mesh, never
 * in the system browser, which would send its npub to DNS; an http(s) page opens here while "Open Links in Nostr
 * Vault" is on (the default); `mailto:`, `tel:`, `nostr:` and http(s) go to the system; any other scheme asks first.
 */
object InAppBrowser {
    /** Settings → Privacy → Open Links in Nostr Vault. */
    private const val PREFS = "in_app_browser"
    private const val OPEN_LINKS_KEY = "open_links_in_app"

    fun opensLinksInApp(context: Context): Boolean =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).getBoolean(OPEN_LINKS_KEY, true)

    fun setOpensLinksInApp(context: Context, on: Boolean) =
        context.getSharedPreferences(PREFS, Context.MODE_PRIVATE).edit().putBoolean(OPEN_LINKS_KEY, on).apply()

    /** Opens [url] in the in-app browser when the route says so. False: the caller hands it to the system. */
    fun open(context: Context, url: String): Boolean {
        val target = when (val route = FipsUrl.route(url, opensLinksInApp(context))) {
            is FipsUrl.Route.Mesh -> route.url
            is FipsUrl.Route.Web -> route.url
            // Shown as the browser's "can't open here" page, not handed on.
            FipsUrl.Route.RefusedFips -> url
            FipsUrl.Route.System -> return false
        }
        context.startActivity(InAppBrowserActivity.intent(context, target))
        return true
    }

    /** The Mesh browser (the profile picture's hold menu): no page yet, the saved sites on screen, nothing contacted. */
    fun openMeshBrowser(context: Context) = context.startActivity(InAppBrowserActivity.intent(context, null))

    /**
     * The app's root [UriHandler]: every `uriHandler.openUri` (notes, bios, articles, DMs, marketplace, link
     * previews) lands here first, and only what the browser doesn't take reaches [system].
     */
    class Handler(private val context: Context, private val system: UriHandler) : UriHandler {
        override fun openUri(uri: String) {
            // A group link in a post opens the group's preview here, whose one Join opens the chat (Logen 12-16).
            // So does a post named by a plain nevent, note or naddr: here, not in whichever Nostr app Android picks.
            if (com.nostrvault.data.model.groups.GroupPostLinks.isGroupLink(uri) || com.nostrvault.data.model.BareNostrRefs.opensInApp(uri)) {
                com.nostrvault.ui.navigation.DeepLinkRouter.fromUri(uri, com.nostrvault.ui.navigation.BridgeEntityDecoder)
                    ?.let { com.nostrvault.ui.navigation.PendingDeepLink.post(it); return }
            }
            if (open(context, uri)) return
            // lightning:, bitcoin:, nostr+walletconnect:, intent: and unknown schemes ask first, as the in-app
            // browser does ([ExternalLink]): one tap on a link in a note shouldn't hand a wallet an invoice or a
            // connect link unseen. iOS twin: InAppBrowser.handOff (#3444).
            val activity = context as? android.app.Activity
            if (ExternalLink.opensDirectly(uri) || activity == null) {
                system.openUri(uri)
                return
            }
            if (activity.isFinishing || activity.isDestroyed) return
            android.app.AlertDialog.Builder(activity)
                .setTitle("Open in another app?")
                .setMessage("This link opens in another app:\n\n${ExternalLink.shown(uri)}")
                .setPositiveButton("Open") { _, _ ->
                    runCatching { system.openUri(uri) }
                        .onFailure { android.util.Log.w("InAppBrowser", "No app for link: ${it.message}") }
                }
                .setNegativeButton("Cancel", null)
                .show()
        }
    }
}
