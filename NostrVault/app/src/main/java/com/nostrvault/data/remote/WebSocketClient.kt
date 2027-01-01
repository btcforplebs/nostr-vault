package com.nostrvault.data.remote

import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.relay.RelayBlocklist
import com.nostrvault.service.RelayAuthLink
import com.nostrvault.service.RelayAuthResponder
import com.nostrvault.service.RelayAuthState
import com.nostrvault.service.RelayStatusRecorder
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asSharedFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.withTimeoutOrNull
import okhttp3.OkHttpClient
import okhttp3.Request
import okhttp3.Response
import okhttp3.WebSocket
import okhttp3.WebSocketListener
import java.util.concurrent.TimeUnit

/**
 * Port of WebSocketClient.swift -- OkHttp WebSocket with auto-reconnect.
 *
 * Features:
 * - Our own idle watchdog instead of OkHttp pings (see [WATCHDOG_IDLE_MS])
 * - Exponential backoff reconnection (up to 10 attempts)
 * - Localhost trust for self-signed certs (local relay, LAN)
 * - SharedFlow for message delivery (replaces Combine PassthroughSubject)
 * - StateFlow for connection state
 */
class WebSocketClient(
    val url: String,
    private val scope: CoroutineScope,
    private val trustLocalhost: Boolean = false,
    /**
     * False for pooled lookup sockets: a failure there is final, and
     * [LookupSocketPool] decides when to dial the relay again.
     */
    private val autoReconnect: Boolean = true,
    /** Frames held for a slow collector before new ones are dropped. */
    private val messageBuffer: Int = 256,
    /**
     * Other features may borrow this socket while it is open ([lend]): the
     * feed's, which already holds one to each read relay.
     */
    private val lendable: Boolean = false,
    private val watchdogIdleMs: Long = WATCHDOG_IDLE_MS,
    private val watchdogReplyMs: Long = WATCHDOG_REPLY_MS,
    /**
     * Redial while the app is in the background: the DM live sockets. Other
     * clients to public relays park when they drop in the background and
     * redial when the app is back on screen ([parkedForBackground]).
     */
    private val keepUpInBackground: Boolean = false,
    /**
     * Answer the relay's NIP-42 AUTH on this socket ([RelayAuthResponder]):
     * the feed's, the post/lookup pool's, the live DM socket and the other
     * read sockets (threads, profiles, hashtags, reels, zaps...). The DM
     * read pass and the Vault sockets sign in on their own and leave this off.
     * While the socket signs in, a `CLOSED "auth-required:"` for a REQ it
     * will send again is held back from [messages], so a reader that ends
     * at CLOSED waits for the resend's answer; it is passed on if the
     * sign-in gives up ([heldClosed]).
     */
    answersAuth: Boolean = false,
    /**
     * A wallet (NWC) socket: it dials on [walletClient], so it never waits
     * behind the relay sockets' call limit, and a dial dropped before it
     * opened is cancelled without holding the wallet relay's host.
     */
    private val forWallet: Boolean = false,
) : RelayConnection {
    companion object {
        private const val TAG = "WebSocketClient"
        /** Longest the reader waits for a slow collector before dropping frames again. */
        private const val FRAME_WAIT_MS = 5_000L

        /** What relays see as the connecting app (okhttp's default is "okhttp/4.12.0"). */
        internal val RELAY_USER_AGENT = "NostrVault/${BuildConfig.VERSION_NAME} (Android)"

        /** Every live client, so a blocklist change reaches sockets already open. */
        private val live: MutableSet<WebSocketClient> =
            java.util.Collections.synchronizedSet(java.util.Collections.newSetFromMap(java.util.WeakHashMap()))

        /** Open lendable sockets, keyed by [LookupSocketPool.relayKey]. */
        private val lenders = java.util.concurrent.ConcurrentHashMap<String, WebSocketClient>()

        /**
         * An open socket to [url] another feature may ride (the feed's), or
         * null. The borrower sends its own REQs on it and never disconnects it.
         */
        fun lend(url: String): WebSocketClient? =
            lenders[LookupSocketPool.relayKey(url)]?.takeIf { it.connectionState.value == ConnectionState.CONNECTED }

        /**
         * Call after the Never connect list changes: drops sockets to relays
         * now blocked and reconnects clients that were refused and no longer are.
         */
        fun blocklistChanged() {
            val clients = synchronized(live) { live.toList() }
            clients.forEach { it.applyBlocklist() }
        }

        init {
            AppOnScreen.addListener { on -> if (on) resumeParked() }
        }

        /** Back on screen: every parked client dials again, from a fresh backoff. */
        internal fun resumeParked() {
            val clients = synchronized(live) { live.toList() }
            clients.forEach { it.resumeIfParked() }
        }
        private const val MAX_RECONNECT_ATTEMPTS = 10
        private const val INITIAL_BACKOFF_MS = 1000L
        private const val SLOW_RETRY_INTERVAL_MS = 120_000L // 2 minutes between slow retries
        /**
         * A connection counts as healthy, and the backoff starts over, only
         * once it has stayed up this long. Resetting on open made a relay that
         * accepts and then drops get redialled every second, forever.
         */
        internal const val STABLE_CONNECTION_MS = 60_000L

        /**
         * Liveness without OkHttp pings. OkHttp 4.12's ping timeout fails the
         * socket from its task thread and closes the okio streams while the
         * reader thread is still inside read(); okio buffers aren't thread-safe,
         * and the app died with NPE / "closed" / AIOOBE size=0 inside Buffer
         * (Moto, 4 crashes on 10-31). So pings are off, and a socket quiet for
         * this long gets a tiny REQ that every relay answers (EOSE or CLOSED).
         * 25 s, not 30: nostr-pub.wellorder.net closes a socket silent for 30 s,
         * so a 30 s probe lost that race and the DM socket redialled every
         * minute all night with the screen off.
         */
        internal const val WATCHDOG_IDLE_MS = 25_000L

        /** The shortest idle close seen on a default relay (wellorder). */
        internal const val SHORTEST_RELAY_IDLE_CLOSE_MS = 30_000L

        /**
         * No frame at all this long after the probe: the link is dead. The
         * watchdog calls [WebSocket.cancel], which only closes the raw socket,
         * so the reader fails on its own thread and nothing is closed under it.
         */
        internal const val WATCHDOG_REPLY_MS = 20_000L

        /** Subscription ids of watchdog probes; their replies never reach [messages]. */
        internal const val PROBE_PREFIX = "nv-wd-"

        /**
         * A REQ that matches nothing: the relay just sends EOSE. No "limit":
         * relay.btcforplebs.com and wellorder never answer a REQ with
         * "limit":0, so the watchdog dropped them 50 s after every open.
         */
        internal fun probe(subId: String): String =
            "[\"REQ\",\"$subId\",{\"ids\":[\"${"0".repeat(64)}\"]}]"

        /** Whether [text] is a relay's answer to a watchdog probe. */
        internal fun isProbeReply(text: String): Boolean =
            text.startsWith("[\"EOSE\",\"$PROBE_PREFIX") || text.startsWith("[\"CLOSED\",\"$PROBE_PREFIX")

        /** Whether a socket that opened at [openedAtMs] and closed at [nowMs] earns a fresh backoff. */
        internal fun stayedUp(openedAtMs: Long, nowMs: Long): Boolean =
            openedAtMs > 0 && nowMs - openedAtMs >= STABLE_CONNECTION_MS

        /** Hosts [sharedLocalhostClient]'s hostname verifier accepts. */
        fun isLocalOrLanHost(url: String): Boolean {
            val host = runCatching { java.net.URI(url).host }.getOrNull()?.lowercase() ?: return false
            if (host == "127.0.0.1" || host == "localhost") return true
            // IP literals only: "10.example.com" is a public name.
            return Regex("^(192\\.168|10\\.\\d{1,3})\\.\\d{1,3}\\.\\d{1,3}$").matches(host)
        }

        /**
         * Never deflate what we send. OkHttp 4.12's permessage-deflate writer
         * can throw on its own thread (okio DeflaterSink.flush, AIOOBE size=0
         * byteCount=8192, and "closed"), which nothing catches: the app died
         * six times on 10-31. Relays still compress to us; nostr messages we
         * send are small, so the cost is a few bytes.
         */
        internal const val NEVER_COMPRESS = Long.MAX_VALUE

        /**
         * A dial its caller drops after this long counts as a timeout ([RateLimitBackoff.unreachable]). On a slow
         * link (Moto, 12-11) callers gave up on dials before OkHttp's own 10 s timeout and the next caller dialled
         * the same host at once; only OkHttp's timeout held the host. Time waiting in [RelayDialGate] doesn't count.
         */
        internal const val ABANDONED_DIAL_HOLD_MS = 6_000L

        internal fun abandonedDialIsTimeout(dialStartedMs: Long, nowMs: Long): Boolean =
            dialStartedMs > 0 && nowMs - dialStartedMs >= ABANDONED_DIAL_HOLD_MS

        /**
         * Calls [sharedClient] runs at once. In OkHttp 4.12 an open websocket holds
         * one of these for its whole life, so OkHttp's default of 64 meant the 65th
         * socket (a wallet request, 01-01) sat queued and never dialled.
         */
        internal const val SHARED_MAX_REQUESTS = 256

        /** Shared OkHttpClient for all normal (non-localhost) connections. */
        val sharedClient: OkHttpClient by lazy {
            OkHttpClient.Builder()
                .dispatcher(okhttp3.Dispatcher().apply {
                    maxRequests = SHARED_MAX_REQUESTS
                    maxRequestsPerHost = SHARED_MAX_REQUESTS
                })
                .minWebSocketMessageToCompress(NEVER_COMPRESS)
                .pingInterval(0, TimeUnit.SECONDS) // see WATCHDOG_IDLE_MS
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(0, TimeUnit.SECONDS)
                .build()
        }

        /**
         * The wallet's (NWC) client: [sharedClient]'s settings and connection
         * pool with its own call limit, so relay sockets can't use up the wallet's.
         */
        val walletClient: OkHttpClient by lazy {
            sharedClient.newBuilder().dispatcher(okhttp3.Dispatcher()).build()
        }

        /** Running and queued calls on the relay and wallet clients, for a wallet timeout's warning. */
        fun callCounts(): String {
            val relays = sharedClient.dispatcher
            val wallet = walletClient.dispatcher
            return "relays running=${relays.runningCallsCount()} queued=${relays.queuedCallsCount()}, " +
                "wallet running=${wallet.runningCallsCount()} queued=${wallet.queuedCallsCount()}"
        }

        /**
         * Whether the caller is the main thread. A connect() from main hands
         * the dial to [Dispatchers.IO] (LAUNCH-4): the first client lookup
         * waits for the TLS warm-up, and that wait froze cold launches.
         * Tests tag their own "main" thread here.
         */
        @Volatile internal var onMainThread: () -> Boolean =
            { android.os.Looper.getMainLooper()?.isCurrentThread == true }

        /** The OkHttp client for a socket; [localOrLan] picks [sharedLocalhostClient]. Tests swap in a slow one. */
        @Volatile internal var clientFor: (localOrLan: Boolean) -> OkHttpClient =
            { localOrLan -> if (localOrLan) sharedLocalhostClient else sharedClient }

        /** Shared OkHttpClient for this device's relay and LAN relays; trust follows [LocalTls]. */
        val sharedLocalhostClient: OkHttpClient by lazy {
            LocalTls.localClientBuilder()
                .minWebSocketMessageToCompress(NEVER_COMPRESS)
                .pingInterval(0, TimeUnit.SECONDS) // see WATCHDOG_IDLE_MS
                .connectTimeout(10, TimeUnit.SECONDS)
                .readTimeout(0, TimeUnit.SECONDS)
                .build()
        }
    }

    enum class ConnectionState {
        DISCONNECTED, CONNECTING, CONNECTED, RECONNECTING
    }

    private val _messages = MutableSharedFlow<String>(extraBufferCapacity = messageBuffer)
    override val messages: SharedFlow<String> = _messages.asSharedFlow()

    /**
     * Frames lost because a collector fell [messageBuffer] behind. A lost
     * EVENT undercounts a feed slice and a lost EOSE leaves its page open
     * (#3465 L2), so the count is logged: the first drop, then every 100th.
     */
    private val droppedFrames = java.util.concurrent.atomic.AtomicLong()

    /** Set when a collector didn't catch up within [FRAME_WAIT_MS]; cleared when one frame fits again. */
    @Volatile private var collectorStalled = false

    /**
     * Hands [text] to the collectors. With [wait] (the socket's own reader
     * thread), a full buffer makes the reader wait for the slowest collector
     * instead of dropping the frame, so the relay is read only as fast as it
     * is handled (TCP holds the rest). On a 1,066-follow cold start the old
     * drop-when-full lost thousands of frames per relay, EOSEs included
     * (emulator, 2026-12-10). A collector stuck past [FRAME_WAIT_MS] gets the
     * old dropping until it catches up, so one stuck reader can't freeze the socket.
     */
    private fun emitFrame(text: String, wait: Boolean = false) {
        if (_messages.tryEmit(text)) {
            collectorStalled = false
            return
        }
        if (wait && !collectorStalled) {
            val sent = runBlocking { withTimeoutOrNull(FRAME_WAIT_MS) { _messages.emit(text) } } != null
            if (sent) return
            collectorStalled = true
            Log.w(TAG, "A collector on $url is ${FRAME_WAIT_MS / 1000}s behind: dropping frames until it catches up")
        }
        val n = droppedFrames.incrementAndGet()
        if (n == 1L || n % 100 == 0L) Log.w(TAG, "Dropped frames on $url: $n (buffer $messageBuffer)")
    }

    private val _connectionState = MutableStateFlow(ConnectionState.DISCONNECTED)
    override val connectionState: StateFlow<ConnectionState> = _connectionState.asStateFlow()

    /** Last WebSocket error message (for diagnostics). */
    @Volatile var lastError: String? = null
        private set

    /**
     * The last connect failed at the socket: no route, refused, TLS or an HTTP answer but 101 and 429, or the dial
     * was skipped for a hold such a failure started ([RateLimitBackoff.heldForFailure]). False for a connect that timed
     * out, a 429, a blocked relay and any other hold or skip: those relays may be up and hold the newest copy. The
     * follow list's count leaves a down relay out ([com.nostrvault.service.FollowListKnown], Tom/Tron PR 2611).
     */
    @Volatile var downAtConnect: Boolean = false
        private set

    private val socketLock = Any()
    private var webSocket: WebSocket? = null
    private var reconnectAttempts = 0
    @Volatile private var openedAtMs = 0L
    private var reconnectJob: Job? = null
    private var shouldReconnect = true
    @Volatile private var refusedByBlocklist = false
    @Volatile private var lastInboundMs = 0L

    /** Dropped in the background and not redialled; [resumeParked] dials it again. */
    @Volatile internal var parkedForBackground = false
        private set

    /** Counts opened sockets, so a borrower can tell its socket was replaced. */
    private val _generation = MutableStateFlow(0)
    override val generation: StateFlow<Int> = _generation.asStateFlow()
    private var watchdogJob: Job? = null
    private var probes = 0

    private val auth: RelayAuthLink? = if (answersAuth) RelayAuthResponder.link(url, ::send) else null

    /** CLOSED frames held back while this socket signs in, by sub id; see [answersAuth]. */
    private val heldClosed = LinkedHashMap<String, String>()

    init {
        auth?.onSettled = { resent ->
            val release = synchronized(heldClosed) { heldClosed.values.toList().also { heldClosed.clear() } }
            // Resent: the REQs' new answers come from the relay. Gave up: the readers get the refusal.
            if (!resent) release.forEach { emitFrame(it) }
        }
    }

    /** True when [text] is a CLOSED this socket holds back until its sign-in settles. */
    private fun holdsClosed(text: String): Boolean {
        val link = auth ?: return false
        if (!text.startsWith("[\"CLOSED\"")) return false
        val id = RelayAuthState.secondString(text) ?: return false
        return synchronized(heldClosed) {
            link.awaitsRetry(id).also { if (it) heldClosed[id] = text }
        }
    }

    /** What this client last told [RelayStatusRecorder]: a dial under way, a socket open. */
    private val statusDialing = java.util.concurrent.atomic.AtomicBoolean(false)
    private val statusOpen = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile private var dialStartedMs = 0L

    /** Tells the status book this client's dial or socket is gone; [why] null for our own close. */
    private fun reportGone(why: String?) {
        if (statusDialing.getAndSet(false)) RelayStatusRecorder.dialDropped(url)
        if (statusOpen.getAndSet(false)) RelayStatusRecorder.closed(url, why)
    }

    init {
        live.add(this)
    }

    private fun applyBlocklist() {
        val blocked = RelayBlocklist.isBlocked(url)
        if (blocked) {
            val open = synchronized(socketLock) { webSocket.also { webSocket = null } } ?: return
            reconnectJob?.cancel()
            refusedByBlocklist = true
            open.cancel()
            reportGone(null)
            _connectionState.value = ConnectionState.DISCONNECTED
        } else if (refusedByBlocklist && shouldReconnect) {
            refusedByBlocklist = false
            reconnectAttempts = 0
            dial()
        }
    }

    private val client: OkHttpClient
        // The trust-everything client only ever talks to this phone or the LAN,
        // even when a caller asked for it: the external-relay setting can point
        // a "local" socket at a public relay, which must get real TLS checks.
        get() {
            val local = trustLocalhost && isLocalOrLanHost(url)
            return if (forWallet && !local) walletClient else clientFor(local)
        }

    /** A dial handed off main and not run yet; later connect()s join it. */
    private val dialQueued = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * [doConnect] right here, or on [Dispatchers.IO] when called on main. The
     * state shows CONNECTING at once either way: callers watch for
     * DISCONNECTED right after connect() to learn the dial failed.
     */
    private fun dial() {
        if (!onMainThread()) {
            doConnect()
            return
        }
        if (!dialQueued.compareAndSet(false, true)) return
        synchronized(socketLock) {
            if (webSocket == null) {
                _connectionState.value =
                    if (reconnectAttempts > 0) ConnectionState.RECONNECTING else ConnectionState.CONNECTING
            }
        }
        scope.launch(Dispatchers.IO) {
            dialQueued.set(false)
            // disconnect() came first: it already set DISCONNECTED.
            if (shouldReconnect) doConnect()
        }.invokeOnCompletion { cause ->
            if (cause == null) return@invokeOnCompletion
            // The scope ended before the dial ran: nothing will move the state on.
            dialQueued.set(false)
            synchronized(socketLock) {
                if (webSocket == null) _connectionState.value = ConnectionState.DISCONNECTED
            }
        }
    }

    override fun connect() {
        shouldReconnect = true
        parkedForBackground = false
        // Already open or dialling: a second socket would orphan the first
        // (it used to overwrite [webSocket] and leave the old one running).
        if (synchronized(socketLock) { webSocket != null }) return
        reconnectJob?.cancel()
        reconnectAttempts = 0
        dial()
    }

    override fun disconnect() {
        shouldReconnect = false
        parkedForBackground = false
        refusedByBlocklist = false
        reconnectJob?.cancel()
        watchdogJob?.cancel()
        unlend()
        auth?.release()
        // Still dialling: the socket never opened (it may not even have left OkHttp's queue).
        val dialling = statusDialing.get()
        synchronized(socketLock) {
            val open = webSocket
            webSocket = null
            // A wallet dial that never opened is cancelled: a close() would stay queued and dial later.
            if (forWallet && dialling) open?.cancel() else open?.close(1000, "Client disconnect")
        }
        // The caller gave up on a dial that was still going: as slow as a timeout, so the host waits out the same hold.
        // Not a wallet's: its dial may never have started, and the next zap must not wait out a hold for it.
        if (!forWallet && dialling && abandonedDialIsTimeout(dialStartedMs, System.currentTimeMillis())) {
            RateLimitBackoff.unreachable(url, down = false)
        }
        reportGone(null)
        _connectionState.value = ConnectionState.DISCONNECTED
    }

    override fun send(message: String): Boolean {
        RelayTrafficLog.sent(url, message)
        val sent = synchronized(socketLock) { webSocket?.send(message) ?: false }
        if (sent) auth?.sent(message)
        return sent
    }

    override fun awaitsAuthRetry(id: String): Boolean = auth?.awaitsRetry(id) ?: false

    override fun forgetAuthRetry(id: String) { auth?.forget(id) }

    override val relayAuthAccepted: Boolean get() = auth?.isSignedIn ?: false

    /** Whether [ws] is still this client's socket; callbacks from an older one are ignored. */
    private fun isCurrent(ws: WebSocket): Boolean = synchronized(socketLock) { webSocket === ws }

    /** Drops [ws] if it is the current socket; false when it was an older one. */
    private fun release(ws: WebSocket): Boolean = synchronized(socketLock) {
        if (webSocket !== ws) return false
        webSocket = null
        unlend()
        true
    }

    private fun unlend() {
        if (lendable) lenders.remove(LookupSocketPool.relayKey(url), this)
    }

    private fun doConnect() {
        if (synchronized(socketLock) { webSocket != null }) return
        // Never connect: the owner blocked this relay. No retry; unblocking
        // reconnects it through [blocklistChanged].
        if (RelayBlocklist.isBlocked(url)) {
            if (BuildConfig.DEBUG) Log.d(TAG, "Blocked relay, not connecting: $url")
            refusedByBlocklist = true
            _connectionState.value = ConnectionState.DISCONNECTED
            return
        }
        // This host answered 429 or refused the upgrade lately: no dial until
        // its hold is over ([RateLimitBackoff]). A pooled socket just fails;
        // the pool cools down.
        val heldMs = RateLimitBackoff.remainingMs(url)
        if (heldMs > 0) {
            if (BuildConfig.DEBUG) Log.d(TAG, "Held host, waiting ${heldMs / 1000}s: $url")
            downAtConnect = RateLimitBackoff.heldForFailure(url)
            _connectionState.value = ConnectionState.DISCONNECTED
            reconnectJob?.cancel()
            if (shouldReconnect && autoReconnect) reconnectAfter(heldMs)
            return
        }

        val request = try {
            Request.Builder()
                .url(url)
                .header("User-Agent", RELAY_USER_AGENT)
                .build()
        } catch (e: IllegalArgumentException) {
            Log.w(TAG, "Invalid WebSocket URL, skipping connect: $url")
            _connectionState.value = ConnectionState.DISCONNECTED
            return
        }
        // Outside [socketLock]: the first lookup waits for the TLS warm-up,
        // and send() from main must not wait behind it.
        val http = client
        // Shows as dialling while it waits its turn: callers read DISCONNECTED right after connect() as a failed dial.
        synchronized(socketLock) {
            if (webSocket == null && shouldReconnect) {
                _connectionState.value =
                    if (reconnectAttempts > 0) ConnectionState.RECONNECTING else ConnectionState.CONNECTING
            }
        }
        RelayDialGate.enter(url) { ticket -> openSocket(http, request, ticket) }
    }

    /** Opens the socket once [RelayDialGate] lets it; [ticket] is released when it opens, fails or isn't needed. */
    private fun openSocket(http: OkHttpClient, request: Request, ticket: RelayDialGate.Ticket) {
        synchronized(socketLock) {
            if (webSocket != null || !shouldReconnect) {
                ticket.release()
                return
            }
            downAtConnect = false
            _connectionState.value = if (reconnectAttempts > 0) {
                ConnectionState.RECONNECTING
            } else {
                ConnectionState.CONNECTING
            }
            dialStartedMs = System.currentTimeMillis()
            RelayTrafficLog.dialled(url, redial = reconnectAttempts > 0)
            if (!statusDialing.getAndSet(true)) RelayStatusRecorder.dialing(url)
            // A fresh NIP-42 state per socket, from the dial: OkHttp queues
            // frames sent before the handshake, and they ride this socket.
            auth?.newSocket()
            synchronized(heldClosed) { heldClosed.clear() }
            // Callbacks take socketLock in isCurrent/release, so none can run
            // before this assignment lands.
            webSocket = http.newWebSocket(request, object : WebSocketListener() {
            @Volatile private var opened = false

            override fun onOpen(webSocket: WebSocket, response: Response) {
                ticket.release()
                if (!isCurrent(webSocket)) {
                    webSocket.cancel()
                    return
                }
                opened = true
                RateLimitBackoff.reached(url)
                if (BuildConfig.DEBUG) Log.d(TAG, "Connected to $url")
                _generation.value++
                _connectionState.value = ConnectionState.CONNECTED
                openedAtMs = System.currentTimeMillis()
                statusDialing.set(false)
                if (!statusOpen.getAndSet(true)) RelayStatusRecorder.opened(url, openedAtMs - dialStartedMs)
                if (lendable) lenders[LookupSocketPool.relayKey(url)] = this@WebSocketClient
                startWatchdog(webSocket)
            }

            override fun onMessage(webSocket: WebSocket, text: String) {
                if (!isCurrent(webSocket)) return
                lastInboundMs = System.currentTimeMillis()
                if (isProbeReply(text)) {
                    if (text.startsWith("[\"EOSE\"")) {
                        val subId = text.substringAfter(",\"").substringBefore('"')
                        webSocket.send("[\"CLOSE\",\"$subId\"]")
                    }
                    return
                }
                RelayStatusRecorder.frame(url, text)
                // Before the collectors: the pool asks [awaitsAuthRetry] when it reads this frame.
                auth?.receive(text)
                if (holdsClosed(text)) return
                emitFrame(text, wait = true)
            }

            override fun onClosing(webSocket: WebSocket, code: Int, reason: String) {
                if (BuildConfig.DEBUG) Log.d(TAG, "WebSocket closing: $code $reason")
                // Not the server's code: 1005 ("no status") and 1006 are
                // reserved, and echoing one makes OkHttp throw, turning a clean
                // close into a failure and a redial.
                webSocket.close(1000, null)
            }

            override fun onClosed(webSocket: WebSocket, code: Int, reason: String) {
                if (BuildConfig.DEBUG) Log.d(TAG, "WebSocket closed: $code $reason")
                ticket.release()
                if (!release(webSocket)) return
                reportGone(if (reason.isBlank()) "closed by the relay ($code)" else "closed by the relay: $reason")
                _connectionState.value = ConnectionState.DISCONNECTED
                scheduleReconnect()
            }

            override fun onFailure(webSocket: WebSocket, t: Throwable, response: Response?) {
                Log.w(TAG, "WebSocket failure ($url): ${t.message}")
                ticket.release()
                if (!release(webSocket)) return
                lastError = t.message
                val code = response?.code
                val why = when {
                    code == 429 -> "too many requests (429)"
                    code != null && code != 101 -> "refused the connection ($code)"
                    t is java.io.InterruptedIOException -> "timed out"
                    else -> t.message ?: t.javaClass.simpleName
                }
                if (statusDialing.getAndSet(false)) RelayStatusRecorder.failed(url, why)
                if (statusOpen.getAndSet(false)) RelayStatusRecorder.closed(url, why)
                // A timeout says nothing about the relay; a 429 means it is up.
                if (!opened && code != 429 && t !is java.io.InterruptedIOException) downAtConnect = true
                // Never reached the relay: every client to this host waits
                // out one shared, growing hold ([RateLimitBackoff.unreachable]).
                if (!opened && response == null) {
                    RateLimitBackoff.unreachable(url, down = t !is java.io.InterruptedIOException)
                }
                _connectionState.value = ConnectionState.DISCONNECTED
                // 429 = rate-limited by the relay; retrying soon makes it worse
                // (damus bans and lists the IP). Every socket to this host
                // holds off for an hour or more; see [RateLimitBackoff].
                if (code == 429) {
                    val holdMs = RateLimitBackoff.limited(url)
                    Log.w(TAG, "429 from $url, holding the host for ${holdMs / 60_000} min")
                    reconnectAttempts = MAX_RECONNECT_ATTEMPTS
                } else if (code != null && code != 101) {
                    // Refused the upgrade (5xx, 52x, 404, a 200 page): every
                    // client waits out the hold instead of dialling on its own.
                    val holdMs = RateLimitBackoff.refused(url)
                    if (holdMs > 0) Log.w(TAG, "$code from $url, holding the host for ${holdMs / 1000}s")
                }
                scheduleReconnect()
            }
            })
        }
    }

    /**
     * Reset the reconnect counter so the next disconnect retries from attempt 1.
     * Call this after the app returns to the foreground or after a relay restart
     * to give connections a fresh set of retries.
     */
    fun resetReconnect() {
        reconnectAttempts = 0
    }

    /**
     * Probes [ws] whenever it has been quiet for [watchdogIdleMs] and cancels
     * it when the probe gets no frame back in [watchdogReplyMs]. Ends when
     * [ws] stops being this client's socket.
     */
    private fun startWatchdog(ws: WebSocket) {
        lastInboundMs = System.currentTimeMillis()
        watchdogJob?.cancel()
        watchdogJob = scope.launch(Dispatchers.IO) {
            while (isCurrent(ws)) {
                val quietMs = System.currentTimeMillis() - lastInboundMs
                if (quietMs < watchdogIdleMs) {
                    delay(watchdogIdleMs - quietMs)
                    continue
                }
                val sentAt = System.currentTimeMillis()
                if (!ws.send(probe(PROBE_PREFIX + (++probes)))) break
                delay(watchdogReplyMs)
                if (!isCurrent(ws)) break
                if (lastInboundMs < sentAt) {
                    Log.w(TAG, "No answer from $url in ${watchdogReplyMs / 1000}s, dropping the socket")
                    ws.cancel()
                    break
                }
            }
        }
    }

    private fun scheduleReconnect() {
        if (stayedUp(openedAtMs, System.currentTimeMillis())) {
            reconnectAttempts = 0
            RateLimitBackoff.recovered(url)
        }
        openedAtMs = 0L
        if (!shouldReconnect || !autoReconnect) return

        if (reconnectAttempts >= MAX_RECONNECT_ATTEMPTS) {
            // Instead of giving up permanently, back off to a slow periodic retry
            // (every 2 minutes) so the connection can recover if the relay comes
            // back or the network changes.
            Log.w(TAG, "Max fast-reconnect attempts reached for $url, switching to slow retry")
            reconnectAfter(SLOW_RETRY_INTERVAL_MS)
            return
        }

        val backoffMs = INITIAL_BACKOFF_MS * (1L shl reconnectAttempts.coerceAtMost(6))
        reconnectAttempts++
        reconnectAfter(backoffMs)
    }

    /**
     * Whether this client stays down while the app is in the background: a
     * socket to a public relay that is not a DM live socket. This device's
     * relay and LAN relays are loopback/LAN traffic and keep redialling.
     */
    private fun parksInBackground(): Boolean =
        !keepUpInBackground && !AppOnScreen.onScreen && !isLocalOrLanHost(url)

    /** Dials again after [delayMs], or parks when the app is in the background by then. */
    private fun reconnectAfter(delayMs: Long) {
        reconnectJob?.cancel()
        if (parksInBackground()) {
            park()
            return
        }
        reconnectJob = scope.launch(Dispatchers.IO) {
            delay(delayMs)
            if (parksInBackground()) {
                park()
                return@launch
            }
            if (BuildConfig.DEBUG) Log.d(TAG, "Reconnecting to $url (attempt $reconnectAttempts)")
            doConnect()
        }
    }

    private fun park() {
        if (!parkedForBackground && BuildConfig.DEBUG) Log.d(TAG, "In the background, not redialling $url until the app is back")
        parkedForBackground = true
    }

    private fun resumeIfParked() {
        if (!parkedForBackground || !shouldReconnect) return
        parkedForBackground = false
        reconnectAttempts = 0
        reconnectJob?.cancel()
        reconnectJob = scope.launch(Dispatchers.IO) { doConnect() }
    }

}

/** What [LookupSocketPool] needs from a relay socket; [WebSocketClient] in the app, a fake in tests. */
interface RelayConnection {
    val messages: SharedFlow<String>
    val connectionState: StateFlow<WebSocketClient.ConnectionState>
    fun connect()
    fun send(message: String): Boolean
    fun disconnect()
    /** Another owner's socket ([LentConnection]): connect and disconnect are theirs. */
    val lent: Boolean get() = false
    /** Bumps on every new socket; null when the connection never changes under the pool. */
    val generation: StateFlow<Int>? get() = null
    /** The relay refused [id] with "auth-required:" and this socket is signing in to send it again. */
    fun awaitsAuthRetry(id: String): Boolean = false
    /** The caller gave up on event [id]: a later accepted sign-in must not send it again ([RelayAuthLink.forget]). */
    fun forgetAuthRetry(id: String) {}
    /** The relay accepted this socket's NIP-42 sign-in. */
    val relayAuthAccepted: Boolean get() = false
}

/**
 * [owner]'s open socket, ridden by [LookupSocketPool]: REQs and CLOSEs go out
 * on it, but it is never dialled or closed from here.
 */
class LentConnection(private val owner: RelayConnection) : RelayConnection {
    override val messages: SharedFlow<String> get() = owner.messages
    override val connectionState: StateFlow<WebSocketClient.ConnectionState> get() = owner.connectionState
    override fun connect() {}
    override fun send(message: String): Boolean = owner.send(message)
    override fun disconnect() {}
    override val lent: Boolean get() = true
    override val generation: StateFlow<Int>? get() = owner.generation
    override fun awaitsAuthRetry(id: String): Boolean = owner.awaitsAuthRetry(id)
    override fun forgetAuthRetry(id: String) = owner.forgetAuthRetry(id)
    override val relayAuthAccepted: Boolean get() = owner.relayAuthAccepted
}
