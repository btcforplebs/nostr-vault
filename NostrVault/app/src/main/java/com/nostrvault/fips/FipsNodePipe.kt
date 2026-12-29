package com.nostrvault.fips

import android.util.Log

/**
 * JNI bridge to libnvfipsnode.so (fips-node-client-android/): a TCP layer on the packet socket FIPS Node, the
 * separate app, hands over. It has no node, key or peers of its own; [FipsBridge] is the app's own mesh and is not
 * involved. A pipe is a number: a call on a closed one does nothing.
 */
object FipsNodePipe {
    /** False when this build has no libnvfipsnode.so for the phone's processor. */
    val isAvailable: Boolean = try {
        System.loadLibrary("nvfipsnode")
        true
    } catch (e: UnsatisfiedLinkError) {
        Log.w("FipsNodePipe", "hosting unavailable in this build: ${e.message}")
        false
    }

    /** Takes [fd] over. 0 when it can't be used. [address] is the node's own mesh address. */
    fun open(fd: Int, address: String): Long = nativeOpen(fd, address)

    /** Visitors of [port] on the mesh address reach 127.0.0.1:[localPort], and nothing else. */
    fun serve(pipe: Long, port: Int, localPort: Int): Boolean = nativeServe(pipe, port, localPort)

    /** Shuts [port] and cuts its visitors. */
    fun unserve(pipe: Long, port: Int) = nativeUnserve(pipe, port)

    /** False once FIPS Node let go of its end. */
    fun isOpen(pipe: Long): Boolean = nativeIsOpen(pipe)

    fun close(pipe: Long) = nativeClose(pipe)

    @JvmStatic private external fun nativeOpen(fd: Int, address: String): Long
    @JvmStatic private external fun nativeServe(pipe: Long, port: Int, localPort: Int): Boolean
    @JvmStatic private external fun nativeUnserve(pipe: Long, port: Int)
    @JvmStatic private external fun nativeIsOpen(pipe: Long): Boolean
    @JvmStatic private external fun nativeClose(pipe: Long)
}
