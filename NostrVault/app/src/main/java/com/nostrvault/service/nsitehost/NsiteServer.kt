package com.nostrvault.service.nsitehost

import java.io.File
import java.io.IOException
import java.net.InetAddress
import java.net.InetSocketAddress
import java.net.ServerSocket
import java.net.Socket
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.RejectedExecutionException
import java.util.concurrent.ScheduledThreadPoolExecutor
import java.util.concurrent.SynchronousQueue
import java.util.concurrent.ThreadPoolExecutor
import java.util.concurrent.TimeUnit

/**
 * Serves one nsite on 127.0.0.1: each request goes through the manifest ([NsiteHostLogic.route]) to a file from
 * [blob]. FipsNodePipe brings the mesh's visitors here. One request per connection.
 *
 * Anyone on the mesh can reach a hosted site, so it is bounded as the iPhone's (`NsiteServer.swift`): at most
 * [Limits.connections] at once (the rest are closed at accept), a whole request head within [Limits.headMs], a
 * connection lives [Limits.lifetimeMs] at most, and files are sent in pieces, never read whole into memory.
 */
class NsiteServer(
    paths: Map<String, String>,
    private val limits: Limits = Limits(),
    /** A local file whose content hashes to the sha256 asked for, or null. Called on a visitor's own thread. */
    private val blob: (String) -> File?,
) {
    data class Limits(val connections: Int = 32, val headMs: Long = 10_000, val lifetimeMs: Long = 300_000)

    /** Read once per request, so each one sees one whole version. */
    @Volatile private var paths = paths
    @Volatile private var stopped = false
    private val open: MutableSet<Socket> = ConcurrentHashMap.newKeySet()
    private val clock = ScheduledThreadPoolExecutor(1, ::daemon).apply { removeOnCancelPolicy = true }
    private val workers = ThreadPoolExecutor(0, limits.connections, 10, TimeUnit.SECONDS, SynchronousQueue(), ::daemon)
    private val listener = ServerSocket().apply { bind(InetSocketAddress(InetAddress.getByAddress(byteArrayOf(127, 0, 0, 1)), 0), 64) }

    val port: Int = listener.localPort

    init {
        daemon { accept() }.start()
    }

    /** A new version of the site in one step, with the port open all along. */
    fun swap(next: Map<String, String>) {
        paths = next
    }

    /** Shuts the port and cuts every open connection, also one in the middle of a file. */
    fun stop() {
        stopped = true
        runCatching { listener.close() }
        open.forEach(::cut)
        clock.shutdownNow()
        workers.shutdown()
    }

    private fun daemon(work: Runnable) = Thread(work, "nsite-server").apply { isDaemon = true }

    private fun cut(socket: Socket) {
        runCatching { socket.close() }
    }

    private fun accept() {
        while (!stopped) {
            val socket = try {
                listener.accept()
            } catch (_: IOException) {
                if (stopped) return
                // Out of file descriptors, say: the port stays up for when there are some again.
                try { Thread.sleep(200) } catch (_: InterruptedException) { return }
                continue
            }
            open += socket
            try {
                workers.execute { handle(socket) }
            } catch (_: RejectedExecutionException) {
                open -= socket
                cut(socket)
            }
            // A stop that ran just before the socket was in the list.
            if (stopped) cut(socket)
        }
    }

    private fun handle(socket: Socket) {
        try {
            // A reader that stalls can't hold a place for ever, and neither can a request that never ends.
            val life = clock.schedule({ cut(socket) }, limits.lifetimeMs, TimeUnit.MILLISECONDS)
            val slowHead = clock.schedule({ cut(socket) }, limits.headMs, TimeUnit.MILLISECONDS)
            try {
                val head = readHead(socket) ?: return
                slowHead.cancel(false)
                answer(socket, NsiteHostLogic.route(head, paths))
            } finally {
                slowHead.cancel(false)
                life.cancel(false)
            }
        } catch (_: IOException) {
            // The visitor left, or was cut.
        } catch (_: RejectedExecutionException) {
            // Stopped meanwhile.
        } finally {
            open -= socket
            cut(socket)
        }
    }

    /** The request up to its blank line, or null when it is too long or ends early. */
    private fun readHead(socket: Socket): String? {
        val input = socket.getInputStream()
        val buf = ByteArray(MAX_HEAD)
        var size = 0
        while (size < buf.size) {
            val n = input.read(buf, size, buf.size - size)
            if (n < 0) return null
            val from = (size - 3).coerceAtLeast(0)
            size += n
            for (i in from..size - 4) {
                if (buf[i] == CR && buf[i + 1] == LF && buf[i + 2] == CR && buf[i + 3] == LF) return String(buf, 0, i, Charsets.UTF_8)
            }
        }
        return null
    }

    private fun answer(socket: Socket, route: NsiteHostLogic.Route) {
        val out = socket.getOutputStream()
        fun plain(status: Int, text: String, withBody: Boolean) {
            val body = text.toByteArray()
            out.write(NsiteHostLogic.head(status, "text/plain; charset=utf-8", body.size.toLong()))
            if (withBody) out.write(body)
        }
        when (route) {
            is NsiteHostLogic.Route.Plain -> plain(route.status, route.text, route.withBody)
            is NsiteHostLogic.Route.Blob -> {
                val file = try {
                    blob(route.sha256)?.inputStream()
                } catch (_: IOException) {
                    null
                } ?: return plain(502, "Blob not in the vault\n", route.withBody)
                file.use {
                    // The size of the file that is open, whatever happens to its name meanwhile.
                    out.write(NsiteHostLogic.head(route.status, route.contentType, it.channel.size()))
                    if (route.withBody) it.copyTo(out, CHUNK)
                }
            }
        }
        out.flush()
        socket.shutdownOutput()
        // Closing with something unread would reset the connection and lose the end of the reply.
        if (socket.getInputStream().available() > 0) socket.getInputStream().skip(MAX_HEAD.toLong())
    }

    private companion object {
        const val MAX_HEAD = 16 * 1024
        const val CHUNK = 64 * 1024
        const val CR = '\r'.code.toByte()
        const val LF = '\n'.code.toByte()
    }
}
