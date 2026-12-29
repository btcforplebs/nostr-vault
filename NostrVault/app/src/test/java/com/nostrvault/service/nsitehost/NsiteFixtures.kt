package com.nostrvault.service.nsitehost

import java.io.File
import java.net.InetAddress
import java.net.Socket
import org.junit.Assert.assertTrue

internal val ME = "1".repeat(64)
internal val OTHER = "2".repeat(64)

/** sha256 of "one" and "two". */
internal const val SHA_A = "7692c3ad3540bb803c020b3aee66cd8887123234ea0c6e7143c0add73ff431ed"
internal const val SHA_B = "3fc4ccfe745870e2c0d99f71f30ff0656c8dedd41cc1d7d3d376b0dbe685e2f3"

internal fun ver(id: String, at: Long = 1, paths: Map<String, String> = mapOf("/index.html" to SHA_A)) = NsiteVersion(id, at, paths)

internal fun key(d: String, account: String = ME) = NsiteBook.key(account, d)

internal fun book(vararg names: String): NsiteBook = names.fold(NsiteBook()) { b, d -> b.add(ME, d, d.ifEmpty { "My site" }, ver(d)) }

/** Everything the server on 127.0.0.1:[port] sends back; "" when it cuts the line. */
internal fun ask(port: Int, request: String = "GET / HTTP/1.1\r\nHost: x\r\n\r\n"): String = runCatching {
    Socket(InetAddress.getByName("127.0.0.1"), port).use {
        it.soTimeout = 5_000
        it.getOutputStream().write(request.toByteArray())
        it.getInputStream().readBytes().decodeToString()
    }
}.getOrDefault("")

internal fun body(reply: String) = reply.substringAfter("\r\n\r\n", "")

internal fun waitFor(what: String, ms: Long = 5_000, done: () -> Boolean) {
    val end = System.nanoTime() + ms * 1_000_000
    while (!done() && System.nanoTime() < end) Thread.sleep(5)
    assertTrue(what, done())
}

/** Stands in for FIPS Node: which ports are open, and the local server each one leads to. */
internal class FakeNode : NsiteNode {
    @Volatile var found: NsiteNode.Found = NsiteNode.Found.Up(NPUB, "fd00::1", 1)
    @Volatile var reply: (Int) -> NsiteNode.Listen = { NsiteNode.Listen.Ok }
    /** Runs inside a listen, before it answers. */
    @Volatile var during: suspend (Int) -> Unit = {}
    val open: MutableSet<Int> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    val routes = java.util.concurrent.ConcurrentHashMap<Int, Int>()
    val asked: MutableList<String> = java.util.Collections.synchronizedList(mutableListOf())
    @Volatile var closed = 0

    override fun missing(): NsiteNode.Why? = (found as? NsiteNode.Found.Missing)?.why
    override suspend fun find() = found
    override suspend fun listen(port: Int): NsiteNode.Listen {
        asked += "listen $port"
        during(port)
        return reply(port).also { if (it == NsiteNode.Listen.Ok) open += port }
    }
    override suspend fun unlisten(port: Int) { asked += "unlisten $port"; open -= port }
    override suspend fun serve(port: Int, localPort: Int): Boolean { routes[port] = localPort; return true }
    override suspend fun unserve(port: Int) { routes -= port }
    override suspend fun close() { closed++; open.clear(); routes.clear() }

    /** What a visitor on the mesh gets: nothing unless the port is open at the node and led to a server. */
    fun visit(port: Int): String? = routes[port]?.takeIf { port in open }?.let { body(ask(it)) }

    companion object {
        const val NPUB = "npub1testnode000"
    }
}

/** A Vault holding [files] by hash, and the account's manifests. */
internal class FakeVault(private val dir: File) : NsiteVault {
    @Volatile var sites: Map<String, List<NsiteHostLogic.Manifest>> = emptyMap()
    @Volatile var deleted: Map<String, List<NsiteHostLogic.Deletion>> = emptyMap()
    @Volatile var fails = false
    @Volatile var asks = 0

    fun put(sha: String, text: String) = File(dir, sha).writeText(text)
    override suspend fun manifests(account: String): List<NsiteHostLogic.Manifest> {
        asks++
        if (fails) throw java.io.IOException("the Vault went away")
        return NsiteHostLogic.newest(sites[account].orEmpty())
    }
    override suspend fun deletions(account: String, sites: List<NsiteSite>) = deleted[account].orEmpty()
    override fun blob(sha: String): File? = File(dir, sha).takeIf { it.isFile }
    override suspend fun held(blobs: List<String>) = blobs.mapNotNull { s -> blob(s)?.let { s to it.length() } }.toMap()
    override fun prune(sites: List<NsiteSite>) = Unit
}
