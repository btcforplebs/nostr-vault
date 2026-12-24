package com.nostrvault.ui.screens.browser

import android.content.Context
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import java.io.IOException

/**
 * The saved sites every browser on this device shows (main thread only). Only the app's own buttons reach it: the
 * browser's WebView has no interface into the app, so a page has no way to it (iOS/Mac: SavedSitesStore.swift).
 */
internal class SavedSitesStore(private val file: SavedSitesFile) {
    var sites by mutableStateOf<List<SavedSite>>(emptyList())
        private set
    /** The file is there but won't read. Nothing is saved until the reader starts a new list. */
    var unreadable by mutableStateOf(false)
        private set
    /** The last change didn't reach the disk, so the list is as it was. */
    var changeFailed by mutableStateOf(false)

    init { reload() }

    fun reload() {
        val read = file.load()
        sites = (read as? SavedSitesFile.Loaded.Sites)?.sites.orEmpty()
        unreadable = read is SavedSitesFile.Loaded.Unreadable
    }

    fun siteAt(address: String?): SavedSite? = sites.firstOrNull { it.address == address }

    /** Saves [address] (from [SavedSite.addressFor]), or renames the one already there. */
    fun save(address: String, name: String): Boolean {
        if (SavedSite.addressFor(address) != address) return false
        val named = nameFor(name, address)
        return change { sites ->
            if (sites.any { it.address == address }) sites.map { if (it.address == address) it.copy(name = named) else it }
            else sites + SavedSite(name = named, address = address)
        }
    }

    fun rename(site: SavedSite, name: String): Boolean =
        change { sites -> sites.map { if (it.id == site.id) it.copy(name = nameFor(name, it.address)) else it } }

    fun remove(site: SavedSite): Boolean = change { sites -> sites.filter { it.id != site.id } }

    /** One place up (-1) or down (1). */
    fun move(site: SavedSite, step: Int): Boolean = change { sites ->
        val at = sites.indexOfFirst { it.id == site.id }
        if (at < 0 || at + step !in sites.indices) sites
        else sites.toMutableList().apply { add(at + step, removeAt(at)) }
    }

    /** Keeps the file that won't read under another name and starts an empty list. */
    fun startNewList() {
        reload()
        if (!unreadable) return
        try {
            file.setAside()
            reload()
        } catch (_: IOException) {
            changeFailed = true
        }
    }

    private fun nameFor(text: String, address: String) = SavedSite.cleanName(text).ifEmpty { SavedSite.fallbackName(address) }

    /** Reads the file again first, so a file damaged since is never written over. */
    private fun change(edit: (List<SavedSite>) -> List<SavedSite>): Boolean {
        reload()
        if (unreadable) return false
        val next = edit(sites)
        if (next == sites) return true
        return try {
            file.save(next)
            sites = next
            true
        } catch (_: IOException) {
            changeFailed = true
            false
        }
    }

    companion object {
        private var shared: SavedSitesStore? = null

        fun of(context: Context): SavedSitesStore =
            shared ?: SavedSitesStore(SavedSitesFile.of(context.applicationContext)).also { shared = it }
    }
}
