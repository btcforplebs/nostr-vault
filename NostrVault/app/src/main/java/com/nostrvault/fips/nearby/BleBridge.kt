package com.nostrvault.fips.nearby

import com.nostrvault.fips.FipsBridge

/**
 * JNI to the engine's BLE radio bridge (fips-v2-android/src/ble_radio.rs). [BleRadioJni] is installed as the radio;
 * its reader and writer threads push and pull bytes here. Every call is a no-op without the mesh library.
 */
object BleBridge {
    private val loaded: Boolean get() = FipsBridge.isAvailable

    /** Whether the next engine start carries a BLE transport. Called by FipsBridge.start. */
    fun setWanted(on: Boolean) { if (loaded) nativeSetWanted(on) }

    /** Install the app's radio, or remove it (null). Survives engine restarts. */
    fun install(radio: BleRadioJni?) { if (loaded) nativeInstall(radio) }

    fun inbound(mac: String, sendMtu: Int, recvMtu: Int): Long = if (loaded) nativeInbound(mac, sendMtu, recvMtu) else 0
    fun connectResult(id: Long, ok: Boolean, mac: String, sendMtu: Int, recvMtu: Int): Long =
        if (loaded) nativeConnectResult(id, ok, mac, sendMtu, recvMtu) else 0
    fun scan(mac: String, psm: Int, rssi: Int) { if (loaded) nativeScan(mac, psm, rssi) }
    fun recv(ch: Long, data: ByteArray, len: Int): Boolean = loaded && nativeRecv(ch, data, len)
    fun nextSend(ch: Long, timeoutMs: Int): ByteArray? = if (loaded) nativeNextSend(ch, timeoutMs) else null
    fun channelOpen(ch: Long): Boolean = loaded && nativeChannelOpen(ch)
    fun channelClosed(ch: Long) { if (loaded) nativeChannelClosed(ch) }

    @JvmStatic private external fun nativeSetWanted(on: Boolean)
    @JvmStatic private external fun nativeInstall(radio: BleRadioJni?)
    @JvmStatic private external fun nativeInbound(mac: String, sendMtu: Int, recvMtu: Int): Long
    @JvmStatic private external fun nativeConnectResult(id: Long, ok: Boolean, mac: String, sendMtu: Int, recvMtu: Int): Long
    @JvmStatic private external fun nativeScan(mac: String, psm: Int, rssi: Int)
    @JvmStatic private external fun nativeRecv(ch: Long, data: ByteArray, len: Int): Boolean
    @JvmStatic private external fun nativeNextSend(ch: Long, timeoutMs: Int): ByteArray?
    @JvmStatic private external fun nativeChannelOpen(ch: Long): Boolean
    @JvmStatic private external fun nativeChannelClosed(ch: Long)
}
