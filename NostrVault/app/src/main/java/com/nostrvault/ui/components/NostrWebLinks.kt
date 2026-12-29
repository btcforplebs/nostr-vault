package com.nostrvault.ui.components

import android.content.ActivityNotFoundException
import android.content.Context
import android.content.Intent
import android.net.Uri
import com.nostrvault.data.model.LiveStream
import com.nostrvault.data.model.VaultNoteScope
import com.nostrvault.relay.HavenBridge

/**
 * "Open in …" links out to the rest of Nostr: the web app that does each kind
 * of post best, named by naddr or nprofile so it fetches the same event we
 * show. One table, so every screen and both platforms send a kind to the same
 * place (Logen, 10/20):
 *
 * - recipes → zap.cooking
 * - live streams → zap.stream
 * - long-form articles: none (no outside reader is linked)
 * - people, and the WoT trust card → Brainstorm, so trust can be checked
 *   off the device
 */
object NostrWebLinks {
    /** A place to open, and the menu words for it. */
    data class WebLink(val label: String, val url: String)

    private const val ARTICLE_KIND = VaultNoteScope.ARTICLE_KIND

    /**
     * Where an addressable post opens on the web, or null for a kind no site
     * here shows, or an event with no `d` tag to address it by.
     */
    fun forEvent(kind: Int, authorPubkey: String, tags: List<List<String>>): WebLink? {
        if (kind != ARTICLE_KIND && kind != LiveStream.KIND) return null
        val d = tags.firstOrNull { it.size >= 2 && it[0] == "d" }?.get(1) ?: return null
        val naddr = HavenBridge.encodeNaddr(d, authorPubkey, kind) ?: return null
        return when {
            kind == LiveStream.KIND -> WebLink("Open in zap.stream", "https://zap.stream/$naddr")
            VaultNoteScope.isRecipe(tags) -> WebLink("Open in zap.cooking", "https://zap.cooking/recipe/$naddr")
            else -> null
        }
    }

    /** A live stream, by the address its chat and naddr are built from. */
    fun forStream(stream: LiveStream): WebLink? =
        HavenBridge.encodeNaddr(stream.identifier, stream.authorPubkey, LiveStream.KIND)
            ?.let { WebLink("Open in zap.stream", "https://zap.stream/$it") }

    /** A person on Brainstorm, whose /p/ page takes an nprofile. */
    fun forProfile(pubkey: String): WebLink? =
        HavenBridge.encodeNprofile(pubkey)
            ?.let { WebLink("Open in Brainstorm", "https://brainstorm.world/p/$it") }

    /**
     * Opens [url] where a link tap goes: the in-app browser (a `.fips` site
     * always, a web page while Open Links in Nostr Vault is on), else the
     * system browser.
     */
    fun open(context: Context, url: String) {
        if (!com.nostrvault.ui.screens.browser.InAppBrowser.open(context, url)) openInSystemBrowser(context, url)
    }

    /**
     * Opens [url] in the phone's default browser. The selector asks for an app that opens any web page, so an app
     * that claims only some hosts (this one, another Nostr app) doesn't catch the link, and no list of apps shows
     * while there is a default browser. Never a `.fips` address: there it would resolve the npub through DNS.
     */
    fun openInSystemBrowser(context: Context, url: String) {
        if (com.nostrvault.fips.FipsUrl.isFipsHost(com.nostrvault.fips.FipsUrl.hostOf(url))) return
        val browser = Intent(Intent.ACTION_VIEW, Uri.parse(url)).addCategory(Intent.CATEGORY_BROWSABLE)
            .addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
            .apply { selector = Intent(Intent.ACTION_VIEW, Uri.fromParts("http", "", null)).addCategory(Intent.CATEGORY_BROWSABLE) }
        try { context.startActivity(browser) } catch (_: ActivityNotFoundException) { }
    }
}
