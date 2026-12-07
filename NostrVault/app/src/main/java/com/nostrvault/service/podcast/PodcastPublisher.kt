package com.nostrvault.service.podcast

import android.content.Context
import com.nostrvault.data.audio.MusicTrackBuilder
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.podcast.AudioEventTemplate
import com.nostrvault.data.podcast.PodcastDiscoveryEvent
import com.nostrvault.data.podcast.PodcastDiscoveryKind
import com.nostrvault.data.podcast.PodcastEventBuilder
import com.nostrvault.data.podcast.PodcastHostClaims
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.data.podcast.ShowSigner
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import javax.inject.Inject
import javax.inject.Singleton

/**
 * Signs and sends what [PodcastEventBuilder] and [MusicTrackBuilder] make (F4 design §1b-§1d). Show events are signed
 * by the show key through [ShowSigner] (which refuses 0/54/10154 until the key has a safe copy, Tron M2), or by the
 * owner for an "as me" show; the owner's lists and songs by the owner. Everything goes to this phone's Vault and the
 * owner's write relays. Apple twin `PodcastPublisher.swift`.
 */
@Singleton
class PodcastPublisher @Inject constructor(
    @ApplicationContext context: Context,
    private val nostrService: NostrService,
    private val configStore: ConfigStore,
    private val showSigner: ShowSigner,
) {
    private val asMePrefs = context.applicationContext.getSharedPreferences("nv_podcast_as_me", Context.MODE_PRIVATE)

    sealed class PublishError(message: String) : Exception(message) {
        class Show(val cause0: ShowSigner.SignError) : PublishError(cause0.message ?: "the show key refused")
        class Owner : PublishError("Couldn't sign with this account.")
        class AccountChanged : PublishError("The account changed. Nothing was sent.")
        /** The owner's current list couldn't be read, so it wasn't rewritten. */
        class ListUnread : PublishError("Couldn't read your list of shows from your relays. Nothing was sent.")
        /** "As me" asked for, but the account already has a 10154. */
        class AsMeTaken : PublishError("Your account already is a show.")
        /** No relay took the show-key event that matters, so it isn't out (nothing listed, the draft stays). */
        class NotOnRelays : PublishError("No relay took it.")
    }

    /**
     * A new or edited show, then the owner's 10064 and 10164 with the show added to what's already there. A show key
     * signs its 10154, kind 0, 10002 and 10063. "As me" ([showKey] is the owner) signs only the 10154 with the
     * owner's own signer, and a new one is refused when the account already has a 10154.
     */
    suspend fun publishShow(
        show: PodcastEventBuilder.Show,
        showKey: String,
        servers: List<String>,
        isNew: Boolean = false,
    ): List<NostrEvent> {
        val owner = show.owner.lowercase()
        // Read the owner's list first: nothing goes out if it can't be read.
        val current = currentOwnerList(owner)
        val asMe = ShowPublishFlow.isAsMe(showKey, owner)
        val signer = if (asMe) ShowPublishFlow.Signer.AS_ME else ShowPublishFlow.Signer.OWN_KEY
        val templates = ShowPublishFlow.showTemplates(show, signer, showRelays(), servers)
        val sent = ArrayList<NostrEvent>()
        if (asMe) {
            if (isNew && asMeSlot(owner) != ShowPublishFlow.AsMeSlot.FREE) throw PublishError.AsMeTaken()
            for (t in templates) sent += signAsOwner(t, owner)
            markAsMe(owner)
        } else {
            for (t in templates) sent += signAsShow(t, showKey, owner)
            // The show must be on a relay before the owner lists it and the app says it's out.
            sendShowEvents(sent, required = PodcastDiscoveryKind.NATIVE_SHOW)
        }
        sent += publishOwnerLists(PodcastEventBuilder.adding(showKey, current), owner)
        return sent
    }

    /**
     * The relays a show-key show names in its public 10002: the broadcast relays only. [HavenConfig.writeRelays] puts
     * every Desktop Vault first, and those hosts must never be published (Tron 3.3.3 must-fix).
     */
    private fun showRelays(): List<String> =
        ShowPublishFlow.showRelayListRelays(configStore.config.value.blastrRelays)

    /** Takes [showKey] off the owner's 10064/10164. Nothing is deleted and the key stays (Tron S6). */
    suspend fun removeShow(showKey: String, owner: String): List<NostrEvent> {
        val current = currentOwnerList(owner.lowercase())
        return publishOwnerLists(ShowPublishFlow.removing(showKey, current), owner.lowercase())
    }

    /** Whether [owner] already has a 10154 of its own ("as me" show). */
    suspend fun asMeSlot(owner: String): ShowPublishFlow.AsMeSlot {
        val found = nostrService.lookupNewestReplaceable(
            PodcastDiscoveryKind.NATIVE_SHOW, owner.lowercase(), configStore.config.value.readRelays,
        )
        val slot = ShowPublishFlow.asMeSlot(found.event != null, found.answered)
        if (slot == ShowPublishFlow.AsMeSlot.TAKEN) markAsMe(owner)
        return slot
    }

    /** This phone knows [owner] is an "as me" show. Only a hint; the relay check decides the choice. */
    fun hasAsMe(owner: String): Boolean = owner.isNotEmpty() && asMePrefs.getBoolean(owner.lowercase(), false)

    private fun markAsMe(owner: String) {
        if (owner.isNotEmpty()) asMePrefs.edit().putBoolean(owner.lowercase(), true).apply()
    }

    /**
     * The owner's newest authored-podcasts list across 10064 and 10164. Throws when no relay answered: writing a list
     * we couldn't read would drop the shows already on it (they are replaceable).
     */
    suspend fun currentOwnerList(owner: String): List<String> {
        val read = configStore.config.value.readRelays
        val lists = HashMap<String, PodcastDiscoveryEvent>()
        var answered = 0
        for (kind in PodcastHostClaims.OWNER_LIST_KINDS) {
            val found = nostrService.lookupNewestReplaceable(kind, owner, read)
            answered += found.answered
            found.event?.let { e ->
                PodcastHostClaims.keep(lists, PodcastDiscoveryEvent(e.id, e.pubkey, e.createdAt, e.kind, e.tags, e.content))
            }
        }
        if (answered == 0) throw PublishError.ListUnread()
        return PodcastHostClaims.listedShows(lists[owner.lowercase()]).sorted()
    }

    /** One episode (kind 54). An edit is a new 54 with the same item guid. "As me" shows sign with the owner. */
    suspend fun publishEpisode(episode: PodcastEventBuilder.Episode, showKey: String, owner: String): NostrEvent {
        val t = PodcastEventBuilder.episode(episode)
        if (ShowPublishFlow.isAsMe(showKey, owner)) return signAsOwner(t, owner.lowercase())
        return signAsShow(t, showKey, owner).also { sendShowEvents(listOf(it), required = it.kind) }
    }

    /** A song (36787) under the owner's own npub. */
    suspend fun publishSong(song: MusicTrackBuilder.Song, owner: String): NostrEvent =
        signAsOwner(MusicTrackBuilder.song(song), owner.lowercase()).also { ev ->
            // Shown in the Music tab right away (Music tab check 2026-12-07).
            com.nostrvault.service.audio.NostrTrack.parse(ev.kind, ev.id, ev.pubkey, ev.createdAt, ev.tags)
                ?.let(com.nostrvault.service.audio.PublishedSongs::add)
        }

    /** The owner's authored-podcasts list, written under 10064 and 10164. */
    suspend fun publishOwnerLists(shows: List<String>, owner: String): List<NostrEvent> =
        PodcastEventBuilder.ownerLists(shows).map { signAsOwner(it, owner) }

    /**
     * Signs with the owner's own signer (local, Amber or bunker) and posts, only while [owner] is still the active
     * account. Literal kinds only: UserListSignGuardTest flags a signer whose kind is a variable, and none of these
     * is one of the user's guarded lists.
     */
    private suspend fun signAsOwner(t: AudioEventTemplate, owner: String): NostrEvent {
        val lock = nostrService.lockPostingAccount()
        if (lock.hex.lowercase() != owner) throw PublishError.AccountChanged()
        val event = try {
            when (t.kind) {
                10064 -> nostrService.signEventAsync(kind = 10064, content = t.content, tags = t.tags, lockedTo = lock)
                10164 -> nostrService.signEventAsync(kind = 10164, content = t.content, tags = t.tags, lockedTo = lock)
                10154 -> nostrService.signEventAsync(kind = 10154, content = t.content, tags = t.tags, lockedTo = lock)
                54 -> nostrService.signEventAsync(kind = 54, content = t.content, tags = t.tags, lockedTo = lock)
                36787 -> nostrService.signEventAsync(kind = 36787, content = t.content, tags = t.tags, lockedTo = lock)
                else -> null
            }?.also { nostrService.requireStillPostingAs(lock, it.pubkey) }
        } catch (e: CancellationException) {
            throw e
        } catch (_: Exception) {
            null
        } ?: throw PublishError.Owner()
        if (event.pubkey.lowercase() != owner) throw PublishError.AccountChanged()
        nostrService.postEvent(event)
        return event
    }

    private fun signAsShow(t: AudioEventTemplate, show: String, owner: String): NostrEvent = try {
        showSigner.sign(t.kind, t.content, t.tags, show, owner)
    } catch (e: ShowSigner.SignError) {
        throw PublishError.Show(e)
    }

    /**
     * Show-signed events: this phone's Vault plus the owner's write relays, waiting for each relay's `OK`. The show
     * has no relay list of its own until its 10002 is out, so the owner's are named here rather than left to an
     * outbox lookup. Throws [PublishError.NotOnRelays] unless a relay took the [required] kind.
     */
    private suspend fun sendShowEvents(events: List<NostrEvent>, required: Int) {
        val relays = ShowPublishFlow.okRelays(configStore.config.value.writeRelays)
        val taken = coroutineScope {
            events.map { e ->
                nostrService.postEvent(e)
                async { e.kind to relays.map { url -> async { nostrService.publishAwaitingOk(e, url, OK_WAIT_MS).first } }.awaitAll().count { it } }
            }.awaitAll()
        }
        if (!ShowPublishFlow.landed(taken, required)) throw PublishError.NotOnRelays()
    }

    private companion object {
        const val OK_WAIT_MS = 10_000L
    }
}
