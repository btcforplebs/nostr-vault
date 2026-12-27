package com.nostrvault.service.nsitehost

import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.channels.Channel
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.launch
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Hosts the account's nsites from this phone, each at `http://<FIPS Node npub>.fips:<port>/`. iPhone twin:
 * `NsitePhoneHost.swift`.
 *
 * Nothing is picked or signed here: sites are published from the Mac, and their manifests (kind 15128 and 35128) and
 * files reach this phone's Vault like the rest of the account. This lists them, gives each its own port on this
 * phone, and serves the ones that are on. A newer version is served only once every one of its files is here; until
 * then the old one stays up. Nothing is published either: a link is only ever copied by hand.
 *
 * Unlike the iPhone's, sites stay up in the background: Nostr Vault runs as a foreground service, and so does FIPS
 * Node. They go down with the Vault.
 */
class NsiteHost(
    private val node: NsiteNode,
    private val vault: NsiteVault,
    private val file: NsiteBookFile,
    /** The active account, hex; empty when there is none. */
    private val account: () -> String,
    /** Whether this phone's Vault is on. */
    private val vaultOn: StateFlow<Boolean>,
    private val scope: CoroutineScope,
    /** Told at every look, so a hold on the processor can be short and renewed. */
    private val keepAwake: (Boolean) -> Unit = {},
    private val now: () -> Long = System::currentTimeMillis,
    /** Whether it answers yet: on comes first, while it is still starting. */
    private val vaultUp: StateFlow<Boolean> = vaultOn,
) {
    data class Coming(val here: Int, val total: Int)

    data class View(
        val book: NsiteBook = NsiteBook(),
        /** The sites switched on since the app started. */
        val wanted: Set<String> = emptySet(),
        /** How many of a site's files this phone holds. */
        val held: Map<String, Int> = emptyMap(),
        /** A newer version that isn't all here yet. */
        val coming: Map<String, Coming> = emptyMap(),
        /** The Vault was asked at least once, while it was up. */
        val loaded: Boolean = false,
        val problem: String? = null,
    ) {
        /** The active account's sites, and any other account's that are on. */
        fun shown(account: String): List<NsiteSite> = book.sites.filter { it.account == account || it.key in wanted }
    }

    private val _view = MutableStateFlow(View())
    val view: StateFlow<View> = _view.asStateFlow()
    private val runner = NsiteRunner(node, vault::blob)
    val states: StateFlow<Map<String, NsiteRunner.State>> = runner.states

    private val bookLock = Any()
    private val syncing = Mutex()
    @Volatile private var synced = 0L
    private val asks = Channel<Unit>(Channel.CONFLATED)
    private var opened = false

    /** Read at first use, not while Hilt builds the app. */
    private val unreadable: Boolean by lazy {
        try {
            val book = file.load()
            _view.update { it.copy(book = book) }
            scope.launch(Dispatchers.IO) { vault.prune(book.sites) }
            watch()
            false
        } catch (_: Exception) {
            _view.update { it.copy(problem = NsiteBookFile.UNREADABLE, loaded = true) }
            true
        }
    }

    /** What is missing on this phone, before anything is switched on. */
    fun missing(): NsiteNode.Why? = node.missing()

    /** Once per start of the app: the sites that were on, if the owner asked for that; else nothing. */
    fun appOpened() {
        scope.launch(Dispatchers.IO) {
            if (unreadable) return@launch
            synchronized(bookLock) {
                if (opened) return@launch
                opened = true
                val start = _view.value.book.toStart.map { it.key }
                _view.update { it.copy(wanted = (it.wanted + start).take(NsiteHostLogic.MAX_ON).toSet()) }
            }
            look()
        }
    }

    fun setStartWithApp(on: Boolean) {
        change { it.withStart(on, _view.value.wanted) }
    }

    fun setOn(key: String, on: Boolean) {
        if (unreadable) return
        synchronized(bookLock) {
            _view.update { it.copy(problem = null) }
            val v = _view.value
            if (v.book.site(key) == null) return
            if (on) {
                if (key !in v.wanted && v.wanted.size >= NsiteHostLogic.MAX_ON) {
                    _view.update { it.copy(problem = NsiteHostLogic.MAX_ON_LINE) }
                    return
                }
                if (!change { b -> b.edit(key) { it.copy(on = true) } }) return
                _view.update { it.copy(wanted = it.wanted + key) }
            } else {
                // Off counts even when it can't be saved.
                _view.update { it.copy(wanted = it.wanted - key) }
                change { b -> b.edit(key) { it.copy(on = false) } }
            }
        }
        // Not behind a look that waits for FIPS Node. Switched on again meanwhile: it stays up.
        if (!on) scope.launch { runner.stopUnless(key) { key in _view.value.wanted } }
        look()
    }

    // The list

    private fun change(edit: (NsiteBook) -> NsiteBook): Boolean {
        if (unreadable) return false
        synchronized(bookLock) {
            val was = _view.value.book
            val next = edit(was)
            if (next == was) return true
            try {
                file.save(next)
            } catch (_: Exception) {
                _view.update { it.copy(problem = NsiteBookFile.NOT_SAVED) }
                return false
            }
            _view.update { it.copy(book = next) }
            return true
        }
    }

    // From the phone's Vault

    fun load() = load(afterOther = false)

    private fun load(afterOther: Boolean) {
        scope.launch(Dispatchers.IO) {
            try {
                sync(afterOther)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                android.util.Log.w("NsiteHost", "couldn't ask the Vault: ${e.message}")
            }
        }
    }

    /**
     * Lists sites new to this phone (off, each with its own port), counts their files, moves to a newer version
     * once all of it is here, and drops the ones their account deleted. A Vault still starting isn't asked: [watch] does, [afterOther] any ask under way, when it
     * is up.
     */
    internal suspend fun sync(afterOther: Boolean = false) {
        if (unreadable || !vaultUp.value) return
        if (afterOther) syncing.lock() else if (!syncing.tryLock()) return
        try {
            val account = account()
            if (account.isEmpty()) return
            val found = vault.manifests(account)
            synced = now()
            for (m in found) {
                val key = NsiteBook.key(account, m.d)
                val name = m.title ?: m.d.ifEmpty { "My site" }
                val site = _view.value.book.site(key)
                if (site == null) change { it.add(account, m.d, name, m.version) } else take(m.version, name, site)
                count(key)
            }
            dropDeleted(account, found)
            // Another account's site that is still on: a deleted one must go down too.
            val others = _view.value.wanted.mapNotNull { _view.value.book.site(it)?.account }.toSet() - account
            for (other in others) dropDeleted(other, vault.manifests(other))
        } finally {
            syncing.unlock()
            // Gone down meanwhile: what it said doesn't count.
            if (vaultUp.value) _view.update { it.copy(loaded = true) }
        }
    }

    /** Takes [account]'s deleted sites down and off the list, unless the Vault still holds one ([found]: published again). */
    private suspend fun dropDeleted(account: String, found: List<NsiteHostLogic.Manifest>) {
        val still = found.mapTo(HashSet()) { NsiteBook.key(account, it.d) }
        val missing = _view.value.book.sites.filter { it.account == account && it.key !in still }
        if (missing.isEmpty()) return
        val deletions = vault.deletions(account, missing)
        val gone = missing.filter { NsiteHostLogic.isDeleted(it, deletions) }.map { it.key }
        if (gone.isEmpty()) return
        // Down first: it counts even when the list can't be saved.
        _view.update { it.copy(wanted = it.wanted - gone.toSet(), held = it.held - gone.toSet(), coming = it.coming - gone.toSet()) }
        for (key in gone) {
            runner.stopUnless(key) { key in _view.value.wanted }
            change { it.remove(key) }
        }
        vault.prune(_view.value.book.sites)
        look()
    }

    /** The gate on a newer version: every file here and hashing to its name, then saved and swapped in one step. */
    private suspend fun take(newest: NsiteVersion, name: String, site: NsiteSite) {
        val key = site.key
        if (!newest.isNewerThan(site.version)) {
            _view.update { it.copy(coming = it.coming - key) }
            return
        }
        val blobs = NsiteHostLogic.blobs(newest.paths)
        val here = blobs.filterTo(HashSet()) { vault.blob(it) != null }
        if (NsiteHostLogic.phoneVersion(site.version, newest, here) != newest) {
            _view.update { it.copy(coming = it.coming + (key to Coming(here.size, blobs.size))) }
            return
        }
        if (!change { b -> b.edit(key) { it.copy(version = newest, bytes = 0, name = name) } }) return
        runner.swap(key, newest.paths)
        _view.update { it.copy(coming = it.coming - key) }
    }

    private suspend fun count(key: String) {
        val version = _view.value.book.site(key)?.version ?: return
        val sizes = vault.held(NsiteHostLogic.blobs(version.paths))
        _view.update { it.copy(held = it.held + (key to sizes.size)) }
        change { b -> b.edit(key) { if (it.version == version) it.copy(bytes = sizes.values.sum()) else it } }
    }

    // Serving

    /** Brings what is up in line with what is on: at every switch, and every [LOOK_EVERY_MS] while a site is on. */
    fun look() {
        asks.trySend(Unit)
    }

    private fun watch() {
        scope.launch {
            vaultOn.collect { look() }
        }
        scope.launch {
            vaultUp.collect { up -> if (up) load(afterOther = true) }
        }
        scope.launch(Dispatchers.IO) {
            while (true) {
                if (_view.value.wanted.isEmpty()) asks.receive() else withTimeoutOrNull(LOOK_EVERY_MS) { asks.receive() }
                try {
                    lookOnce()
                } catch (e: CancellationException) {
                    throw e
                } catch (e: Exception) {
                    android.util.Log.w("NsiteHost", "look failed: ${e.message}")
                }
            }
        }
    }

    private suspend fun lookOnce() {
        val wanted = { _view.value.wanted }
        if (wanted().isEmpty()) {
            runner.stopAll({ emptyList() }, "")
            node.close()
        } else if (!vaultOn.value) {
            runner.stopAll({ wanted().toList() }, VAULT_OFF)
        } else {
            when (val found = node.find()) {
                is NsiteNode.Found.Up -> runner.serve(found) {
                    val v = _view.value
                    if (vaultOn.value) v.book.sites.filter { it.key in v.wanted } else emptyList()
                }
                is NsiteNode.Found.Missing -> runner.stopAll({ wanted().toList() }, found.why.line)
            }
        }
        keepAwake(states.value.values.any { it is NsiteRunner.State.Hosting })
        if (wanted().isNotEmpty() && vaultOn.value && now() - synced >= SYNC_EVERY_MS) load()
    }

    companion object {
        const val LOOK_EVERY_MS = 30_000L
        /** How often the Vault is asked for newer versions while a site is on. */
        const val SYNC_EVERY_MS = 180_000L
        const val VAULT_OFF = "Your Vault is off. The site comes back when it is on."
    }
}
