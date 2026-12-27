package com.nostrvault

import android.Manifest
import android.app.PictureInPictureParams
import android.content.Intent
import android.content.pm.PackageManager
import android.content.res.Configuration
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.os.Parcelable
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.content.ContextCompat
import androidx.core.content.IntentCompat
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.ui.unit.dp
import androidx.compose.material3.Surface
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.lifecycleScope
import androidx.lifecycle.repeatOnLifecycle
import kotlinx.coroutines.delay
import kotlinx.coroutines.flow.first
import kotlinx.coroutines.launch
import com.nostrvault.setup.NotificationAsk
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.fips.FipsMeshManager
import com.nostrvault.relay.LogStore
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.AmberResultBridge
import com.nostrvault.service.DMService
import com.nostrvault.service.openedMessage
import com.nostrvault.service.FeedService
import com.nostrvault.service.LocalNotificationService
import com.nostrvault.service.MediaPostQueue
import com.nostrvault.service.MediaUploadManager
import com.nostrvault.service.NostrService
import com.nostrvault.service.NoteTranslationPolicy
import com.nostrvault.service.NoteTranslator
import com.nostrvault.service.PendingPostManager
import com.nostrvault.service.sharedStreamUris
import com.nostrvault.service.showLaunchSnapshot
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.ui.components.FullScreenMediaHost
import com.nostrvault.ui.components.LocalNoteTranslation
import com.nostrvault.ui.components.NoteTranslationContext
import com.nostrvault.ui.components.deviceLanguageTags
import com.nostrvault.ui.components.VideoPiPBridge
import com.nostrvault.ui.navigation.BridgeEntityDecoder
import com.nostrvault.ui.navigation.DeepLinkRouter
import com.nostrvault.ui.navigation.NostrVaultNavHost
import com.nostrvault.ui.navigation.NotificationNote
import com.nostrvault.ui.navigation.PendingDeepLink
import com.nostrvault.ui.notification.LocalNotificationManager
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.ui.notification.NotificationOverlay
import com.nostrvault.ui.theme.AppTheme
import com.nostrvault.ui.theme.FeedLineLimits
import com.nostrvault.ui.theme.NostrVaultTheme
import com.nostrvault.ui.theme.Surface0
import com.nostrvault.widget.WidgetPublisher
import androidx.fragment.app.FragmentActivity
import dagger.hilt.android.AndroidEntryPoint
import javax.inject.Inject

@AndroidEntryPoint
class MainActivity : FragmentActivity() {

    @Inject lateinit var configStore: ConfigStore
    @Inject lateinit var walletStatus: com.nostrvault.service.WalletStatus
    @Inject lateinit var dmService: DMService
    @Inject lateinit var accountRemover: com.nostrvault.service.AccountRemover
    @Inject lateinit var groupService: com.nostrvault.service.groups.GroupService
    @Inject lateinit var groupUnread: com.nostrvault.service.groups.GroupUnread
    @Inject lateinit var groupLive: com.nostrvault.service.groups.GroupLive
    // Injected so it listens from launch: group messages ring like DMs.
    @Inject lateinit var groupMessageAlerts: com.nostrvault.service.groups.GroupMessageAlerts
    @Inject lateinit var feedService: FeedService
    @Inject lateinit var emojiPalette: com.nostrvault.data.local.EmojiPaletteStore
    @Inject lateinit var emojiList: com.nostrvault.service.EmojiListRepository
    @Inject lateinit var nostrService: NostrService
    @Inject lateinit var logStore: LogStore
    @Inject lateinit var accountUnread: com.nostrvault.data.local.AccountUnreadStore
    @Inject lateinit var localNotificationService: LocalNotificationService
    @Inject lateinit var feedActivityNotifier: com.nostrvault.service.FeedActivityNotifier
    @Inject lateinit var notificationManager: NotificationManager
    @Inject lateinit var pendingPostManager: PendingPostManager
    @Inject lateinit var noteTranslator: NoteTranslator
    @Inject lateinit var mediaUploadManager: MediaUploadManager
    @Inject lateinit var mediaPostQueue: MediaPostQueue
    @Inject lateinit var widgetPublisher: WidgetPublisher
    @Inject lateinit var homeWidgetRefresher: com.nostrvault.widget.HomeWidgetRefresher
    @Inject lateinit var relayImportService: com.nostrvault.service.RelayImportService
    @Inject lateinit var fipsMeshManager: FipsMeshManager
    @Inject lateinit var copyAccountsSync: com.nostrvault.fips.CopyAccountsSync

    /** The one notification question's answer: push on only if allowed (NotificationAsk). */
    private val notificationPermissionLauncher =
        registerForActivityResult(ActivityResultContracts.RequestPermission()) { granted ->
            configStore.update { NotificationAsk.answered(it, granted) }
        }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)

        // Must register before Activity reaches STARTED state
        AmberResultBridge.initialize(this)

        enableEdgeToEdge()

        // Load persisted config so hasCompletedSetup reflects saved state
        configStore.loadIfNeeded()
        // A removed account the app was killed on before its key and messages were gone.
        lifecycleScope.launch { accountRemover.finishCutOff() }
        com.nostrvault.relay.StartupMarks.mark("activity create")
        // The engine starts now, not after the first frame (the
        // LaunchedEffect below, which stays for a setup that finishes later).
        // Opening the vault's stores is most of a cold start; the screen is
        // drawn while it runs (Logen 2026-11-14, Vault rows < 0.5 s).
        val startedAtLaunch = configStore.config.value.let { c ->
            RelayForegroundService.startsAtLaunch(c.hasCompletedSetup, c.useExternalRelay, relayImportService.isImporting.value) &&
                // Not allowed from here on some devices: the LaunchedEffect starts it after the first frame instead.
                runCatching { RelayForegroundService.start(this) }.isSuccess
        }

        // Posts waiting for an outside media server: watch the network and
        // retry every minute while any wait. Started right after the config
        // load (a queued post is only signed by the account that wrote it).
        mediaPostQueue.start()
        // After reload(), never before: the preference lives in the config file
        // and reads false until it has been loaded, which would make this a
        // silent no-op every launch.
        fipsMeshManager.restoreIfEnabled(lifecycleScope)
        com.nostrvault.fips.nearby.NearbyLinkService.startIfWanted(this)

        mediaUploadManager.reportUnfinished()
        // Handle media shared into the app via the system share sheet (ACTION_SEND), once
        if (com.nostrvault.service.isFirstDelivery(restored = savedInstanceState != null, intent?.flags ?: 0)) handleShareIntent(intent)

        // …and taps that came from a widget, a notification or a nostr: link.
        // A NIP-17 notification opens its conversation once the inbox has opened the wrap.
        DeepLinkRouter.giftWrapPeer = { dmService.openedMessage(it)?.first }
        handleDeepLinkIntent(intent)

        // Keep PiP auto-enter params in sync with whichever video is playing full-screen
        VideoPiPBridge.onActiveVideoChanged = { refreshPipParams() }

        // Home-screen widgets draw from a snapshot on disk; this keeps it
        // current for as long as the app is alive.
        widgetPublisher.start(lifecycleScope)
        // Live now and On this day fetch only while the app is in front;
        // closed, each widget asks on the launcher's own update period.
        lifecycleScope.launch {
            repeatOnLifecycle(Lifecycle.State.STARTED) { homeWidgetRefresher.runWhileOpen() }
        }

        // The saved feed, read while the app started, goes in before the
        // first frame is built, so that frame shows notes, not an empty feed.
        if (configStore.config.value.hasCompletedSetup) {
            feedService.showLaunchSnapshot(maxWaitMs = LAUNCH_SNAPSHOT_WAIT_MS)
        }

        setContent {
            val config by configStore.config.collectAsState()
            val walletState by walletStatus.state.collectAsState()
            // The saved keys' store would not open: ask, never carry on as if none were saved.
            val credentialsUnreadable by com.nostrvault.data.local.CredentialStore.unreadable.collectAsState()
            var continueWithoutCredentials by remember { mutableStateOf(false) }

            // Start relay service when setup completes (or on subsequent launches).
            // Both full and browse modes start the relay — browse mode only needs the
            // npub to import notes and cache media (no private key required).
            LaunchedEffect(config.hasCompletedSetup) {
                if (config.hasCompletedSetup) {
                    // Changing the mode restarts the app (Advanced Settings),
                    // so reading it once here is enough.
                    if (config.useExternalRelay) {
                        RelayForegroundService.useExternalRelay(this@MainActivity)
                    } else if (!relayImportService.isImporting.value && !startedAtLaunch) {
                        // Setup's import tour can finish with the import still
                        // running ("Keep it running in the background"). The
                        // import holds the relay's database and restarts the
                        // relay itself when it's done.
                        RelayForegroundService.start(this@MainActivity)
                    }

                    // Takes a DM inbox list (kind 10050) saved on another
                    // device. Never publishes: only Save in Settings > Relays does.
                    runCatching { nostrService.adoptPublishedDMRelayList() }
                    // The owner's own relay list (kind 10002) becomes the read
                    // and write relays, unless relays were edited here since.
                    runCatching { nostrService.adoptPublishedRelayList() }

                    // Media servers set in another app (kind 10063) become
                    // upload servers here too.
                    runCatching { nostrService.syncServerList() }

                    // onStart only starts DM listening when setup was already
                    // complete, so a user who just finished the wizard heard no
                    // DMs until they opened the DM tab or reopened the app.
                    dmService.startIfNeeded()
                    // NIP-29 group relays connect at launch, next to the DMs (groups D2).
                    groupService.start()
                }
            }

            // Notifications are asked once, after setup, with the main
            // screen showing: never over setup, never cold on a later launch.
            // Not over the guide, an empty Discover or a tutorial card (FirstPostsGate).
            LaunchedEffect(config.hasCompletedSetup, config.notificationAskPending) {
                if (config.hasCompletedSetup && config.notificationAskPending) {
                    delay(NOTIFICATION_ASK_DELAY_MS)
                    val guide = com.nostrvault.vaultguide.FillYourVaultCoordinator
                    kotlinx.coroutines.flow.combine(
                        guide.locked, guide.phase,
                        com.nostrvault.vaultguide.FirstPostsGate.waiting,
                        com.nostrvault.tutorials.TutorialCenter.active,
                    ) { locked, phase, waiting, tutorial ->
                        com.nostrvault.vaultguide.FirstPostsGate.notificationMayAsk(locked, phase, waiting, tutorial)
                    }.first { it }
                    askNotificationsOnce()
                }
            }

            NostrVaultTheme(
                // One appearance: OLED black with the orange accent. fromKey
                // maps any retired theme key to the orange default, and oledMode
                // ignores what was saved so an install that had it switched off
                // doesn't come back looking like the old theme.
                appTheme = AppTheme.fromKey(config.themeColor),
                textSizeScale = config.textSizeScale,
                appearanceMode = config.appearanceMode,
                accent = config.themeColor,
                solidButtons = config.solidButtons,
                oledMode = true,
                zapsOnlyMode = config.zapsOnlyMode,
                feedLineLimits = FeedLineLimits(config.compactLineLimit, config.threadedLineLimit),
            ) {
                if (credentialsUnreadable && !continueWithoutCredentials) {
                    com.nostrvault.ui.screens.recovery.CredentialRecoveryScreen(onContinue = { continueWithoutCredentials = true })
                    return@NostrVaultTheme
                }
                // "Translate post" (Appearance > Translation): one context for
                // every note card, rebuilt only when the switch or language changes.
                val noteTranslation = remember(config.showTranslateButton, config.translateTargetLanguage) {
                    NoteTranslationContext(
                        translator = noteTranslator,
                        enabled = config.showTranslateButton,
                        target = NoteTranslationPolicy.target(
                            config.translateTargetLanguage,
                            deviceLanguageTags(),
                            noteTranslator.supportedLanguages,
                        ),
                    )
                }
                // The reaction button's tapback bar sends through here.
                val reactionActions = remember {
                    // The account's own custom emoji, for the picker (read only).
                    emojiList.refresh()
                    com.nostrvault.ui.components.ReactionActions(
                        myReactions = feedService.myReactions,
                        defaultReaction = { configStore.config.value.defaultReactionEmoji },
                        pick = { noteId, pick -> feedService.likeNote(noteId, pick.content, emojiTag = pick.custom?.tag()) },
                        palette = emojiPalette.state,
                        library = emojiList.library,
                        refreshLibrary = emojiList::refresh,
                        recordUse = emojiPalette::recordUse,
                        replaceSlot = emojiPalette::replaceSlot,
                    )
                }
                // Every uriHandler.openUri tap goes through the in-app browser's routing first.
                val systemUriHandler = androidx.compose.ui.platform.LocalUriHandler.current
                val uriHandler = remember(systemUriHandler) { com.nostrvault.ui.screens.browser.InAppBrowser.Handler(this@MainActivity, systemUriHandler) }
                CompositionLocalProvider(
                    androidx.compose.ui.platform.LocalUriHandler provides uriHandler,
                    LocalNoteTranslation provides noteTranslation,
                    com.nostrvault.ui.components.LocalReactionActions provides reactionActions,
                    LocalNotificationManager provides notificationManager,
                    com.nostrvault.ui.components.LocalShowZapButton provides walletState.canZap,
                    com.nostrvault.ui.components.LocalHideNostrVaultBadge provides config.hideNostrVaultBadge,
                    com.nostrvault.ui.components.LocalPostStyle provides com.nostrvault.ui.components.PostStyle.from(config.postStyle),
                ) {
                    Surface(
                        modifier = Modifier.fillMaxSize(),
                        color = Surface0,
                    ) {
                        Box(modifier = Modifier.fillMaxSize()) {
                            // Edge-to-edge: the window no longer resizes for the keyboard
                            // (adjustResize is a no-op here), so lift every screen above it
                            // once, here. Screens that add their own imePadding see the
                            // inset already consumed, so nothing is padded twice.
                            Box(modifier = Modifier.fillMaxSize().imePadding()) {
                                NostrVaultNavHost(
                                    isSetupComplete = config.hasCompletedSetup,
                                    configStore = configStore,
                                    feedService = feedService,
                                    nostrService = nostrService,
                                    logStore = logStore,
                                    dmUnreadCount = dmService.totalUnreadCountFlow,
                                    groupsUnread = groupUnread.any,
                                    groupsLive = groupLive.any,
                                    hasNewRelayActivity = RelayForegroundService.hasNewRelayActivity,
                                    accountUnread = accountUnread.state,
                                )
                            }
                            // Full-screen media viewer overlay — lives in the activity window
                            // (not a Dialog) so Picture-in-Picture can capture the video.
                            FullScreenMediaHost()
                            // The lane: every pill, over the media viewer too
                            // (docs/pills.md). Activity that arrives while the
                            // app is open shows here, and the import still
                            // running after setup rides along as ambient.
                            NotificationOverlay(
                                notificationManager = notificationManager,
                                modifier = Modifier.align(Alignment.TopCenter),
                                // The post countdown, then Posting… / Posted.
                                postAction = { com.nostrvault.ui.components.PendingPostBanner(pendingPostManager) },
                            ) {
                                com.nostrvault.setup.ImportRunningPill(
                                    isImporting = relayImportService.isImporting,
                                    statusMessage = relayImportService.importStatusMessage,
                                    hasCompletedSetup = config.hasCompletedSetup,
                                )
                            }
                            // What came in while the app was away: one pill at the bottom, toward the Vault.
                            com.nostrvault.ui.notification.ReturnPill(Modifier.align(Alignment.BottomEnd))
                            // "Switched to <name>" when a Vault line opened as another account.
                            com.nostrvault.ui.components.AccountSwitchFlashLayer(nostrService.profiles)
                            // Tutorial cards, over every screen; only the card takes touches.
                            com.nostrvault.tutorials.TutorialStage(account = { nostrService.activeHexPubkey })
                            // Accounts a later copy or catch-up brought over: asked, never added unasked.
                            com.nostrvault.ui.screens.CopyAccountsAskSheet(copyAccountsSync, enabled = config.hasCompletedSetup)
                            // The account's key went into memory only: say so, never fall back to the config file.
                            val ownerKeyNotSaved by configStore.ownerKeyNotSaved.collectAsState()
                            com.nostrvault.ui.components.OwnerKeyNotSavedDialog(ownerKeyNotSaved)
                        }
                    }
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        handleShareIntent(intent)
        handleDeepLinkIntent(intent)
    }

    /**
     * Route a tap that started (or resumed) the app: a `nostrvault://` link
     * from a widget, a `nostr:` link handed over by another app, or the extras
     * on a notification's PendingIntent.
     *
     * The extras had been set on that intent for a while with nothing reading
     * them, so tapping a mention opened the app wherever it last was. All three
     * sources go through [DeepLinkRouter]; the nav host does the navigating.
     */
    private fun handleDeepLinkIntent(intent: Intent?) {
        if (intent == null) return

        val fromNotification = DeepLinkRouter.fromNotification(
            type = intent.getStringExtra("notif_type"),
            eventId = intent.getStringExtra("notif_event_id"),
            author = intent.getStringExtra("notif_author"),
            npub = intent.getStringExtra("notif_npub"),
            event = intent.getStringExtra(NotificationNote.EVENT_EXTRA),
            target = intent.getStringExtra(NotificationNote.TARGET_EXTRA),
        )
        if (fromNotification != null) {
            // Consumed: a rotation re-delivers the same intent, and without this
            // the app would jump back to the note every time.
            intent.removeExtra("notif_type")
            PendingDeepLink.post(fromNotification)
            return
        }

        if (intent.action != Intent.ACTION_VIEW) return
        val data = intent.data?.toString() ?: return
        // A Share profile link opened before setup is who told them about
        // the app: setup's "Who told you" step starts with that person.
        if (!configStore.config.value.hasCompletedSetup) {
            com.nostrvault.ui.navigation.ProfileWebLink.idFrom(data)?.let { com.nostrvault.setup.ReferrerFollows.prefill = it }
        }
        DeepLinkRouter.fromUri(data, BridgeEntityDecoder)?.let {
            intent.data = null
            PendingDeepLink.post(it)
        }
    }

    /**
     * Setup's one notification question (NotificationAsk): Android 13+ asks
     * for POST_NOTIFICATIONS; older versions, or a permission already given,
     * need no question and switch push on.
     */
    private fun askNotificationsOnce() {
        val needsPermission = Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU
        val granted = !needsPermission || ContextCompat.checkSelfPermission(
            this, Manifest.permission.POST_NOTIFICATIONS,
        ) == PackageManager.PERMISSION_GRANTED
        when (NotificationAsk.next(configStore.config.value, needsPermission, granted)) {
            NotificationAsk.Action.NONE -> Unit
            NotificationAsk.Action.ALLOWED -> configStore.update { NotificationAsk.answered(it, granted = true) }
            NotificationAsk.Action.ASK -> notificationPermissionLauncher.launch(Manifest.permission.POST_NOTIFICATIONS)
        }
    }

    /**
     * Receive image/video shared from another app via the system share sheet and
     * push it to Blossom. Supports single (ACTION_SEND) and multi (ACTION_SEND_MULTIPLE)
     * shares. Uploads run in the app-scoped [MediaUploadManager] with notification
     * feedback, serialized so external signers (Amber) aren't hit concurrently.
     */
    private fun handleShareIntent(intent: Intent?) {
        if (intent == null) return
        val action = intent.action
        if (action != Intent.ACTION_SEND && action != Intent.ACTION_SEND_MULTIPLE) return

        val type = intent.type ?: return
        if (!type.startsWith("image/") && !type.startsWith("video/")) {
            notificationManager.showError("Only images and videos can be uploaded")
            return
        }

        if (!configStore.config.value.hasCompletedSetup) {
            notificationManager.showError("Finish setup before uploading media")
            return
        }

        // IntentCompat, and a filter rather than a cast: a sender can put
        // anything under EXTRA_STREAM (a list of path strings), and the old
        // untyped read cast it to Uri and crashed on API 32 and below.
        val stream: Any? = runCatching {
            when (action) {
                Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
                else -> IntentCompat.getParcelableArrayListExtra(intent, Intent.EXTRA_STREAM, Parcelable::class.java)
            }
        }.getOrNull()
        val shared = sharedStreamUris(stream)
        // Only another app's content: a file:// URI or one of our own providers
        // would have us upload our private files (MediaUploadManager.acceptsShare).
        val uris = shared.filter(mediaUploadManager::acceptsShare)
        if (shared.isNotEmpty() && uris.isEmpty()) {
            notificationManager.showError(MediaUploadManager.REFUSED_MESSAGE)
            return
        }

        if (uris.isEmpty()) return
        uris.forEach { mediaUploadManager.upload(it, contentResolver) }
        notificationManager.showToast(
            if (uris.size == 1) "Uploading to your media servers…" else "Uploading ${uris.size} files to your media servers…"
        )
    }

    // ---- Picture-in-Picture ----

    private val hasPipFeature: Boolean
        get() = packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)

    private fun pipParams(): PictureInPictureParams {
        val builder = PictureInPictureParams.Builder()
        VideoPiPBridge.aspectRatio?.let { builder.setAspectRatio(it) }
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.S) {
            // Swiping home while a full-screen video plays pops it into PiP automatically
            builder.setAutoEnterEnabled(VideoPiPBridge.hasActiveVideo)
        }
        return builder.build()
    }

    private fun refreshPipParams() {
        if (!hasPipFeature) return
        runCatching { setPictureInPictureParams(pipParams()) }
    }

    /** Manual PiP entry, called from the video player's PiP button. */
    fun enterVideoPiP() {
        if (!hasPipFeature || !VideoPiPBridge.hasActiveVideo) return
        runCatching { enterPictureInPictureMode(pipParams()) }
    }

    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        // Pre-Android 12 has no auto-enter param — enter PiP by hand on home-press.
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S &&
            hasPipFeature && VideoPiPBridge.hasActiveVideo
        ) {
            runCatching { enterPictureInPictureMode(pipParams()) }
        }
    }

    override fun onPictureInPictureModeChanged(
        isInPictureInPictureMode: Boolean,
        newConfig: Configuration,
    ) {
        super.onPictureInPictureModeChanged(isInPictureInPictureMode, newConfig)
        VideoPiPBridge.isInPiP.value = isInPictureInPictureMode
        // Leaving PiP while the activity is not visible means the PiP window was
        // closed (not expanded back) — stop playback so audio doesn't continue.
        if (!isInPictureInPictureMode &&
            !lifecycle.currentState.isAtLeast(Lifecycle.State.STARTED)
        ) {
            VideoPiPBridge.pauseActive()
        }
    }

    override fun onStop() {
        super.onStop()
        localNotificationService.appInForeground = false
        // Nothing more is gathered into a return pill nobody can see.
        com.nostrvault.service.ReturnPillManager.endReturn()
        // The absence starts now; the feed on screen counts as seen.
        feedActivityNotifier.onBackground()
        MusicPlayer.setAppInForeground(false)
        // Entering PiP pauses but does not stop the activity, so this only runs on a
        // real background transition: snapshot the feed now; its WebSockets close
        // after a short grace (FeedService.pauseGrace), so a quick return finds them
        // open. The Go relay keeps running via the foreground service.
        if (configStore.config.value.hasCompletedSetup) {
            feedService.pauseFeed()
        }
    }

    override fun onStart() {
        super.onStart()
        // Back from the background (or just launched): what the relay catches
        // up on now is gathered into one bottom pill (ReturnPillManager).
        com.nostrvault.service.ReturnPillManager.beginReturn()
        localNotificationService.appInForeground = true
        feedActivityNotifier.onForeground()
        // A live stream another app's sound paused while we were away carries on.
        MusicPlayer.setAppInForeground(true)
        // Back in the foreground: a sleeping Mac vault may be awake now.
        mediaPostQueue.retryAll("foreground")
        // Restore the snapshot for instant UI, then reconnect in the background.
        if (configStore.config.value.hasCompletedSetup) {
            // An import that ended while we were away couldn't restart the relay.
            if (relayImportService.takeRelayRestartPending() && !configStore.config.value.useExternalRelay) {
                RelayForegroundService.start(this)
            }
            // An import the process was killed in the middle of runs again (ImportResume).
            relayImportService.resumeCutImport()
            feedService.resumeFeed()
            // Start DM listeners once, then catch up from external relays each
            // time the app returns to the foreground.
            dmService.startIfNeeded()
            dmService.syncOnForeground(returned = true)
            // Group sockets that dropped come back now, not at the next backoff step.
            groupService.start()
        }
    }

    override fun onDestroy() {
        super.onDestroy()
        AmberResultBridge.detach()
    }
}

/** At most this long on main for a snapshot read still under way; past it the feed restores as before. */
private const val LAUNCH_SNAPSHOT_WAIT_MS = 200L

/** Lets the main screen draw before Android's notification question covers it. */
private const val NOTIFICATION_ASK_DELAY_MS = 1_000L
