package com.nostrvault.service.nsitehost

import android.content.Context
import android.os.PowerManager
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.di.ApplicationScope
import com.nostrvault.relay.RelayForegroundService
import com.nostrvault.service.BlossomService
import com.nostrvault.service.NostrService
import dagger.Module
import dagger.Provides
import dagger.hilt.InstallIn
import dagger.hilt.android.qualifiers.ApplicationContext
import dagger.hilt.components.SingletonComponent
import java.io.File
import javax.inject.Singleton
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.SharingStarted
import kotlinx.coroutines.flow.combine
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.stateIn

@Module
@InstallIn(SingletonComponent::class)
object NsiteHostModule {
    @Provides
    @Singleton
    fun provideNsiteHost(
        @ApplicationContext context: Context,
        @ApplicationScope scope: CoroutineScope,
        config: ConfigStore,
        nostr: NostrService,
        blossom: BlossomService,
    ): NsiteHost {
        val node = FipsNodeLink(context, scope)
        val host = NsiteHost(
            node = node,
            vault = LiveNsiteVault(context.cacheDir, config, nostr, blossom),
            file = NsiteBookFile(File(context.filesDir, "nsite_host_sites.json")),
            account = { nostr.npubToHex(config.config.value.activeOrOwnerNpub())?.lowercase().orEmpty() },
            vaultOn = RelayForegroundService.relayStatus.map { it != RelayForegroundService.RelayStatus.OFFLINE }
                .stateIn(scope, SharingStarted.Eagerly, false),
            scope = scope,
            keepAwake = NsiteWakeLock(context)::hold,
            vaultUp = combine(RelayForegroundService.relayStatus, config.config) { status, c -> isUp(status, c.useExternalRelay) }
                .stateIn(scope, SharingStarted.Eagerly, false),
        )
        node.onLost = host::look
        return host
    }

    /** Whether the Vault answers: this phone's once it has started, a relay set in its place at any time. */
    internal fun isUp(status: RelayForegroundService.RelayStatus, externalRelay: Boolean): Boolean =
        externalRelay || status == RelayForegroundService.RelayStatus.RUNNING
}

/**
 * Keeps the processor on while a site is up; asleep, the phone answers no visitor. Held for a few minutes at a time
 * and renewed at every look, so it ends by itself if hosting ever stops without saying so.
 */
private class NsiteWakeLock(context: Context) {
    private val lock = (context.getSystemService(Context.POWER_SERVICE) as PowerManager)
        .newWakeLock(PowerManager.PARTIAL_WAKE_LOCK, "nostrvault:nsite-host").apply { setReferenceCounted(false) }

    @Synchronized
    fun hold(on: Boolean) {
        if (on) lock.acquire(HOLD_MS) else if (lock.isHeld) lock.release()
    }

    private companion object {
        const val HOLD_MS = 5 * 60_000L
    }
}
