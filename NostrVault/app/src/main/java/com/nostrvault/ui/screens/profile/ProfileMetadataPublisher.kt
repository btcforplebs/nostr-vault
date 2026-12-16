package com.nostrvault.ui.screens.profile

import com.nostrvault.data.model.FeedProfile
import com.nostrvault.data.model.PostingAccount
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.NostrService
import com.nostrvault.service.ProfileIndexers
import com.nostrvault.ui.notification.ErrorStyle
import com.nostrvault.ui.notification.NotificationManager
import com.nostrvault.util.SecretKeyLeakException
import kotlinx.serialization.json.JsonPrimitive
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
        // A secret key in a field or tag the form doesn't show is left out, and the user told where.
        val stripped = ProfileSecretKeyStrip.strip(
            ProfileMetadataMerge.merge(ProfileMetadataMerge.parseContent(lookup.event?.content), initial, edited),
            lookup.event?.tags.orEmpty(),
        )
        val merged = stripped.content
        // A bunker timeout, an Amber rejection or a switch away from [lock]
        // throws; uncaught here it crashed the app.
        val event = try {
            // The tags go too: NIP-39 `i` identities and NIP-30 emoji set
            // in other clients would be dropped by an empty list.
            nostrService.signEventAsync(kind = 0, content = merged.toString(), tags = stripped.tags, lockedTo = lock)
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
        nostrService.postProfile(event, onBroadcastOutcome = { outcome ->
            if (outcome == BroadcastTally.Outcome.REFUSED) onRefused()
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
        return ProfileMetadataMerge.profile(existing, merged).copy(
            lud06 = (merged["lud06"] as? JsonPrimitive)?.takeIf { it.isString }?.content,
            createdAt = event.createdAt,
        )
    }
}
