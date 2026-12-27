package com.nostrvault

import android.app.Application
import android.app.NotificationChannel
import android.app.NotificationManager
import android.content.ComponentCallbacks2
import android.util.Log
import coil.ImageLoader
import coil.ImageLoaderFactory
import coil.imageLoader
import com.nostrvault.data.local.ProfileRepository
import com.nostrvault.di.ApplicationScope
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.MediaCacheService
import com.nostrvault.service.ProfilePicturePrefetcher
import com.nostrvault.ui.theme.Motion
import dagger.hilt.android.HiltAndroidApp
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.distinctUntilChanged
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Provider

@HiltAndroidApp
class NostrVaultApp : Application(), ImageLoaderFactory {

    @Inject
    lateinit var imageLoaderProvider: Provider<ImageLoader>

    @Inject
    lateinit var mediaCacheService: MediaCacheService

    @Inject
    lateinit var profilePicturePrefetcher: ProfilePicturePrefetcher

    @Inject
    @ApplicationScope
    lateinit var applicationScope: CoroutineScope

    @Inject
    lateinit var configStore: com.nostrvault.data.local.ConfigStore

    /** Lazy: read only when the tutorial asks whether an NWC wallet is linked. */
    @Inject
    lateinit var walletStatus: dagger.Lazy<com.nostrvault.service.WalletStatus>

    @Inject
    lateinit var shareAccountsPublisher: com.nostrvault.service.shareportal.ShareAccountsPublisher

    @Inject
    lateinit var deletedPostsStore: com.nostrvault.service.deleted.DeletedPostsStore

    @Inject
    lateinit var listWipeWatcher: com.nostrvault.service.ListWipeWatcher

    @Inject
    lateinit var copySettingsSync: com.nostrvault.fips.CopySettingsSync

    @Inject
    lateinit var copyAccountsSync: com.nostrvault.fips.CopyAccountsSync

    @Inject
    lateinit var meshCopyStarter: com.nostrvault.fips.MeshCopyStarter

    @Inject
    lateinit var mediaImportAfterMovingIn: com.nostrvault.service.MediaImportAfterMovingIn

    @Inject
    lateinit var unsentPostWatch: com.nostrvault.service.UnsentPostWatch

    @Inject
    lateinit var autoMirrorOnOpen: com.nostrvault.service.AutoMirrorOnOpen

    @Inject
    lateinit var valueStream: dagger.Lazy<com.nostrvault.service.audio.ValueStreamService>

    @Inject
    lateinit var nsiteHost: dagger.Lazy<com.nostrvault.service.nsitehost.NsiteHost>

    override fun onCreate() {
        com.nostrvault.relay.StartupMarks.mark("app create")
        warmUpOffMain()
        // Signature checks that passed last run are not repeated (VerifiedEvents).
        com.nostrvault.relay.VerifiedEvents.attach(noBackupFilesDir)
        // The saved feed is read while Hilt builds the app, for the first frame.
        com.nostrvault.service.FeedSnapshotPreload.start(this)
        // And the shapes of pictures seen before, so its rows start at their final height.
        com.nostrvault.ui.components.MediaAspectCache.open(cacheDir)
        super.onCreate()
        ProfileRepository.init(this)
        com.nostrvault.service.OwnListEdits.init(this)
        com.nostrvault.data.local.DeletedNotesStore.init(this)
        com.nostrvault.service.deleted.DeletedPostsStore.shared = deletedPostsStore
        com.nostrvault.service.music.MusicPlayer.init(this)
        // Streaming sats (F4): built on the first song or episode, not at launch.
        com.nostrvault.service.music.MusicPlayer.observer = com.nostrvault.service.music.PlaybackObserver.later { valueStream.get() }
        com.nostrvault.ui.screens.music.MusicFeedState.init(this)
        com.nostrvault.ui.screens.audio.AudioTabState.init(this)
        com.nostrvault.data.model.FeedMenuSettings.init(this)
        com.nostrvault.tutorials.TutorialCenter.init(this)
        com.nostrvault.tutorials.TutorialCenter.walletLinked = { walletStatus.get().current().hasWallet }
        com.nostrvault.vaultguide.FillYourVaultCoordinator.init(this)
        Motion.install(this)
        createNotificationChannels()
        // Back from absence: a catch-up round from the relays, on any tab (RT-5).
        val foregroundCatchUp = com.nostrvault.relay.ForegroundCatchUp { com.nostrvault.relay.HavenBridge.requestCatchUp() }
        // The relay pauses its screen-only work while no activity is visible.
        androidx.lifecycle.ProcessLifecycleOwner.get().lifecycle.addObserver(
            com.nostrvault.relay.AppForegroundReporter { on ->
                // Relay sockets park in the background and redial on return.
                com.nostrvault.data.remote.AppOnScreen.set(on)
                if (com.nostrvault.relay.HavenBridge.isLoaded) {
                    runCatching { com.nostrvault.relay.HavenBridge.setAppForeground(on) }
                }
                if (!on) trimGoMemory()
                foregroundCatchUp.onForeground(on)
                // A phone signer is most likely awake again now: ask an unanswered sign at once.
                if (on) com.nostrvault.service.NIP46SignRetries.nudgeAll()
                // A list another app clobbered while we were away (docs/LIST_WIPE_ALARM.md).
                if (on) listWipeWatcher.onForeground()
                // A cut mesh copy resumes, a linked device due one gets a catch-up (Tron, #1784).
                if (on) meshCopyStarter.reconnect()
                // Auto-Mirror on open, not only on the Media tab (Logen 2026-11-11).
                if (on) autoMirrorOnOpen.onForeground()
                // Sites hosted from this phone, if they start with the app.
                if (on) nsiteHost.get().appOpened()
            },
        )
        // GIFs downloaded for "Save to my Blossom" that a crash left behind.
        applicationScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            com.nostrvault.data.gif.GifCache.sweep(cacheDir)
            // Picked backup zips a kill left mid-restore (audit #17).
            com.nostrvault.service.PickedZip.sweep(cacheDir)
            // Upload copies and shared backup zips older than a day that no job holds.
            com.nostrvault.service.CacheSweep.sweep(cacheDir).let { r ->
                if (r.removed > 0) android.util.Log.i("CacheSweep", "removed ${r.removed} leftover cache files (${r.removedBytes} bytes), kept ${r.kept}")
            }
            // Decrypted private copies a crash or a kill left behind.
            com.nostrvault.service.shareportal.PrivateCopyService.clearOpened(this@NostrVaultApp)
        }
        profilePicturePrefetcher.start(applicationScope)
        // Clean mode: the word list off the main thread, the switch kept current.
        applicationScope.launch(kotlinx.coroutines.Dispatchers.Main) {
            kotlinx.coroutines.withContext(kotlinx.coroutines.Dispatchers.IO) { com.nostrvault.util.CleanMode.load(this@NostrVaultApp) }
            configStore.config.collect { com.nostrvault.util.CleanMode.enabled = it.cleanMode }
        }
        // One Import media when the first Moving in finishes.
        mediaImportAfterMovingIn.start()
        autoMirrorOnOpen.start()
        // A post the relay gave up on after 7 days: say which one.
        unsentPostWatch.start()
        // The allowlisted settings file the mesh copy carries and keeps synced (docs/MESH_COPY_V2_CONTRACT.md §5).
        copySettingsSync.start()
        // And the accounts list it carries (§3.4): this device's own kept current, a copy's offered, never added unasked.
        copyAccountsSync.start()
        // And every hour, so a Mac's new trust rank its nudge missed still comes down (MeshRankNudge).
        meshCopyStarter.startHourlyCheck()
        com.nostrvault.fips.CopyFilesSwitch.start(this, configStore, applicationScope)
        // The same when the relay comes up; a stopped relay ends its copy run (the engine keeps the state).
        applicationScope.launch {
            com.nostrvault.relay.RelayForegroundService.relayStatus.collect { st ->
                when (st) {
                    com.nostrvault.relay.RelayForegroundService.RelayStatus.RUNNING -> meshCopyStarter.reconnect()
                    com.nostrvault.relay.RelayForegroundService.RelayStatus.OFFLINE -> meshCopyStarter.relayStopped()
                    else -> Unit
                }
            }
        }
        // The share sheet's "post as" line reads this, never the config with the keys.
        shareAccountsPublisher.start(applicationScope)
        // Widgets hear the relay start and stop, not only its 30 s tick.
        com.nostrvault.widget.WidgetPublisher.watchRelay(this, applicationScope)
        applicationScope.launch {
            configStore.config.collect {
                com.nostrvault.service.LocalBlossomCache.enabled = it.useLocalBlossomCache
                com.nostrvault.service.media.UploadQuality.current = com.nostrvault.service.media.UploadQuality.from(it.uploadQuality)
            }
        }
        // Home-screen icon follows the accent when that is on (IconAccentApply; no-op when already right).
        applicationScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            configStore.config
                .map { it.themeColor }
                .distinctUntilChanged()
                .collect { com.nostrvault.ui.theme.IconAccentApply.apply(this@NostrVaultApp, it) }
        }
    }

    /**
     * Opens the key store and loads the Go library on a background thread
     * while Hilt builds the app's singletons, instead of on main when the
     * first of them asks. Nothing waits for it and nothing changes order:
     * [com.nostrvault.data.local.CredentialStore.init] is synchronized and
     * HavenBridge loads in its class initializer, so a main-thread caller
     * that gets there first, or while this runs, simply waits for the one
     * open or load to finish, the same as before. The config is still read
     * on main (MainActivity.onCreate) before anything is drawn or saved.
     *
     * The Go environment is set here on main first: setenv is not safe while
     * other threads run, so the warm-up thread only loads. The library load
     * is not wrapped in runCatching: if HavenBridge's initializer throws,
     * the crash report keeps that cause instead of the bare
     * NoClassDefFoundError main would hit later.
     */
    private fun warmUpOffMain() {
        com.nostrvault.relay.GoRuntimeEnv.ensure()
        Thread({
            runCatching { com.nostrvault.data.local.CredentialStore.init(this) }
            com.nostrvault.relay.HavenBridge.isLoaded
            com.nostrvault.relay.StartupMarks.mark("go loaded")
        }, "nv-startup-warmup").start()
        // The relay clients' TLS context and OkHttp clients read every system
        // CA once per process; the first connect() (a ViewModel, on main)
        // used to pay it (launch/background perf review 2026-11-28 #4).
        Thread({
            runCatching {
                com.nostrvault.data.remote.WebSocketClient.sharedLocalhostClient
                com.nostrvault.data.remote.WebSocketClient.sharedClient
            }
        }, "nv-tls-warmup").start()
    }

    override fun newImageLoader(): ImageLoader = imageLoaderProvider.get()

    @Suppress("DEPRECATION")
    override fun onTrimMemory(level: Int) {
        super.onTrimMemory(level)
        // The feed's lists: tab copies on background, notes and replies under pressure.
        com.nostrvault.service.FeedMemoryTrim.onTrimMemory(level)
        when {
            level >= ComponentCallbacks2.TRIM_MEMORY_COMPLETE -> {
                Log.w("NostrVaultApp", "Critical memory pressure (level=$level), evicting all caches")
                mediaCacheService.evictMemoryCaches()
                imageLoader.memoryCache?.clear()
                trimGoMemory()
            }
            level >= ComponentCallbacks2.TRIM_MEMORY_MODERATE -> {
                Log.w("NostrVaultApp", "Moderate memory pressure (level=$level), trimming caches")
                trimGoMemory()
                mediaCacheService.trimMemoryCaches()
                // Proportional eviction instead of full clear — preserves hot avatars
                imageLoader.memoryCache?.trimMemory(level)
            }
            level >= ComponentCallbacks2.TRIM_MEMORY_BACKGROUND -> {
                // Intentionally no-op for Coil. On 3GB devices Android sends this
                // callback frequently on app switch. Preserving the memory cache
                // across brief backgrounding prevents avatar reload flash on return.
                Log.d("NostrVaultApp", "Background memory pressure (level=$level), preserving Coil cache")
            }
        }
    }

    /** The relay's free Go memory back to the system, off the main thread ([HavenBridge.trimMemory]). */
    private fun trimGoMemory() {
        if (!com.nostrvault.relay.HavenBridge.isLoaded) return
        applicationScope.launch(kotlinx.coroutines.Dispatchers.IO) {
            runCatching { com.nostrvault.relay.HavenBridge.trimMemory() }
        }
    }

    private fun createNotificationChannels() {
        val relayChannel = NotificationChannel(
            RelayForegroundService.CHANNEL_ID,
            getString(R.string.relay_notification_channel),
            NotificationManager.IMPORTANCE_LOW,
        ).apply {
            description = "Keeps your vault running in the background"
            setShowBadge(false)
        }

        val notificationManager = getSystemService(NotificationManager::class.java)
        notificationManager.createNotificationChannel(relayChannel)
    }
}
