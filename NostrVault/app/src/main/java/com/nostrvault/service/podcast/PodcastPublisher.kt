package com.nostrvault.service.podcast

import android.content.Context
import com.nostrvault.data.audio.MusicTrackBuilder
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.podcast.AudioEventTemplate
import com.nostrvault.data.podcast.EpisodeAttempt
import com.nostrvault.data.podcast.PodcastDiscoveryEvent
import com.nostrvault.data.podcast.PodcastDiscoveryKind
import com.nostrvault.data.podcast.PodcastEventBuilder
import com.nostrvault.data.podcast.PodcastHostClaims
import com.nostrvault.data.podcast.PodcastShowEdit
import com.nostrvault.data.podcast.ShowFields
import com.nostrvault.data.podcast.ShowPublishFlow
import com.nostrvault.data.podcast.ShowSigner
import com.nostrvault.relay.RelayDraft
import com.nostrvault.service.ListMerge
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.ownRelaysOf
import com.nostrvault.service.postOnceTaken
import dagger.hilt.android.qualifiers.ApplicationContext
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.async
import kotlinx.coroutines.awaitAll
import kotlinx.coroutines.coroutineScope
import kotlinx.coroutines.withContext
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
        /** The show as it is out now couldn't be read, so it wasn't rewritten. */
        class ShowUnread : PublishError("Couldn't read this show from your relays. Nothing was sent.")
        /** "As me" asked for, but the account already has a 10154. */
        class AsMeTaken : PublishError("Your account already is a show.")
        /** No relay took the show-key event that matters, so it isn't out (nothing listed, the draft stays). */
        class NotOnRelays : PublishError("No relay took it.")
    }

    /**
     * A new or edited show, then the owner's 10064 and 10164 with the show added to what's already there. A show key
     * signs its 10154, kind 0, 10002 and 10063. "As me" ([showKey] is the owner) signs only the 10154 with the
     * owner's own signer, and a new one is refused when the account already has a 10154.
     *
     * An [edit] changes only what the person changed on the show as it is out now ([editTemplates]).
     */
    suspend fun publishShow(
        show: PodcastEventBuilder.Show,
        showKey: String,
        servers: List<String>,
        isNew: Boolean = false,
        edit: PodcastShowEdit.Opened? = null,
    ): List<NostrEvent> {
        val owner = show.owner.lowercase()
        // Read the owner's list first: nothing goes out if it can't be read and has to change.
        val list = ownerList(owner)
        val asMe = ShowPublishFlow.isAsMe(showKey, owner)
        val signer = if (asMe) ShowPublishFlow.Signer.AS_ME else ShowPublishFlow.Signer.OWN_KEY
        val relays = edit?.let { relaysOf(showKey) ?: throw PublishError.ShowUnread() }
        val out = edit?.let { currentShow(showKey, it, relays!!) }
        val templates = if (relays == null || out == null) {
            ShowPublishFlow.showTemplates(show, signer, showRelays(), servers).map { Dated(it) }
        } else {
            editTemplates(out, edit.was, show, showKey, asMe, servers, relays)
        }
        // An edit of a show already on the owner's list leaves that list alone.
        val listIt = out == null || showKey.lowercase() !in list.shows
        if (listIt && !list.known) throw PublishError.ListUnread()
        val sent = ArrayList<NostrEvent>()
        if (asMe) {
            if (isNew) when (asMeSlot(owner)) {
                ShowPublishFlow.AsMeSlot.FREE -> Unit
                ShowPublishFlow.AsMeSlot.TAKEN -> throw PublishError.AsMeTaken()
                ShowPublishFlow.AsMeSlot.UNKNOWN -> throw PublishError.ShowUnread()
            }
            for (t in templates) sent += signAsOwner(t.template, owner, t.notBefore)
            markAsMe(owner)
        } else {
            for (t in templates) sent += signAsShow(t.template, showKey, owner, t.notBefore)
            // The show must be on a relay before the owner lists it and the app says it's out.
            sendShowEvents(sent, required = PodcastDiscoveryKind.NATIVE_SHOW)
        }
        if (listIt) sent += publishOwnerLists(PodcastEventBuilder.adding(showKey, list.shows), owner, list.notBefore)
        return sent
    }

    /** An event to sign, dated after the copy it replaces: relays keep the newer of the two. */
    private class Dated(val template: AudioEventTemplate, val notBefore: Long = 0)

    /**
     * What editing a show signs: the 10154 with the changes, the show's kind 0 when they touch it, and whichever of
     * its other events it doesn't have at all. A relay or server list that is out is never rewritten.
     */
    private suspend fun editTemplates(
        out: PodcastDiscoveryEvent, was: ShowFields, show: PodcastEventBuilder.Show, showKey: String, asMe: Boolean,
        servers: List<String>, relays: ShowRelays,
    ): List<Dated> {
        val now = PodcastShowEdit.fields(show)
        val edited = Dated(PodcastShowEdit.show(out, was, now), out.createdAt + 1)
        if (asMe) return listOf(edited)
        val others = ShowPublishFlow.showTemplates(show, ShowPublishFlow.Signer.OWN_KEY, showRelays(), servers).drop(1)
        return listOf(edited) + coroutineScope {
            others.map { fresh ->
                async {
                    val read = read(fresh.kind, showKey, relays)
                    val event = read.event
                    when {
                        event == null -> Dated(fresh).takeIf { read.known && !(fresh.kind == 10002 && relays.listed) }
                        fresh.kind == 0 -> PodcastShowEdit.profile(event.content, event.tags, was, now)?.let {
                            if (!read.known) throw PublishError.ShowUnread()
                            Dated(it, event.createdAt + 1)
                        }
                        else -> null
                    }
                }
            }.awaitAll().filterNotNull()
        }
    }

    /** The relays that hold a show's events. [listed]: they come from its own relay list. */
    private class ShowRelays(val own: List<String>, val listed: Boolean)

    /** One of a show's events as its [own] relays have it. */
    class ShowRead(val event: NostrEvent?, val ahead: Boolean, private val own: List<String>, private val answeredBy: Set<String>) {
        /** [event] is the newest copy, or there is none: the rule every user list is edited by ([ListMerge.unknownWhy]). */
        val known: Boolean get() = known(found = event != null)

        /** Most of the relays answered: enough to edit a copy this phone holds, or to finish a show it never sent. */
        val mostAnswered: Boolean get() = known(found = true)

        private fun known(found: Boolean) = ListMerge.unknownWhy(own, answeredBy, found, ahead) == null
    }

    /** The show's 10154 as its relays have it, for the editor to open. Null when its relays aren't known. */
    suspend fun readShow(showKey: String): ShowRead? = relaysOf(showKey)?.let { read(PodcastDiscoveryKind.NATIVE_SHOW, showKey, it) }

    /**
     * The write relays of the show's own relay list (the owner's for an "as me" show). A show with none is where this
     * app sends shows. Null when there is a list and it can't be read.
     */
    private suspend fun relaysOf(showKey: String): ShowRelays? {
        val key = showKey.lowercase()
        val own = nostrService.ownListRelays(key)
        if (own.isNotEmpty()) return ShowRelays(own, listed = true)
        val sent = showRelays()
        val list = read(10002, key, ShowRelays(sent, listed = false))
        val write = list.event?.tags.orEmpty().filter { it.size >= 2 && it[0] == "r" && it.getOrNull(2) != "read" }.map { it[1] }
        if (list.event == null && list.ahead) return null
        return ShowRelays(ownRelaysOf(write).ifEmpty { sent }, listed = list.event != null)
    }

    private suspend fun read(kind: Int, showKey: String, relays: ShowRelays): ShowRead {
        val config = configStore.config.value
        val ask = relays.own + config.readRelays + config.writeRelays + INDEXERS
        val found = nostrService.lookupNewestReplaceable(kind, showKey.lowercase(), ask.distinct())
        return ShowRead(found.event, found.ahead, relays.own, found.answeredBy)
    }

    /** The newest copy of the show being edited, or null when it was never out. Throws when that can't be told. */
    private suspend fun currentShow(showKey: String, edit: PodcastShowEdit.Opened, relays: ShowRelays): PodcastDiscoveryEvent? {
        val read = read(PodcastDiscoveryKind.NATIVE_SHOW, showKey, relays)
        val newest = listOfNotNull(edit.event, read.event?.let(::discovered)).maxByOrNull { it.createdAt }
        if (!read.mostAnswered || (newest == null && (edit.was.isOut || read.ahead))) throw PublishError.ShowUnread()
        return newest
    }

    /**
     * The relays a show-key show names in its public 10002: the broadcast relays only. [HavenConfig.writeRelays] puts
     * every Desktop Vault first, and those hosts must never be published (Tron 3.3.3 must-fix).
     */
    private fun showRelays(): List<String> =
        ShowPublishFlow.showRelayListRelays(configStore.config.value.blastrRelays)

    /** Takes [showKey] off the owner's 10064/10164. Nothing is deleted and the key stays (Tron S6). */
    suspend fun removeShow(showKey: String, owner: String): List<NostrEvent> {
        val list = ownerList(owner.lowercase())
        if (!list.known) throw PublishError.ListUnread()
        return publishOwnerLists(ShowPublishFlow.removing(showKey, list.shows), owner.lowercase(), list.notBefore)
    }

    /**
     * Whether [owner] already has a 10154 of its own ("as me" show). One copy is enough to say yes; "no" takes every
     * one of the owner's relays, since a new show would replace the one a silent relay holds.
     */
    suspend fun asMeSlot(owner: String): ShowPublishFlow.AsMeSlot {
        val read = readShow(owner)
        val slot = ShowPublishFlow.asMeSlot(read?.event != null, read?.known == true)
        if (slot == ShowPublishFlow.AsMeSlot.TAKEN) markAsMe(owner)
        return slot
    }

    /** This phone knows [owner] is an "as me" show. Only a hint; the relay check decides the choice. */
    fun hasAsMe(owner: String): Boolean = owner.isNotEmpty() && asMePrefs.getBoolean(owner.lowercase(), false)

    private fun markAsMe(owner: String) {
        if (owner.isNotEmpty()) asMePrefs.edit().putBoolean(owner.lowercase(), true).apply()
    }

    /** The shows the owner's list names. Written only when [known], and dated [notBefore] at the earliest. */
    private class OwnerList(val shows: List<String>, val known: Boolean, val notBefore: Long)

    /**
     * The owner's newest authored-podcasts list across 10064 and 10164. Writing one that isn't the newest, or a first
     * one while a silent relay has another, would drop the shows already on it (they are replaceable).
     */
    private suspend fun ownerList(owner: String): OwnerList {
        val relays = relaysOf(owner) ?: return OwnerList(emptyList(), known = false, notBefore = 0)
        val reads = PodcastHostClaims.OWNER_LIST_KINDS.map { read(it, owner, relays) }
        val newest = PodcastHostClaims.ownerLists(reads.mapNotNull { it.event?.let(::discovered) })[owner]
        val known = reads.all { if (newest != null) it.mostAnswered else it.known }
        return OwnerList(PodcastHostClaims.listedShows(newest).sorted(), known, newest?.createdAt?.plus(1) ?: 0)
    }

    /**
     * One new episode (kind 54), signed by the show key or, for an "as me" show, by the owner. Returns once a relay
     * took it, else throws [PublishError.NotOnRelays]. [attempt] is the form's: trying again never makes a second one.
     */
    suspend fun publishEpisode(episode: PodcastEventBuilder.Episode, showKey: String, owner: String, attempt: EpisodeAttempt) {
        val o = owner.lowercase()
        val before = attempt.sent
        // Never another account's relays with this account's episode.
        if (before != null && (before.owner != o || nostrService.activeHexPubkey.lowercase() != o)) throw PublishError.AccountChanged()
        val event = when (attempt.nextTry(episode, showKey)) {
            EpisodeAttempt.NextTry.RESEND -> before!!.event
            EpisodeAttempt.NextTry.SIGN -> signEpisode(PodcastEventBuilder.episode(episode), showKey, o)
            EpisodeAttempt.NextTry.REPLACE -> {
                val takeBack = AudioEventTemplate(5, "", EpisodeAttempt.takeBackTags(before!!.event.id))
                sendEpisode(signEpisode(takeBack, before.show, o), before.show, o)
                attempt.sent = null
                signEpisode(PodcastEventBuilder.episode(episode), showKey, o)
            }
        }
        if (attempt.sent == null) attempt.sent = EpisodeAttempt.Sent(event, episode, showKey, o)
        sendEpisode(event, showKey, o)
    }

    private suspend fun signEpisode(t: AudioEventTemplate, showKey: String, owner: String): NostrEvent =
        if (ShowPublishFlow.isAsMe(showKey, owner)) signOnly(t, owner) else signAsShow(t, showKey, owner)

    private suspend fun sendEpisode(event: NostrEvent, showKey: String, owner: String) {
        if (ShowPublishFlow.isAsMe(showKey, owner)) sendOnceTaken(event) else sendShowEvents(listOf(event), required = event.kind)
    }

    /**
     * A song (36787) under the owner's own npub. Returns once a relay took it, else throws [PublishError.NotOnRelays];
     * trying again with the same [MusicTrackBuilder.Song.d] replaces a first try that did arrive.
     */
    suspend fun publishSong(song: MusicTrackBuilder.Song, owner: String): NostrEvent {
        val ev = signOnly(MusicTrackBuilder.song(song), owner.lowercase())
        sendOnceTaken(ev)
        // Shown in the Music tab right away (Music tab check 2026-12-07).
        com.nostrvault.service.audio.NostrTrack.parse(ev.kind, ev.id, ev.pubkey, ev.createdAt, ev.tags)
            ?.let(com.nostrvault.service.audio.PublishedSongs::add)
        return ev
    }

    /** Sent to the end once signed, even if the page goes, so it is never on a relay and missing from this phone. */
    private suspend fun sendOnceTaken(event: NostrEvent) {
        if (!withContext(NonCancellable) { nostrService.postOnceTaken(event) }) throw PublishError.NotOnRelays()
    }

    /** The owner's authored-podcasts list, written under 10064 and 10164. */
    private suspend fun publishOwnerLists(shows: List<String>, owner: String, notBefore: Long): List<NostrEvent> =
        PodcastEventBuilder.ownerLists(shows).map { signAsOwner(it, owner, notBefore) }

    /**
     * Signs with the owner's own signer (local, Amber or bunker) and posts, only while [owner] is still the active
     * account. Literal kinds only: UserListSignGuardTest flags a signer whose kind is a variable, and none of these
     * is one of the user's guarded lists.
     */
    private suspend fun signAsOwner(t: AudioEventTemplate, owner: String, notBefore: Long = 0): NostrEvent =
        signOnly(t, owner, notBefore).also { nostrService.postEvent(it) }

    /** The signing half of [signAsOwner]. */
    private suspend fun signOnly(t: AudioEventTemplate, owner: String, notBefore: Long = 0): NostrEvent {
        val lock = nostrService.lockPostingAccount()
        if (lock.hex.lowercase() != owner) throw PublishError.AccountChanged()
        val event = try {
            when (t.kind) {
                10064 -> nostrService.signEventAsync(kind = 10064, content = t.content, tags = t.tags, lockedTo = lock, notBefore = notBefore)
                10164 -> nostrService.signEventAsync(kind = 10164, content = t.content, tags = t.tags, lockedTo = lock, notBefore = notBefore)
                10154 -> nostrService.signEventAsync(kind = 10154, content = t.content, tags = t.tags, lockedTo = lock, notBefore = notBefore)
                // Only an episode of this form that no relay is known to have (publishEpisode).
                5 -> nostrService.signEventAsync(kind = 5, content = t.content, tags = t.tags, lockedTo = lock)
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
        return event
    }

    private fun signAsShow(t: AudioEventTemplate, show: String, owner: String, notBefore: Long = 0): NostrEvent = try {
        showSigner.sign(t.kind, t.content, t.tags, show, owner, notBefore)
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

    companion object {
        fun discovered(e: NostrEvent) = PodcastDiscoveryEvent(e.id, e.pubkey, e.createdAt, e.kind, e.tags, e.content)

        /** So a show with one relay has a second answer. Not user.kindpag.es: it takes longer to say "none" than a lookup waits. */
        private val INDEXERS = RelayDraft.INDEXERS - "wss://user.kindpag.es"
        private const val OK_WAIT_MS = 10_000L
    }
}
