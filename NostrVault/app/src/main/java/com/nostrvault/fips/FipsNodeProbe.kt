package com.nostrvault.fips

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.content.pm.PackageManager
import android.content.pm.PermissionInfo
import android.os.Build
import android.os.IBinder
import android.util.Log
import androidx.lifecycle.DefaultLifecycleObserver
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.ProcessLifecycleOwner
import com.nostrvault.relay.HavenBridge
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull
import org.fips.IFipsNode
import org.fips.client.FipsNodeClient
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume

/**
 * Watches for the FIPS app (upstream `org.fips.node`) through its client API (`org.fips.client`, vendored): absent,
 * waiting for the USE_NODE permission, installed but idle, or running with its node npub and fd address. Detection
 * only: nothing routes through it yet (P5). Twin of Apple's `FipsNodeProbe.swift`.
 *
 * Upstream's `status` names no npub, and every request needs an attached app, so one answer binds the service,
 * attaches (the grant carries the node's npub and address), asks `status` with the pipe still open, and detaches. NV holds no pipe yet;
 * once it does (the attach() netstack, later in P5), the answer must come from that session instead, because a second
 * attach lets the first one go.
 *
 * Checked at start and on coming to the foreground; each check asks twice about 5 s apart and [state] only moves on
 * two matching answers ([FipsNodeSwitchGate]). [check] again after the permission prompt.
 */
object FipsNodeProbe {
    private const val TAG = "FipsNodeProbe"
    private const val BIND_TIMEOUT_MS = 5_000L

    private val _state = MutableStateFlow<FipsNodeState>(FipsNodeState.Absent)
    val state: StateFlow<FipsNodeState> = _state.asStateFlow()

    private val gate = FipsNodeSwitchGate()
    private val checking = AtomicBoolean(false)
    private val again = AtomicBoolean(false)
    private val started = AtomicBoolean(false)
    private lateinit var scope: CoroutineScope
    private lateinit var context: Context

    /** Call once, from [FipsMeshManager]. */
    fun start(scope: CoroutineScope, context: Context) {
        if (!started.compareAndSet(false, true)) return
        this.scope = scope
        this.context = context.applicationContext
        scope.launch(Dispatchers.Main) {
            ProcessLifecycleOwner.get().lifecycle.addObserver(object : DefaultLifecycleObserver {
                override fun onStart(owner: LifecycleOwner) = check()
            })
        }
        check()
    }

    /**
     * One check: two answers about 5 s apart. A trigger that arrives during a check (the Allow result, which fires no
     * onStart) runs one more check after it instead of being dropped.
     */
    fun check() {
        if (!started.get()) return
        again.set(true)
        if (!checking.compareAndSet(false, true)) return
        scope.launch(Dispatchers.IO) {
            try {
                while (again.getAndSet(false)) {
                    take(answer(context))
                    delay(5_000)
                    take(answer(context))
                }
            } finally {
                checking.set(false)
                // A trigger that landed after the loop's last test but before the line above would be lost: retry it.
                if (again.get()) check()
            }
        }
    }

    private fun take(answer: FipsNodeState) {
        synchronized(gate) {
            if (gate.offer(answer, System.currentTimeMillis())) _state.value = gate.current
        }
    }

    /** One answer. Blocks on Binder: call off the main thread. */
    suspend fun answer(context: Context): FipsNodeState {
        val pm = context.packageManager
        // Only upstream's package is asked, so a squatter that sorts first can't hide it (the vendored find() takes
        // the first match) or answer in its place.
        val pkg = FipsNodeProbeLogic.NODE_PACKAGE
        val service = pm.queryIntentServices(Intent(FipsNodeClient.ACTION).setPackage(pkg), 0).firstOrNull()?.serviceInfo
            ?: return FipsNodeState.Absent
        val permission = runCatching { pm.getPermissionInfo(FipsNodeProbeLogic.PERMISSION, 0) }.getOrNull()
        val protection = permission?.let {
            if (Build.VERSION.SDK_INT >= 28) it.protection else @Suppress("DEPRECATION") (it.protectionLevel and PermissionInfo.PROTECTION_MASK_BASE)
        }
        val signed = FipsNodeProbeLogic.certAccepted(FipsNodeProbeLogic.NODE_CERT_SHA256) { cert ->
            Build.VERSION.SDK_INT >= 28 && pm.hasSigningCertificate(pkg, cert, PackageManager.CERT_INPUT_SHA256)
        }
        if (!FipsNodeProbeLogic.trustedService(service.packageName, service.permission, permission?.packageName, protection) || !signed) {
            Log.w(TAG, "$pkg offers org.fips.NODE but fails the FIPS app checks; ignored")
            return FipsNodeState.Absent
        }
        if (!FipsNodeClient(context).hasPermission()) return FipsNodeState.NeedsPermission
        val session = withTimeoutOrNull(BIND_TIMEOUT_MS) { bind(context, pkg) } ?: return FipsNodeState.InstalledIdle
        return withContext(Dispatchers.IO) {
            try {
                val attachment = runCatching { session.attach() }.getOrNull() ?: return@withContext FipsNodeState.InstalledIdle
                // Ask status while the pipe is open: upstream releases a client the moment its pipe end hits EOF
                // (share/pipe.rs read_loop -> hub release), and status then answers "client is not attached".
                val status = try {
                    runCatching { session.status() }.getOrNull()
                } finally {
                    runCatching { attachment.pipe.close() }
                }
                val grant = attachment.grant
                val grantJson = org.json.JSONObject().put("npub", grant.npub).put("addr", grant.addr).toString()
                FipsNodeProbeLogic.state(grantJson, HavenBridge.decodeNpub(grant.npub), status) ?: FipsNodeState.Absent
            } finally {
                session.close()
            }
        }
    }

    /**
     * Binds [pkg]'s node service (not the vendored connect(), whose find() binds whichever package sorts first). A
     * timeout or cancel unbinds, so no BIND_AUTO_CREATE binding is left registered.
     */
    private suspend fun bind(context: Context, pkg: String): FipsNodeClient.Session? = withContext(Dispatchers.Main) {
        suspendCancellableCoroutine { cont ->
            val connection = object : ServiceConnection {
                override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                    val session = FipsNodeClient.Session(context, this, IFipsNode.Stub.asInterface(binder), pkg)
                    if (cont.isActive) cont.resume(session) else session.close()
                }

                override fun onServiceDisconnected(name: ComponentName) {}

                override fun onNullBinding(name: ComponentName) {
                    Log.i(TAG, "FIPS node not shared (turned off there)")
                    runCatching { context.unbindService(this) }
                    if (cont.isActive) cont.resume(null)
                }
            }
            val bound = runCatching {
                context.bindService(Intent(FipsNodeClient.ACTION).setPackage(pkg), connection, Context.BIND_AUTO_CREATE)
            }.getOrDefault(false)
            if (!bound) {
                runCatching { context.unbindService(connection) }
                cont.resume(null)
                return@suspendCancellableCoroutine
            }
            cont.invokeOnCancellation {
                // Main dispatcher, so unbind is safe from here; a late onServiceConnected sees !isActive and closes.
                runCatching { context.unbindService(connection) }
            }
        }
    }
}
