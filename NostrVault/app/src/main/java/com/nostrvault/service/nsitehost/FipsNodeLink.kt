package com.nostrvault.service.nsitehost

import android.content.Context
import android.util.Log
import com.nostrvault.fips.FipsNodePipe
import com.nostrvault.fips.MeshPortRoute
import java.net.InetAddress
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.async
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import kotlinx.serialization.json.Json
import kotlinx.serialization.json.JsonObject
import kotlinx.serialization.json.JsonPrimitive
import kotlinx.serialization.json.contentOrNull
import org.fips.client.FipsNodeClient

/**
 * [NsiteNode] over the FIPS Node app's own service (`org.fips.IFipsNode`): attach gives its npub, its mesh address
 * and a packet socket, `listen` opens a port there. Nostr Vault tells it a port number and nothing else: no account,
 * no key, no site name, and it never picks or adds a peer.
 */
class FipsNodeLink internal constructor(
    private val client: FipsNodeClient,
    private val scope: CoroutineScope,
    private val askMs: Long = ASK_MS,
) : NsiteNode {
    constructor(context: Context, scope: CoroutineScope) : this(FipsNodeClient(context.applicationContext), scope)

    private class Link(val session: FipsNodeClient.Session, val pipe: Long, val npub: String, val address: String, val run: Long)

    /** Calls into FIPS Node run on these few threads: hung ones must not use up those the whole app shares. */
    private val calls = Dispatchers.IO.limitedParallelism(4)
    private val lock = Mutex()
    @Volatile private var link: Link? = null
    private var runs = 0L

    /** FIPS Node went away (stopped, updated, removed). */
    @Volatile var onLost: () -> Unit = {}

    override fun missing(): NsiteNode.Why? = when {
        !FipsNodePipe.isAvailable -> NsiteNode.Why.NO_LIBRARY
        client.find() == null -> NsiteNode.Why.NOT_INSTALLED
        client.find() != FIPS_NODE -> NsiteNode.Why.NOT_FIPS_NODE
        !client.hasPermission() -> NsiteNode.Why.NEEDS_OK
        else -> null
    }

    override suspend fun find(): NsiteNode.Found = lock.withLock {
        missing()?.let { drop(); return NsiteNode.Found.Missing(it) }
        val now = link?.takeIf { FipsNodePipe.isOpen(it.pipe) } ?: run {
            drop()
            when (val made = connect()) {
                is Made.Up -> made.link.also { link = it }
                is Made.No -> return NsiteNode.Found.Missing(made.why)
            }
        }
        // The node's first look at itself comes a moment after it starts, and one missed answer takes no site down.
        repeat(STATUS_TRIES) { i ->
            if (i > 0) delay(STATUS_AGAIN_MS)
            if (isRunning(ask { now.session.status() })) return NsiteNode.Found.Up(now.npub, now.address, now.run)
        }
        NsiteNode.Found.Missing(NsiteNode.Why.NOT_RUNNING)
    }

    override suspend fun listen(port: Int): NsiteNode.Listen {
        val session = link?.session ?: return NsiteNode.Listen.None
        return listenReply(ask { session.listen(port) }, port)
    }

    override suspend fun unlisten(port: Int) {
        val session = link?.session ?: return
        ask { session.request("""{"op":"unlisten","port":$port}""") }
    }

    override suspend fun serve(port: Int, localPort: Int): Boolean {
        val pipe = link?.pipe ?: return false
        return onPipe { FipsNodePipe.serve(pipe, port, localPort) } ?: false
    }

    override suspend fun unserve(port: Int) {
        val pipe = link?.pipe ?: return
        onPipe { FipsNodePipe.unserve(pipe, port) }
    }

    override suspend fun close() = lock.withLock { drop() }

    private suspend fun drop() {
        val old = link ?: return
        link = null
        onPipe { FipsNodePipe.close(old.pipe) }
        withTimeoutOrNull(askMs) { letGo(old.session).join() }
    }

    private sealed interface Made {
        class Up(val link: Link) : Made
        class No(val why: NsiteNode.Why) : Made
    }

    private suspend fun connect(): Made {
        val session = when (val bound = bind()) {
            is Bound.Yes -> bound.session
            Bound.NotShared -> return Made.No(NsiteNode.Why.NOT_SHARED)
            Bound.No -> return Made.No(NsiteNode.Why.NO_ANSWER)
        }
        // Another app installed since missing() looked: its npub and link are not this phone's node's.
        if (session.packageName != FIPS_NODE) {
            letGo(session)
            return Made.No(NsiteNode.Why.NOT_FIPS_NODE)
        }
        var refused = false
        val gaveUp = AtomicBoolean()
        val made = ask {
            try {
                val attached = session.attach()
                val grant = attached.grant
                if (!isOwnAddress(grant.npub, grant.addr)) {
                    attached.pipe.close()
                    return@ask null
                }
                val pipe = FipsNodePipe.open(attached.pipe.detachFd(), grant.addr)
                when {
                    pipe == 0L -> null
                    // Answered after we stopped waiting: nobody would ever close it.
                    gaveUp.get() -> { FipsNodePipe.close(pipe); null }
                    else -> Link(session, pipe, grant.npub, grant.addr, ++runs)
                }
            } catch (e: Exception) {
                Log.w(TAG, "FIPS Node didn't attach us: ${e.message}")
                refused = refusedToShare(e)
                null
            }
        }
        if (made != null) return Made.Up(made)
        gaveUp.set(true)
        letGo(session)
        return Made.No(if (refused) NsiteNode.Why.NOT_SHARED else NsiteNode.Why.NO_ANSWER)
    }

    private sealed interface Bound {
        class Yes(val session: FipsNodeClient.Session) : Bound
        data object NotShared : Bound
        data object No : Bound
    }

    private suspend fun bind(): Bound = withTimeoutOrNull(BIND_MS) {
        suspendCancellableCoroutine { waiting ->
            client.connect(object : FipsNodeClient.Listener {
                private var bound = false

                override fun onConnected(session: FipsNodeClient.Session) {
                    when {
                        waiting.isActive -> { bound = true; waiting.resume(Bound.Yes(session)) }
                        // Too late, or FIPS Node came back on its own: the next look connects anew.
                        else -> { letGo(session); if (bound) onLost() }
                    }
                }

                override fun onFailed(reason: String) {
                    Log.i(TAG, "no FIPS Node: $reason")
                    if (waiting.isActive) waiting.resume(if ("not sharing" in reason) Bound.NotShared else Bound.No)
                }

                override fun onDisconnected() = onLost()
            })
        }
    } ?: Bound.No

    /** Never given up: a session not closed would stay bound for as long as the app runs. */
    private fun letGo(session: FipsNodeClient.Session): Job = scope.launch(calls) { runCatching { session.close() } }

    /** A call to our own library, which never waits for FIPS Node: a port must shut also while that hangs. */
    private suspend fun <T> onPipe(call: () -> T): T? = withContext(Dispatchers.IO) { runCatching(call).getOrNull() }

    /** A call into another app may hang; it then goes on alone, or never starts, and this returns null. */
    private suspend fun <T> ask(call: () -> T): T? {
        val answer = scope.async(calls) { runCatching(call).onFailure { Log.w(TAG, "FIPS Node: ${it.message}") }.getOrNull() }
        return withTimeoutOrNull(askMs) { answer.await() } ?: null.also { answer.cancel() }
    }

    companion object {
        private const val TAG = "FipsNodeLink"
        /** The app itself. Any app can answer `org.fips.NODE`, but none can have this name while FIPS Node is installed. */
        internal const val FIPS_NODE = "org.fips.node"
        private const val BIND_MS = 10_000L
        private const val ASK_MS = 5_000L
        private const val STATUS_TRIES = 3
        private const val STATUS_AGAIN_MS = 1_500L

        /** The address must be the one the npub gives: a site would be served on one and linked by the other. */
        internal fun isOwnAddress(npub: String, address: String): Boolean =
            ':' in address && MeshPortRoute.fipsAddress(npub)?.let { it == runCatching { InetAddress.getByName(address) }.getOrNull() } == true

        /** A node that runs has read its own peers at least once; one that is off has nothing to say. */
        internal fun isRunning(status: String?): Boolean {
            val o = parse(status) ?: return false
            return o.text("ok") == "status" && o.text("read_ms_ago") != null
        }

        internal fun listenReply(reply: String?, port: Int): NsiteNode.Listen {
            val o = parse(reply) ?: return NsiteNode.Listen.None
            val error = o.text("error")
            return when {
                error != null -> NsiteNode.Listen.Refused(listOfNotNull(error, o.text("message")?.ifEmpty { null }).joinToString(": "))
                o.text("ok") == "listening" && o.text("port") == "$port" -> NsiteNode.Listen.Ok
                else -> NsiteNode.Listen.None
            }
        }

        private fun parse(reply: String?): JsonObject? =
            reply?.let { runCatching { Json.parseToJsonElement(it) as? JsonObject }.getOrNull() }

        private fun JsonObject.text(key: String): String? = (this[key] as? JsonPrimitive)?.contentOrNull

        internal fun refusedToShare(e: Exception): Boolean = e is SecurityException || "turned off" in e.message.orEmpty()
    }
}
