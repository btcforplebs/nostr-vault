package com.nostrvault.service

import android.util.Log
import com.nostrvault.BuildConfig
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.local.CredentialStore
import com.nostrvault.data.model.BlockedPeople
import com.nostrvault.data.model.DMMutes
import com.nostrvault.data.model.DMTrust
import com.nostrvault.data.model.MuteRules
import com.nostrvault.data.model.muteRulesForActiveAccount
import com.nostrvault.data.remote.WebSocketClient
import com.nostrvault.relay.HavenBridge
import com.nostrvault.relay.HavenConfig
import kotlinx.coroutines.*
import kotlinx.coroutines.flow.*
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.*
import java.io.File
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import java.util.concurrent.locks.ReentrantLock
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.concurrent.withLock

/**
 * DM service supporting NIP-17 (gift-wrap) and NIP-04 (legacy) protocols.
 * Manages conversations, message sending/receiving, and relay synchronization.
 *
 * Port of DMService.swift.
 */
@Singleton
class DMService @Inject constructor(
    internal val configStore: ConfigStore,
    internal val credentialStore: CredentialStore,
    internal val nostrService: NostrService,
    internal val amberSignerService: AmberSignerService,
    /** Lazy: only its Web of Trust set is read, to split the inbox from Requests. */
    internal val feedService: dagger.Lazy<FeedService>,
) {
    companion object {
        internal const val TAG = "DMService"

        /**
         * Whether [startFromBackground] may start listening for this config.
         * The owner counts too: the /chat AUTH is signed as the owner.
         */
        internal fun listensInBackground(config: com.nostrvault.relay.HavenConfig): Boolean =
            config.hasCompletedSetup &&
                config.activeSigningMode() != "amber" &&
                config.effectiveSigningMode(config.ownerNpub) != "amber"

        internal const val EXTERNAL_FETCH_MAX_RELAYS = 15
        /** Events per filter per relay in one catch-up pass. */
        internal const val EXTERNAL_FETCH_LIMIT = 500
        /** Pages per filter in one pass, so a relay that never says "that's all" can't hold it for good. */
        internal const val MAX_PAGES = 400
        internal const val LIVE_EXTERNAL_MAX_RELAYS = 8
        internal const val PERIODIC_SYNC_INTERVAL_MS = 5 * 60 * 1000L // 5 minutes
        private const val FIRE_AND_FORGET_TIMEOUT_MS = 3_000L
        private const val AUTH_TIMEOUT_MS = 5_000L
        // NIP-59 backdates a gift wrap's created_at by up to 2 days; plus a minute.
        internal const val GIFT_WRAP_BACKDATE_SECONDS = 2 * 24 * 60 * 60L + 60
        internal const val OPTIMISTIC_DEDUP_THRESHOLD_MS = 30_000L
        internal const val MAX_INJECTED_DM_IDS = 5_000
        internal const val CACHE_SAVE_DEBOUNCE_MS = 3_000L
        /** A burst of asks still writes at least this often (DMServicePersistence). */
        internal const val CACHE_SAVE_MAX_WAIT_MS = 10_000L
        private const val MAX_OPENED_MESSAGES = 200
        internal const val MAX_SENT_SELF_WRAP_IDS = 500

        /** Cap on the persisted signer-decrypt backlog (see DMServicePendingQueue). */
        internal const val MAX_PERSISTED_PENDING = 5_000
        /** The look back waits while this many messages are still with the signer ([whenSignerHasRoom]). */
        internal const val SIGNER_ROOM = 500
        internal const val PENDING_SAVE_DEBOUNCE_MS = 750L

        // Relay-write pacing for externally-fetched DMs (see DMServiceLocalInjection).
        // The chat relay's per-IP limiter allows ~50 events a minute for an
        // author it doesn't whitelist, and a gift wrap's author is a throwaway key.
        internal const val INJECTION_INTERVAL_MS = 1_500L
        internal const val INJECTION_CONNECT_TIMEOUT_MS = 30_000L
        internal const val MAX_INJECTION_QUEUE = 2_000
    }

    internal val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)

    /** Reactions in this account's DMs, by chat (DMReactionStore). */
    val reactions = DMReactionStore(scope)
    internal val json = Json { ignoreUnknownKeys = true }

    // ── Observable state ──────────────────────────────────────────────

    internal val _conversations = MutableStateFlow<List<DMConversation>>(emptyList())

    /**
     * The inbox as shown: conversations with a blocked person are hidden. They
     * stay in [_conversations] (and the cache), so unblocking brings them back.
     */
    private val mutedSplit: StateFlow<Pair<List<DMConversation>, List<DMConversation>>> =
        combine(
            _conversations,
            configStore.config.map { blockedHex(it) }.distinctUntilChanged(),
            configStore.config.map { it.muteRulesForActiveAccount() }.distinctUntilChanged(),
        ) { convos, blocked, mutes ->
            DMMutes.split(BlockedPeople.visibleConversations(convos, blocked) { it.id }) { it.isMuted(mutes) }
        }.stateIn(scope, SharingStarted.Eagerly, emptyList<DMConversation>() to emptyList())

    /** Conversations a muted word hides ([DMMutes]); shown again while [showMutedConversations] is on. */
    val mutedConversations: StateFlow<List<DMConversation>> = mutedSplit
        .map { it.second }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    /** "N hidden: muted word" was tapped: they show until the app restarts. */
    val showMutedConversations = MutableStateFlow(false)

    val conversations: StateFlow<List<DMConversation>> =
        combine(mutedSplit, showMutedConversations) { (shown, muted), show ->
            if (show && muted.isNotEmpty()) (shown + muted).sortedByDescending { it.lastMessage?.timestamp ?: 0L } else shown
        }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    internal val _isLoading = MutableStateFlow(false)
    val isLoading: StateFlow<Boolean> = _isLoading.asStateFlow()

    /** Count of inbound DMs queued for (Amber) decryption but not yet processed.
     *  Drives an optional "N pending" indicator; drained by [decryptPending]. */
    internal val _pendingDecryptCount = MutableStateFlow(0)
    val pendingDecryptCount: StateFlow<Int> = _pendingDecryptCount.asStateFlow()

    /**
     * The Relay tab's trusted set (Web of Trust graph plus follows, empty until
     * the graph loads), kept live so the inbox re-splits as it changes.
     */
    internal val dmTrustedPubkeys: StateFlow<Set<String>> = trustedPubkeysFlow()
        .stateIn(scope, SharingStarted.Eagerly, emptySet())

    private val inboxSplit: StateFlow<DMTrust.Split<DMConversation>> =
        combine(conversations, dmTrustedPubkeys) { convos, trusted -> splitInbox(convos, trusted) }
            .stateIn(scope, SharingStarted.Eagerly, DMTrust.Split(emptyList(), emptyList()))

    /** The main inbox: your Web of Trust, and anyone you have written to. */
    val inboxConversations: StateFlow<List<DMConversation>> = inboxSplit
        .map { it.inbox }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    /** Everyone else: under Requests, never counted unread and never notified. */
    val requestConversations: StateFlow<List<DMConversation>> = inboxSplit
        .map { it.requests }.stateIn(scope, SharingStarted.Eagerly, emptyList())

    val totalUnreadCount: Int
        get() = inboxConversations.value.sumOf { it.unreadCount }

    val totalUnreadCountFlow: StateFlow<Int> = inboxConversations
        .map { convos -> convos.sumOf { it.unreadCount } }
        .stateIn(scope, SharingStarted.WhileSubscribed(5_000), 0)

    // ── Internal state ────────────────────────────────────────────────

    internal var inboxClient: WebSocketClient? = null     // NIP-17 /chat relay
    internal var nip04Client: WebSocketClient? = null     // NIP-04 /inbox relay
    // Externally-fetched DMs are written back through the two sockets above
    // (see DMServiceLocalInjection): they are already NIP-42 authenticated,
    // where a temporary socket would have to pay for AUTH again.
    /** Persistent live subscriptions to the user's PUBLIC DM relays. */
    internal val liveExternalClients = mutableListOf<WebSocketClient>()
    /**
     * The collectors reading each socket above. A socket's flows never end, so
     * replacing the socket must cancel these too, or every restart left the old
     * collectors (and through them the old client) alive for good.
     */
    internal val chatListenerJobs = mutableListOf<Job>()
    internal val nip04ListenerJobs = mutableListOf<Job>()
    internal val externalListenerJobs = mutableListOf<Job>()
    internal var periodicSyncJob: Job? = null
    internal var chatResubJob: Job? = null

    internal val seenGiftWrapIds = ConcurrentHashMap.newKeySet<String>()

    /**
     * The id of the kind-22242 AUTH event last sent on the /chat socket. The
     * relay answers AUTH with an OK carrying this id, and that OK — not any
     * other — is what releases the kind-1059 subscription.
     */
    @Volatile internal var chatAuthEventId: String? = null

    /** The /chat login Amber couldn't sign without asking; see [ChatSignIn]. */
    internal val chatSignIn = ChatSignIn()

    /** /chat waits for a login the user has to allow in Amber: Messages shows "Sign in" ([signInToChat]). */
    val chatSignInWaiting: StateFlow<Boolean> = chatSignIn.waiting.asStateFlow()

    // ── Notification lookups ──────────────────────────────────────────
    // The relay raises a notification marker for every DM event it stores,
    // and the marker cannot say who wrote a gift wrap. These let
    // LocalNotificationService tell your own sent copies apart and show the
    // real sender and text.

    /** Ids of the self-copy wraps this device sent. */
    internal val sentSelfWrapIds = ConcurrentHashMap.newKeySet<String>()

    /** Wraps that only brought a message you already have (DMRepeat): no alert waits for them. */
    internal val quietRepeatWraps = ConcurrentHashMap.newKeySet<String>()

    /** Recently decrypted DMs by event id → (counterparty, message). */
    internal val openedMessages = java.util.Collections.synchronizedMap(
        object : LinkedHashMap<String, Pair<String, DMMessage>>() {
            override fun removeEldestEntry(eldest: MutableMap.MutableEntry<String, Pair<String, DMMessage>>?) =
                size > MAX_OPENED_MESSAGES
        },
    )

    /** The conversation whose thread is on screen, so its notifications can stay quiet. */
    @Volatile var visibleConversation: String? = null

    /**
     * Told the event id of each gift wrap the inbox unlocks and files, so an
     * alert waiting for it can be decided (LocalNotificationService.dmOpened).
     */
    @Volatile var onGiftWrapOpened: ((String) -> Unit)? = null

    internal val injectedDmIds = ConcurrentHashMap.newKeySet<String>()

    /** One externally-fetched DM waiting to be written into the local relay. */
    internal data class PendingInjection(
        val kind: Int,
        val frame: String,
        val eventId: String,
        val generation: Int,
    )

    internal val injectionQueue = java.util.concurrent.ConcurrentLinkedQueue<PendingInjection>()
    internal val injectionDraining = java.util.concurrent.atomic.AtomicBoolean(false)

    // ── Lazy (Amber) decryption queue ─────────────────────────────────
    // In Amber mode we must NOT decrypt inbound DMs in the background: every
    // decrypt is a remote-signer round-trip funneled through one app-wide lock,
    // so a backlog would hammer Amber and stall all other signing. Instead we
    // queue raw wraps and drain them sequentially, on demand, only while a DM
    // screen is open. (Pattern borrowed from dark-wisp's pendingGiftWraps.)
    internal val pendingDecryptQueue = java.util.concurrent.ConcurrentLinkedQueue<JsonObject>()
    internal val queuedDecryptIds = ConcurrentHashMap.newKeySet<String>()
    internal val decryptDrainMutex = Mutex()
    /** What the bunker refused or didn't answer, and when to ask again (DMSignerQueue.kt). */
    internal val bunkerTries = DMBunkerTries(fits = { BunkerRequest.fits(it) || dmCryptoMode() != DMCrypto.BUNKER })
    /** Replaced in tests, which have no keys to seal a line with. */
    internal var signerOpensOurLine: suspend (kind: Int) -> Boolean = { opensOurLine(it) }
    /** Messages a bunker can't be asked for ([BunkerRequest]), so a real one isn't missed unsaid. */
    internal val tooBigForSigner = MutableStateFlow(0)
    /** Messages a working signer refused twice; asked for again only on "Try again". */
    internal val setAsideForSigner = MutableStateFlow(0)
    internal val bunkerAsked = java.util.concurrent.atomic.AtomicBoolean(false)
    @Volatile internal var bunkerFollowUp: Job? = null
    /** One page of the look back at a time while a signer opens them. */
    internal val signerRoom = Mutex()
    /** Set when the signer can't silently decrypt (Amber background signing not
     *  granted). The drain stops instead of firing an Intent per message; the UI
     *  surfaces this so the user can enable auto-signing in Amber. */
    internal val _decryptBlocked = MutableStateFlow(false)
    val decryptBlocked: StateFlow<Boolean> = _decryptBlocked.asStateFlow()

    /**
     * One bunker (NIP-46) decrypt at a time. A backlog of gift wraps would
     * otherwise open one RPC per wrap against a single remote signer session.
     */
    internal val bunkerDecryptMutex = Mutex()

    /** So "no key for this account" is logged once per account, not per DM. */
    internal val warnedNoDmKey = java.util.concurrent.atomic.AtomicBoolean(false)

    /**
     * Why DMs are unavailable on the active account, or null when they work.
     * Non-null for a watch-only (npub-only) account: there is no key on this
     * device, so nothing can be decrypted or sealed and the screens say so
     * instead of showing a silently empty inbox.
     */
    val dmUnavailable: StateFlow<String?> =
        configStore.config.map { dmUnavailableReason() }
            .distinctUntilChanged()
            .stateIn(scope, SharingStarted.Eagerly, null)
    internal var lastBlockedSize = -1
    /** Which inbox is loaded; goes up with every account switch, inside [switchLock]. */
    @Volatile internal var switchGeneration = 0
    /** Held only for a moment, also by the main thread: never while a file is written. */
    internal val switchLock = Any()
    /** How far each relay was read for the loaded account; ready once its saved inbox is in memory. */
    @Volatile internal var readMarks = CompletableDeferred<DMReadMarks>()
    /** [readKey]s with a read of what's new, and with a look back, under way. */
    internal val relaysBeingRead: MutableSet<String> = ConcurrentHashMap.newKeySet()
    internal val relaysLookedBack: MutableSet<String> = ConcurrentHashMap.newKeySet()
    /** "generation|account" whose published relay list was looked up. */
    internal val ownListTried: MutableSet<String> = ConcurrentHashMap.newKeySet()
    /** What the relays may still hold from before the oldest message here (DMOlder.kt). */
    internal val olderMessages = MutableStateFlow(com.nostrvault.data.model.ChatOlder.MAYBE)
    /** Relays that hold DMs back until a sign-in (DMRelaySignIn.kt). */
    internal val relaysNeedingSignIn = MutableStateFlow<Set<String>>(emptySet())
    /** Relays whose last "Sign in" tap got a no from the signer: Messages says what to change there ([noteSignInAnswer]). */
    internal val signerRefusedSignIn = MutableStateFlow<Set<String>>(emptySet())
    /** The socket of one DM read. Tests replace it. */
    internal var dialDmRelay: (String, CoroutineScope) -> com.nostrvault.data.remote.RelayConnection =
        { url, scope -> WebSocketClient(url = url, scope = scope, autoReconnect = false, messageBuffer = 4096) }
    internal var hasStarted = false
    internal var saveJob: Job? = null
    /** [readAfterSwitch], until the next switch. */
    internal var switchReadJob: Job? = null
    /** Monotonic ms of the first cache-save ask not yet written, 0 when none. */
    @Volatile internal var unsavedSince = 0L
    /** The account and list last written to its cache file, to skip rewriting an unchanged one. */
    @Volatile internal var lastWrittenCache: Pair<String, List<DMConversation>>? = null

    /**
     * Publishes one DM event to one relay and answers "accepted" or why not
     * (dm/DMDelivery.kt). A sender answers NIP-42 AUTH; null sends without it.
     * Tests replace it.
     */
    internal var publishDM: suspend (eventJson: String, relayUrl: String, senderHex: String?) -> String =
        { eventJson, relayUrl, senderHex ->
            if (senderHex != null) publishAuthenticatedResult(eventJson, relayUrl, senderHex)
            else publishAwaitOk(eventJson, relayUrl)
        }

    /** Try again for each "Not sent" message still in memory: the same signed copy, published again. */
    internal val sendRetries = java.util.concurrent.ConcurrentHashMap<String, suspend () -> Unit>()

    /** "Not sent" messages whose words are being sent again right now (DMDelivery.retrySend). */
    internal val resendingIds: MutableSet<String> = java.util.concurrent.ConcurrentHashMap.newKeySet()
    internal var pendingSaveJob: Job? = null
    /** The last account switch's save of the old inbox (see takeBackOptimisticSend). */
    internal var switchSaveJob: Job? = null
    /** The last removed account's delete ([forgetAccount]); an account added back is read after it. */
    @Volatile internal var forgetting: Job? = null
    /** The saved inbox, and the saved signer queue, are still being read: their files are not written yet. */
    @Volatile internal var cacheLoading = false
    @Volatile internal var restoringPending = false
    internal val cacheWriteLock = Any()
    /** Unix seconds; messages sent before this never count as unread ([DMReadMarks.quietBefore]). */
    @Volatile internal var quietBefore = 0L

    /**
     * The account (hex pubkey) whose conversations are in memory, and so the
     * only cache file they may be written to. Set when they are loaded, not
     * read at write time: a write landing after a switch used to put one
     * account's DMs into the other's file.
     */
    @Volatile internal var loadedCacheKey: String? = null

    init {
        // "Sign in now" on a DM read relay: the read never signs in by itself
        // for a bunker or Amber account (DMReadAuth.signsByItself).
        RelayAuthResponder.dmReadSignInNow = { url -> signInNowForDmRead(url) }
        // The people you talk to keep their names in the profile cache.
        scope.launch(Dispatchers.Default) {
            _conversations.map { list -> list.map { it.id } }.distinctUntilChanged().collect { ids ->
                nostrService.profileKeepers.keep(ids.flatMap { com.nostrvault.data.model.DMRoom.members(it) })
            }
        }
        // Follow account switches, as iOS DMService does. Skips setup's first
        // account ("" → X) and anything before the inbox has started.
        scope.launch {
            configStore.accountSwitches.collect { hex ->
                // A switch to no account (reset, or an account that can't be
                // decoded) leaves the inbox alone: there is no one to load.
                if (hex.isNotEmpty() && hasStarted && hex != loadedCacheKey) switchAccount()
            }
        }
    }

    // ══════════════════════════════════════════════════════════════════
    // Lifecycle
    // ══════════════════════════════════════════════════════════════════

    /** Start listening once (idempotent). Used from app lifecycle hooks. */
    fun startIfNeeded() {
        if (hasStarted) return
        startListening()
    }

    /**
     * Start listening from the relay service, with no app on screen: after a
     * reboot, an app update or a sticky restart the relay comes back on its
     * own, and without this nothing decrypted gift wraps, so DM alerts stayed
     * silent until the app was opened (audit J §2). Not in Amber mode: Amber
     * signs the /chat AUTH and decrypts only with the app in front.
     */
    fun startFromBackground() {
        if (!listensInBackground(configStore.config.value)) return
        startIfNeeded()
    }

    /** @param returned a person is back in the app, so a bunker may be asked again for what it refused. */
    fun syncOnForeground(returned: Boolean = false) {
        openWithBunker(startOver = returned)
        // Live sockets may have been suspended/dropped while backgrounded.
        if (liveExternalClients.isEmpty()) {
            connectToExternalDMRelays(switchGeneration)
        } else {
            liveExternalClients.forEach { it.resetReconnect() }
        }
        fetchFromExternalRelays()
    }

    fun refresh() {
        // Do NOT tear down + reconnect the local /chat socket here: that re-runs
        // NIP-42 AUTH (an Amber prompt) on every pull, and wiping conversations/
        // seen-set forces re-decryption (more prompts). The local sockets are live
        // subscriptions; a refresh just needs a network catch-up.
        if (!hasStarted) {
            startListening()
        } else if (liveExternalClients.isEmpty()) {
            connectToExternalDMRelays(switchGeneration)
        }
        openWithBunker(startOver = true)
        fetchFromExternalRelays()
    }

    /**
     * The inbox's Retry (iOS retryWaitingForSigner): one more pass over the
     * messages the signer couldn't open. Only a person's tap calls this. The
     * automatic drain still stops while blocked with nothing new queued (see
     * [decryptPending]); this forgets that stop for one attempt, which halts
     * again at the first message the signer still can't open, so it can't
     * flood the signer with approval requests.
     */
    suspend fun retryWaitingForSigner() {
        if (dmCryptoMode() == DMCrypto.BUNKER) {
            bunkerTries.startOverWithAll()
            return drainBunker()
        }
        if (!isAmberMode() || pendingDecryptQueue.isEmpty()) return
        decryptPending(force = true)
    }

    /**
     * Drain the queued inbound DMs, decrypting them ONE AT A TIME. Call this when
     * a DM screen becomes visible. No-op in local-key mode (those decrypt eagerly
     * on arrival). The drain mutex guarantees a single drainer even if the inbox
     * and a thread both request it.
     */
    suspend fun decryptPending(force: Boolean = false) {
        if (!isAmberMode()) return
        decryptDrainMutex.withLock {
            // Retry's one extra pass: forget the stop inside this same lock, so a
            // cancelled retry can't leave the guard off for a later automatic pass.
            if (force) { lastBlockedSize = -1; bunkerTries.startOverWithAll() }
            // If we already blocked and nothing new has queued since, don't retry —
            // this stops the UI's pendingDecryptCount collector from spinning the
            // drain (and re-hitting the signer) in a tight loop while blocked.
            if (_decryptBlocked.value && pendingDecryptQueue.size == lastBlockedSize) return@withLock
            _decryptBlocked.value = false
            // Amber allows events (1059) and plain words (4) apart: a no to one kind doesn't hold up the other.
            val refused = mutableSetOf<Int>()
            var refusedIn = switchGeneration

            while (true) {
                // It stays in the queue until it is open, so a kill or an account switch
                // in the middle of the signer's answer can't lose it.
                val gen = switchGeneration
                // Another account's signer now: it hasn't said no to anything yet.
                if (refusedIn != gen) { refused.clear(); refusedIn = gen }
                val ev = pendingDecryptQueue.firstOrNull { it.dmKind() !in refused && bunkerTries.isActive(it) } ?: break
                val id = ev.dmId()
                if (id == null || !seenGiftWrapIds.add(id)) { leaveQueue(ev, id, gen); continue }
                var processed = openQueued(ev, id, gen)
                // A broken message, which any stranger can send, looks like a signer that says no. If it opens a
                // line of our own, the message is asked for once more and then left alone: it can't hold up the rest.
                if (!processed && switchGeneration == gen && signerOpensOurLine(ev.dmKind())) {
                    processed = openQueued(ev, id, gen)
                    if (!processed && switchGeneration == gen) {
                        seenGiftWrapIds.remove(id)
                        bunkerTries.settle(id)
                        noteSignerQueue()
                        continue
                    }
                }
                if (switchGeneration != gen) { seenGiftWrapIds.remove(id); return@withLock }
                if (!processed) {
                    // Signer can't silently decrypt right now. Put the item back,
                    // un-claim it, and STOP asking for this kind — do NOT machine-gun
                    // the signer with an approval Intent per remaining message.
                    seenGiftWrapIds.remove(id)
                    if (pendingDecryptQueue.remove(ev)) pendingDecryptQueue.add(ev)
                    refused += ev.dmKind()
                    continue
                }
                leaveQueue(ev, id, gen)
            }
            if (refused.isNotEmpty()) {
                lastBlockedSize = pendingDecryptQueue.size
                _decryptBlocked.value = true
                if (BuildConfig.DEBUG) Log.w(TAG, "DBG: drain blocked — signer silent-decrypt unavailable, ${pendingDecryptQueue.size} pending")
            }
            noteSignerQueue()
        }
        // The backlog shrank (or emptied): persist so a restart doesn't
        // re-open messages this drain already folded into the cache.
        savePendingQueue()
    }

    // ══════════════════════════════════════════════════════════════════
    // Sending DMs
    // ══════════════════════════════════════════════════════════════════

    /**
     * Send a DM using NIP-17 (default) or NIP-04 (legacy).
     */
    /**
     * Sends a DM. Throws when the message could not be built (no key, a
     * signer that refused, encryption failed) so the screen can show iOS's
     * "Failed to Send" alert and hand the text back; nothing was published
     * then. Once it is built it returns, and the bubble shows "Sending…" until
     * one of their relays takes it, or "Not sent" with Try again (dm/DMDelivery.kt).
     *
     * The send runs on this service's scope, not the caller's: leaving the
     * thread mid-send used to cancel it after your own copy went out but
     * before the recipient's did, leaving a bubble that looked sent. A caller
     * that is cancelled just stops waiting; a failure still takes the bubble back.
     */
    suspend fun sendDM(
        content: String,
        recipientHexPubkey: String,
        useNIP04: Boolean = false,
        /** A locked photo: NIP-17 only (kind 15). */
        file: DMFileSend? = null,
        /** Replies to the message with this rumor id (DMReply): NIP-17 only. */
        replyTo: String? = null,
        /** The account it was written on: sealed and sent as that one, or not at all. */
        writtenAs: String? = null,
    ) {
        // Nothing goes to someone blocked: the inbox would only hide the chat after (B3).
        if (isBlocked(recipientHexPubkey)) throw DMBlockedRecipientException()
        // Checked before it is encrypted: a sealed DM still hands the key to them.
        com.nostrvault.util.SecretKeyLeak.requireNone(content)
        scope.async {
            val account = writtenAs ?: nostrService.activeHexPubkey
            if (com.nostrvault.data.model.DMRoom.isRoom(recipientHexPubkey)) {
                // A room: one rumor to everyone in it (DMRoomSending). NIP-04 has no rooms.
                if (useNIP04 && file == null) throw Exception("A group chat can't use NIP-04.")
                sendRoomDM(content, recipientHexPubkey, file, replyTo, account)
            } else if (useNIP04 && file == null) {
                sendNIP04DM(content, recipientHexPubkey, account)
            } else {
                sendNIP17DM(content, recipientHexPubkey, file, replyTo, account)
            }
        }.await()
    }

    // ══════════════════════════════════════════════════════════════════
    // ViewModel convenience methods
    // ══════════════════════════════════════════════════════════════════

    /** Get messages for a specific conversation as a StateFlow. */
    fun messagesForConversation(pubkey: String): StateFlow<List<DMMessage>> {
        return combine(_conversations, configStore.config.map { blockedHex(it) }.distinctUntilChanged()) { convos, blocked ->
            val messages = convos.firstOrNull { it.id == pubkey }?.messages ?: emptyList()
            // In a room, a blocked member's own messages are hidden (the room itself stays).
            com.nostrvault.data.model.BlockedPeople.visibleInRoom(pubkey, messages, blocked) { it.senderPubkey }
        }.stateIn(scope, SharingStarted.WhileSubscribed(5000), emptyList())
    }

    /**
     * Messages calls this every time it opens. A running inbox is left alone:
     * restarting it opened new /chat, /inbox and DM-relay sockets each visit,
     * re-ran the /chat AUTH (an Amber prompt) and dropped the decrypt queue.
     * It still starts when it never has, or when the /chat socket could not be
     * made the first time (no vault address yet).
     */
    fun loadConversations() {
        if (hasStarted && (inboxClient != null || configStore.config.value.localRelayURL("chat") == null)) return
        startListening()
    }

    /** Alias for markRead, used by DMThreadViewModel. */
    fun markConversationRead(pubkey: String) = markRead(pubkey)

    /** Alias for sendDM, used by DMThreadViewModel. */
    suspend fun sendMessage(recipientPubkey: String, content: String, useNIP04: Boolean = false, file: DMFileSend? = null, replyTo: String? = null, writtenAs: String? = null) {
        sendDM(content, recipientPubkey, useNIP04, file, replyTo, writtenAs)
    }

    fun markAllAsRead() {
        _conversations.value = _conversations.value.map { it.copy(unreadCount = 0) }
        saveCachedConversations()
    }

}

/** Cancels and forgets the socket collectors in this list (DMService listener jobs). */
internal fun MutableList<Job>.cancelAll() {
    forEach { it.cancel() }
    clear()
}

/** A message someone sent you here holds one of [rules]' muted words. */
internal fun DMConversation.isMuted(rules: MuteRules): Boolean =
    DMMutes.hides(messages, rules, { it.isFromMe }, { it.content })
