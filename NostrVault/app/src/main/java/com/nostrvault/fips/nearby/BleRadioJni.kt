package com.nostrvault.fips.nearby

import android.annotation.SuppressLint
import android.bluetooth.BluetoothAdapter
import android.bluetooth.BluetoothDevice
import android.bluetooth.BluetoothManager
import android.bluetooth.BluetoothServerSocket
import android.bluetooth.BluetoothSocket
import android.bluetooth.le.AdvertiseCallback
import android.bluetooth.le.AdvertiseData
import android.bluetooth.le.AdvertiseSettings
import android.bluetooth.le.ScanCallback
import android.bluetooth.le.ScanFilter
import android.bluetooth.le.ScanResult
import android.bluetooth.le.ScanSettings
import android.content.Context
import android.os.Build
import android.os.ParcelUuid
import android.util.Log
import androidx.annotation.Keep
import androidx.annotation.RequiresApi
import androidx.core.content.ContextCompat
import java.util.concurrent.ConcurrentHashMap

/**
 * The phone's Bluetooth as the engine's BLE radio (upstream FIPS `io_radio::BleRadio`). The engine calls the five
 * commands below from its own threads; each returns at once and outcomes go back through [BleBridge]. Each L2CAP
 * channel gets one reader and one writer thread. The advert is the FIPS service UUID plus the listener PSM as
 * service data on 0x9C90 (upstream `psm.rs`): no name, no key, no IP. The key exchange on a channel is the engine's,
 * with the mesh key only.
 */
@Keep // the engine calls the five commands by name over JNI
@RequiresApi(Build.VERSION_CODES.Q)
@SuppressLint("MissingPermission") // BleLane checks the permissions before installing this radio
class BleRadioJni(context: Context) {
    private val adapter: BluetoothAdapter? = ContextCompat.getSystemService(context, BluetoothManager::class.java)?.adapter
    @Volatile private var server: BluetoothServerSocket? = null
    @Volatile private var closed = false
    private val sockets = ConcurrentHashMap<Long, BluetoothSocket>()
    /**
     * Devices from scan results, so a dial uses the address type the advert had (random addresses). Least recently
     * seen goes first: phones change their BLE address about every 15 minutes, and adverts are unauthenticated.
     */
    private val seen = BleRules.Lru<String, BluetoothDevice>(BleRules.MAX_SEEN)
    private val lastReported = BleRules.Lru<String, Long>(BleRules.MAX_REPORTED)
    private var advertising: AdvertiseCallback? = null
    private var scanning: ScanCallback? = null

    // --- Commands from the engine (BleRadio) -------------------------------------------------------------

    /** Open the L2CAP listener and return the PSM Android gave it, or 0. */
    @Keep
    fun listen(): Int {
        if (closed) return 0
        server?.let { return it.psm }
        val s = runCatching { adapter?.listenUsingInsecureL2capChannel() }.onFailure { Log.w(TAG, "listen: ${it.message}") }.getOrNull() ?: return 0
        server = s
        thread("ble-accept") {
            while (!closed) {
                val sock = runCatching { s.accept() }.getOrNull() ?: break
                val ch = BleBridge.inbound(sock.remoteDevice.address, mtu(sock.maxTransmitPacketSize), mtu(sock.maxReceivePacketSize))
                if (ch == 0L) runCatching { sock.close() } else pump(ch, sock)
            }
        }
        return s.psm
    }

    @Keep
    fun connect(connectId: Long, mac: String, psm: Int) {
        thread("ble-dial") {
            val device = seen[mac] ?: runCatching { adapter?.getRemoteDevice(mac) }.getOrNull()
            val sock = device?.let { d ->
                runCatching { d.createInsecureL2capChannel(psm).also { it.connect() } }
                    .onFailure { Log.i(TAG, "dial failed: ${it.message}") }.getOrNull()
            }
            if (sock == null || closed) {
                runCatching { sock?.close() }
                BleBridge.connectResult(connectId, false, mac, 0, 0)
                return@thread
            }
            val ch = BleBridge.connectResult(connectId, true, mac, mtu(sock.maxTransmitPacketSize), mtu(sock.maxReceivePacketSize))
            if (ch == 0L) runCatching { sock.close() } else pump(ch, sock)
        }
    }

    @Keep
    @Synchronized
    fun startAdvertising(psm: Int) {
        if (closed) return
        stopAdvertising()
        val adv = adapter?.bluetoothLeAdvertiser ?: return
        val settings = AdvertiseSettings.Builder()
            .setAdvertiseMode(AdvertiseSettings.ADVERTISE_MODE_BALANCED)
            .setTxPowerLevel(AdvertiseSettings.ADVERTISE_TX_POWER_MEDIUM)
            .setConnectable(true)
            .build()
        val data = AdvertiseData.Builder()
            .setIncludeDeviceName(false)
            .setIncludeTxPowerLevel(false)
            .addServiceUuid(SERVICE_UUID)
            .addServiceData(PSM_DATA_UUID, BleRules.encodePsm(psm))
            .build()
        val cb = object : AdvertiseCallback() {
            override fun onStartFailure(errorCode: Int) { Log.w(TAG, "advertise failed: $errorCode") }
        }
        advertising = cb
        runCatching { adv.startAdvertising(settings, data, cb) }.onFailure { Log.w(TAG, "advertise: ${it.message}") }
    }

    @Keep
    @Synchronized
    fun stopAdvertising() {
        val cb = advertising ?: return
        advertising = null
        runCatching { adapter?.bluetoothLeAdvertiser?.stopAdvertising(cb) }
    }

    @Keep
    @Synchronized
    fun startScanning() {
        if (closed || scanning != null) return
        val scanner = adapter?.bluetoothLeScanner ?: return
        val cb = object : ScanCallback() {
            override fun onScanResult(callbackType: Int, result: ScanResult) = seen(result)
            override fun onBatchScanResults(results: MutableList<ScanResult>) = results.forEach { seen(it) }
            override fun onScanFailed(errorCode: Int) { Log.w(TAG, "scan failed: $errorCode") }
        }
        scanning = cb
        val filters = listOf(ScanFilter.Builder().setServiceUuid(SERVICE_UUID).build())
        val settings = ScanSettings.Builder().setScanMode(ScanSettings.SCAN_MODE_BALANCED).build()
        runCatching { scanner.startScan(filters, settings, cb) }.onFailure { Log.w(TAG, "scan: ${it.message}") }
    }

    @Keep
    @Synchronized
    fun stopScanning() {
        val cb = scanning ?: return
        scanning = null
        runCatching { adapter?.bluetoothLeScanner?.stopScan(cb) }
    }

    @Keep
    fun closeChannel(ch: Long) {
        // The engine closed it: the pump's end() will find no socket and stay quiet,
        // so tell the bridge here or its channel entry and queued packets stay behind.
        val sock = sockets.remove(ch) ?: return
        runCatching { sock.close() }
        BleBridge.channelClosed(ch)
    }

    // --- Inside ----------------------------------------------------------------------------------------------

    private fun seen(r: ScanResult) {
        if (closed) return
        val mac = r.device.address
        val now = System.currentTimeMillis()
        if (!BleRules.shouldReport(lastReported[mac], now)) return
        lastReported[mac] = now
        seen[mac] = r.device
        val psm = BleRules.decodePsm(r.scanRecord?.getServiceData(PSM_DATA_UUID))
        BleBridge.scan(mac, psm, r.rssi)
    }

    /** One reader and one writer per channel; whichever ends first closes the socket and tells the engine. */
    private fun pump(ch: Long, sock: BluetoothSocket) {
        sockets[ch] = sock
        val end = {
            if (sockets.remove(ch) != null) BleBridge.channelClosed(ch)
            runCatching { sock.close() }
        }
        thread("ble-rx-$ch") {
            val buf = ByteArray(maxOf(sock.maxReceivePacketSize, 2048))
            try {
                val input = sock.inputStream
                while (!closed) {
                    val n = input.read(buf)
                    if (n < 0 || !BleBridge.recv(ch, buf, n)) break
                }
            } catch (_: Exception) {
            } finally {
                end()
            }
        }
        thread("ble-tx-$ch") {
            try {
                val output = sock.outputStream
                while (!closed) {
                    val bytes = BleBridge.nextSend(ch, 1_000)
                    if (bytes != null) output.write(bytes) else if (!BleBridge.channelOpen(ch)) break
                }
            } catch (_: Exception) {
            } finally {
                end()
            }
        }
    }

    /** Everything off: called when the lane stops, after the radio is taken out of the engine. */
    fun shutdown() {
        closed = true
        stopAdvertising()
        stopScanning()
        runCatching { server?.close() }
        server = null
        sockets.values.forEach { runCatching { it.close() } }
        sockets.clear()
        seen.clear()
        lastReported.clear()
    }

    private fun mtu(v: Int): Int = if (v <= 0) 2048 else v

    private fun thread(name: String, body: () -> Unit) = Thread(body, name).apply { isDaemon = true; start() }

    private companion object {
        const val TAG = "NearbyBle"
        /** Upstream FIPS_SERVICE_UUID (transport/ble/io_linux.rs). */
        val SERVICE_UUID: ParcelUuid = ParcelUuid.fromString("9c90b790-2cc5-42c0-9f87-c9cc40648f4c")
        /** Upstream PSM_SERVICE_DATA_UUID16 0x9C90 as a full Bluetooth base UUID (psm.rs). */
        val PSM_DATA_UUID: ParcelUuid = ParcelUuid.fromString("00009c90-0000-1000-8000-00805f9b34fb")
    }
}

/** The BLE lane's pure rules, tested without radios. */
object BleRules {
    /** One report per device this often: Android repeats adverts many times a second. */
    const val REPORT_EVERY_MS = 3_000L
    /** Devices remembered for dialing; adverts are unauthenticated, so the map is capped. */
    const val MAX_SEEN = 64
    /** Report times kept; an evicted device is only reported again a little early. */
    const val MAX_REPORTED = 256

    /** A thread-safe map that drops its least recently used entry past [cap]. */
    class Lru<K, V>(private val cap: Int) {
        private val map = object : LinkedHashMap<K, V>(16, 0.75f, true) {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<K, V>?): Boolean = size > cap
        }

        @Synchronized operator fun get(key: K): V? = map[key]
        @Synchronized operator fun set(key: K, value: V) { map[key] = value }
        @Synchronized fun clear() = map.clear()
        val size: Int @Synchronized get() = map.size
        @Synchronized fun containsKey(key: K): Boolean = map.containsKey(key)
    }

    fun shouldReport(last: Long?, now: Long): Boolean = last == null || now - last >= REPORT_EVERY_MS

    /** Two bytes little-endian (upstream psm.rs encode_psm). */
    fun encodePsm(psm: Int): ByteArray = byteArrayOf((psm and 0xff).toByte(), ((psm shr 8) and 0xff).toByte())

    /** The PSM from service data, or 0 for none (a legacy advertiser). Trailing bytes are ignored. */
    fun decodePsm(data: ByteArray?): Int =
        if (data == null || data.size < 2) 0 else (data[0].toInt() and 0xff) or ((data[1].toInt() and 0xff) shl 8)
}
