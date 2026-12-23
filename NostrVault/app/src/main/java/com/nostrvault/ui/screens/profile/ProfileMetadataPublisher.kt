package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.ProfileIndexers
import com.nostrvault.ui.notification.ErrorStyle
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.util.SecretKeyLeakException
import kotlinx.coroutines.sync.Mutex
import kotlinx.coroutines.sync.withLock
import kotlinx.serialization.json.JsonPrimitive
import java.util.concurrent.ConcurrentHashMap
import javax.inject.Inject
import javax.inject.Singleton
import kotlin.coroutines.cancellation.CancellationException

/**
 * Publishes your own kind 0 with only some fields changed, merged over the
 * newest profile on the relays. Edit Profile's Save uses it; so does Wallet's
 * "Use it" for the wallet link's lightning address. Apple twin:
 * `ProfileEditView.publish`.
 */
@Singleton
class ProfileMetadataPublisher @Inject constructor(
    private val nostrService: NostrService,
    private val notificationManager: NotificationManager,
) {
    /** One save at a time: two built on one base lose the first. */
    private val mutex = Mutex()

    /**
     * Each account's (hex) newest kind 0 signed here, on its way and accepted. The relays can still answer with the
     * one before it, and a save built on that took the last save's changes back.
     */
    private val sent = ConcurrentHashMap<String, NostrEvent>()
    private val accepted = ConcurrentHashMap<String, NostrEvent>()

    /** Publishes the changed fields as a new kind 0; the profile it describes, or null if nothing was published. */
    suspend fun publish(
        existing: FeedProfile,
        initial: Map<String, String>,
        edited: Map<String, String>,
        lock: PostingAccount.Lock,
        /** Runs later if every relay turns the profile down or never answers. */
        onRefused: () -> Unit,
        /** Runs when the merged profile holds a secret key, so nothing was signed. */
        onSecretKey: () -> Unit,
        /** Runs once a relay has it, with the profile it describes. */
        onAccepted: (FeedProfile) -> Unit = {},
    ): FeedProfile? = mutex.withLock {
        publishNow(existing, initial, edited, lock, onRefused, onSecretKey, onAccepted)
    }

    private suspend fun publishNow(
        existing: FeedProfile,
        initial: Map<String, String>,
        edited: Map<String, String>,
        lock: PostingAccount.Lock,
        onRefused: () -> Unit,
        onSecretKey: () -> Unit,
        onAccepted: (FeedProfile) -> Unit,
    ): FeedProfile? {
        // A kind 0 replaces the whole profile. Start from the newest one on
        // the relays so lud06 and every key this form doesn't show
        // survive; if it can't be fetched, publishing would wipe them, so
        // don't (same rule as the follow list, #180).
        val pubkey = existing.pubkey
        val alsoAsk = ProfileIndexers.lookupRelays(
            nostrService.outboxRelays.value[pubkey].orEmpty() + nostrService.relayLists.value[pubkey].orEmpty())
        val lookup = nostrService.lookupNewestReplaceable(0, pubkey, alsoAsk)
        if (lookup.event == null && !lookup.confirmedNone) return null
        val base = listOfNotNull(sent[pubkey], accepted[pubkey], lookup.event).maxByOrNull { it.createdAt }
        // A secret key in a field or tag the form doesn't show is left out, and the user told where.
        val stripped = ProfileSecretKeyStrip.strip(
            ProfileMetadataMerge.merge(ProfileMetadataMerge.parseContent(base?.content), initial, edited),
            base?.tags.orEmpty(),
        )
        val merged = stripped.content
        // A bunker timeout, an Amber rejection or a switch away from [lock]
        // throws; uncaught here it crashed the app.
        val event = try {
            // The tags go too: NIP-39 `i` identities and NIP-30 emoji set
            // in other clients would be dropped by an empty list.
            nostrService.signEventAsync(kind = 0, content = merged.toString(), tags = stripped.tags, lockedTo = lock,
                // Two in one second tie, and relays may keep the older.
                notBefore = base?.let { it.createdAt + 1 } ?: 0)
        } catch (e: CancellationException) {
            throw e
        } catch (e: SecretKeyLeakException) {
            onSecretKey()
            null
        } catch (e: Exception) {
            null
        } ?: return null
        // The signer's word is not taken for whose key it used: a kind 0
        // under any other key would replace that account's profile.
        if (!ProfileEditGuard.maySign(signer = event.pubkey, editedProfile = pubkey, formAccount = lock.hex)) return null
        val published = ProfileMetadataMerge.profile(existing, merged).copy(
            lud06 = (merged["lud06"] as? JsonPrimitive)?.takeIf { it.isString }?.content,
            createdAt = event.createdAt,
        )
        sent[pubkey] = event
        nostrService.postProfile(event, onBroadcastOutcome = { outcome ->
            if (outcome == BroadcastTally.Outcome.REFUSED) {
                sent.remove(pubkey, event)
                onRefused()
            } else {
                accepted.merge(pubkey, event) { a, b -> if (b.createdAt >= a.createdAt) b else a }
                onAccepted(published)
            }
        }, onReach = { accepted ->
            // Where it landed; fewer than 2 relays means others may keep the old one.
            val reach = ProfileIndexers.reach(accepted)
            if (reach.thin) notificationManager.showError(reach.message, ErrorStyle.WARNING)
            else notificationManager.showToast(reach.message)
        })
        // The relay list too, so a client asking an indexer finds where this profile lives.
        nostrService.sendRelayListToIndexers(pubkey)
        if (stripped.removed.isNotEmpty()) {
            notificationManager.showError(ProfileSecretKeyStrip.message(stripped.removed), ErrorStyle.WARNING)
        }
        return published
    }
}
