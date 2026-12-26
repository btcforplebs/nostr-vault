// Vendored from Origami74/fips-android fa74eeb android/client (MIT, Copyright (c) 2026 Arjen).
// Swap for upstream's published client library once it has one; keep it unchanged until then.
package org.fips.client

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.os.Bundle
import android.os.IBinder
import android.os.ParcelFileDescriptor
import org.fips.IFipsNode
import org.json.JSONObject

/**
 * Use the FIPS node another app on this phone runs, instead of starting one.
 *
 * 1. [find] whether a node app is installed.
 * 2. Hold [PERMISSION] (a runtime permission: ask the user for it).
 * 3. [connect], then [Session.attach] off the main thread. You get a packet
 *    pipe and a [Grant]. Hand the pipe's fd to fips-host's
 *    `share::Client` (Rust) and run your sockets on it.
 * 4. [Session.request] carries `fips_host::share::Request` JSON (resolve,
 *    listen, status); [Session.close] lets go.
 *
 * Every [Session] call goes over Binder and may block: call it from a
 * background thread.
 */
class FipsNodeClient(private val context: Context) {

    /** What the node gave this app: the identity its sockets act as, the
     *  ports it dials from, and the ports it listens on. */
    data class Grant(
        val npub: String,
        val addr: String,
        val block: IntRange,
        val listen: List<Int>,
    ) {
        companion object {
            fun fromJson(json: String): Grant {
                val o = JSONObject(json)
                val block = o.getJSONArray("block")
                val listen = o.optJSONArray("listen")
                return Grant(
                    npub = o.getString("npub"),
                    addr = o.getString("addr"),
                    block = block.getInt(0)..block.getInt(1),
                    listen = List(listen?.length() ?: 0) { listen!!.getInt(it) },
                )
            }
        }
    }

    /** An attached app's end of the pipe, and its grant. Close the pipe when
     *  done (or hand its fd to native code with `detachFd`). */
    class Attachment(val pipe: ParcelFileDescriptor, val grant: Grant)

    /** A bound node service. */
    class Session internal constructor(
        private val context: Context,
        private val connection: ServiceConnection,
        private val node: IFipsNode,
        val packageName: String,
    ) {
        /** The protocol the node speaks. 1 for now. */
        fun protocolVersion(): Int = node.protocolVersion()

        /** Attach: a packet pipe and a grant. Throws with the node's reason
         *  when it refuses (sharing off, too many apps). */
        fun attach(): Attachment {
            val info = Bundle()
            val pipe = node.attach(info)
            val error = info.getString("error")
            if (pipe == null || error != null) {
                throw IllegalStateException(error ?: "the node refused to attach this app")
            }
            return Attachment(pipe, Grant.fromJson(info.getString("grant")!!))
        }

        /** A `fips_host::share::Request` as JSON; the `Response` as JSON. */
        fun request(json: String): String = node.request(json)

        fun resolve(npub: String): String = node.resolve(npub)

        fun listen(port: Int): String = node.listen(port)

        fun status(): String = node.status()

        /** Detach and unbind. The node frees this app's ports. */
        fun close() {
            runCatching { node.detach() }
            runCatching { context.unbindService(connection) }
        }
    }

    /** Called once the node service is bound, or could not be. */
    interface Listener {
        fun onConnected(session: Session)
        fun onFailed(reason: String)
        /** The node app went away (stopped, updated, uninstalled). The pipe
         *  is closed; [connect] again. */
        fun onDisconnected() {}
    }

    /** The package of an installed node app, or null. */
    fun find(): String? = context.packageManager
        .queryIntentServices(Intent(ACTION), 0)
        .firstOrNull()?.serviceInfo?.packageName

    /** Whether the user has let this app use a node. */
    fun hasPermission(): Boolean =
        context.checkSelfPermission(PERMISSION) == PackageManager.PERMISSION_GRANTED

    /** Bind the node service. The listener hears back on the main thread. */
    fun connect(listener: Listener) {
        val pkg = find() ?: return listener.onFailed("no FIPS node app is installed")
        if (!hasPermission()) return listener.onFailed("permission $PERMISSION not granted")
        val connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                listener.onConnected(Session(context, this, IFipsNode.Stub.asInterface(binder), pkg))
            }

            override fun onServiceDisconnected(name: ComponentName) = listener.onDisconnected()

            override fun onNullBinding(name: ComponentName) {
                listener.onFailed("the node app is not sharing its node (turned off there)")
                runCatching { context.unbindService(this) }
            }
        }
        val bound = runCatching {
            context.bindService(Intent(ACTION).setPackage(pkg), connection, Context.BIND_AUTO_CREATE)
        }.getOrDefault(false)
        if (!bound) listener.onFailed("could not bind $pkg")
    }

    companion object {
        const val ACTION = "org.fips.NODE"
        const val PERMISSION = "org.fips.permission.USE_NODE"
    }
}
