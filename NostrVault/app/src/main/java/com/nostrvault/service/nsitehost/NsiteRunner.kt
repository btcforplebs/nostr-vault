package com.nostrvault.service.nsitehost

import java.io.File
import java.io.IOException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.flow.update
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext

/**
 * The sites on the mesh now: one [NsiteServer] per site and the site's own port at the node. [NsiteHost] says which
 * sites should be up; nothing here signs, publishes or saves. One change at a time, in the order asked, so a stop
 * can't land after the next start. Apple twin: `NsiteRunner` (NsiteServer.swift).
 */
class NsiteRunner(private val node: NsiteNode, private val blob: (String) -> File?) {
    sealed interface State {
        data object Starting : State
        data class Hosting(val link: String) : State
        /** Not up, tried again at the next look. */
        data class Down(val why: String) : State
    }

    private class Running(val server: NsiteServer, val port: Int, val run: Long)

    private val _states = MutableStateFlow<Map<String, State>>(emptyMap())
    val states: StateFlow<Map<String, State>> = _states.asStateFlow()
    private val running = HashMap<String, Running>() // guarded by lock
    private val lock = Mutex()

    /**
     * Makes [wanted] the sites that are up: stops the others and starts what is missing or was on an earlier connection
     * to the node. [wanted] is asked again before each start, so a site switched off meanwhile never comes up.
     */
    suspend fun serve(up: NsiteNode.Found.Up, wanted: () -> List<NsiteSite>) = lock.withLock {
        val keys = wanted().map { it.key }
        for (key in (running.keys + _states.value.keys).filter { it !in keys }) down(key)
        for (key in keys) {
            val site = wanted().firstOrNull { it.key == key } ?: continue
            if (running[key]?.run != up.run) start(site, up)
        }
    }

    /** The new version, if the site is up. */
    suspend fun swap(key: String, paths: Map<String, String>) = lock.withLock { running[key]?.server?.swap(paths) }

    /** [stillWanted] is asked when its turn comes: a site switched off and on again stays up. */
    suspend fun stopUnless(key: String, stillWanted: () -> Boolean) = lock.withLock { if (!stillWanted()) down(key) }

    /** Everything down, with the reason to show on each of [keys]. */
    suspend fun stopAll(keys: () -> List<String>, why: String) = lock.withLock {
        running.keys.toList().forEach { shut(it) }
        _states.value = keys().associateWith { State.Down(why) }
    }

    private suspend fun down(key: String) {
        shut(key)
        _states.update { it - key }
    }

    private suspend fun shut(key: String) {
        val r = running.remove(key) ?: return
        node.unserve(r.port)
        node.unlisten(r.port)
        r.server.stop()
    }

    private suspend fun start(site: NsiteSite, up: NsiteNode.Found.Up) {
        shut(site.key)
        val link = NsiteHostLogic.link(up.npub, site.port) ?: return fail(site.key, "FIPS Node didn't give its address.")
        // A site that is down keeps its reason on screen until it is up.
        if (_states.value[site.key] !is State.Down) _states.update { it + (site.key to State.Starting) }
        val server = try {
            NsiteServer(site.version.paths, blob = blob)
        } catch (_: IOException) {
            return fail(site.key, "Couldn't start serving this site.")
        }
        // Up from here on, so whatever ends this shuts all of it.
        running[site.key] = Running(server, site.port, up.run)
        val why = try {
            when (val reply = node.listen(site.port)) {
                NsiteNode.Listen.Ok -> if (node.serve(site.port, server.port)) null else "Couldn't serve on the mesh address."
                is NsiteNode.Listen.Refused -> "FIPS Node refused port ${site.port} (${reply.why})."
                NsiteNode.Listen.None -> NsiteNode.Why.NO_ANSWER.line
            }
        } catch (e: Throwable) {
            withContext(NonCancellable) { shut(site.key) }
            throw e
        }
        if (why == null) _states.update { it + (site.key to State.Hosting(link)) } else {
            shut(site.key)
            fail(site.key, why)
        }
    }

    private fun fail(key: String, why: String) = _states.update { it + (key to State.Down(why)) }
}
