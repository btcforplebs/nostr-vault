package com.nostrvault.fips

import android.content.Context
import android.content.Intent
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
import org.fips.client.FipsNodeClient
import java.util.concurrent.atomic.AtomicBoolean
import kotlin.coroutines.resume

/**
 * Watches for the FIPS app (upstream `org.fips.node`) through its client API (`org.fips.client`, vendored): absent,
 * waiting for the USE_NODE permission, installed but idle, or running with its node npub and fd address. Detection
 * only: nothing routes through it yet (P5). Twin of Apple's `FipsNodeProbe.swift`.
 *
 * Upstream's `status` names no npub, and every request needs an attached app, so one answer binds the service,
 * attaches (the grant carries the node's npub and address), asks `status`, and detaches again. NV holds no pipe yet;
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

    /** One check: two answers about 5 s apart. A check under way covers any trigger that arrives during it. */
    fun check() {
        if (!started.get() || !checking.compareAndSet(false, true)) return
        scope.launch(Dispatchers.IO) {
            try {
                take(answer(context))
                delay(5_000)
                take(answer(context))
            } finally {
                checking.set(false)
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
        val client = FipsNodeClient(context)
        val pkg = client.find() ?: return FipsNodeState.Absent
        val pm = context.packageManager
        val servicePermission = pm.queryIntentServices(Intent(FipsNodeClient.ACTION).setPackage(pkg), 0)
            .firstOrNull()?.serviceInfo?.permission
        val owner = runCatching { pm.getPermissionInfo(FipsNodeProbeLogic.PERMISSION, 0).packageName }.getOrNull()
        if (!FipsNodeProbeLogic.trustedService(pkg, servicePermission, owner)) {
            Log.w(TAG, "$pkg offers org.fips.NODE but is not the app that guards it with USE_NODE; ignored")
            return FipsNodeState.Absent
        }
        if (!client.hasPermission()) return FipsNodeState.NeedsPermission
        val session = withTimeoutOrNull(BIND_TIMEOUT_MS) { bind(client) } ?: return FipsNodeState.InstalledIdle
        return withContext(Dispatchers.IO) {
            try {
                val attachment = runCatching { session.attach() }.getOrNull() ?: return@withContext FipsNodeState.InstalledIdle
                runCatching { attachment.pipe.close() }
                val status = runCatching { session.status() }.getOrNull()
                val grant = attachment.grant
                val grantJson = org.json.JSONObject().put("npub", grant.npub).put("addr", grant.addr).toString()
                FipsNodeProbeLogic.state(grantJson, HavenBridge.decodeNpub(grant.npub), status) ?: FipsNodeState.Absent
            } finally {
                session.close()
            }
        }
    }

    private suspend fun bind(client: FipsNodeClient): FipsNodeClient.Session? = withContext(Dispatchers.Main) {
        suspendCancellableCoroutine { cont ->
            client.connect(object : FipsNodeClient.Listener {
                override fun onConnected(session: FipsNodeClient.Session) {
                    if (cont.isActive) cont.resume(session) else session.close()
                }

                override fun onFailed(reason: String) {
                    Log.i(TAG, "FIPS node not usable: $reason")
                    if (cont.isActive) cont.resume(null)
                }
            })
        }
    }
}
