package com.nostrvault.data.podcast

import com.nostrvault.relay.PublicRelayList
import com.nostrvault.relay.RelayConfiguration
import java.net.URI

/**
 * The rules behind the publish screens (F4 design §5 P2-D), pure so tests pin them. Same cases and words as Apple
 * `ShowPublishFlow.swift`.
 */
object ShowPublishFlow {
    // ── New show steps ──

    /** New show: details, then a safe copy of the new key (Tron M2), then publish. */
    enum class Step { DETAILS, KEEP_COPY, PUBLISHING, DONE }

    /** Where a new show goes after "Create": straight to publishing when the key already has a safe copy. */
    fun afterCreate(isSafe: Boolean): Step = if (isSafe) Step.PUBLISHING else Step.KEEP_COPY

    // ── Who signs (Logen 9f8514ac) ──

    /**
     * "Publish as me" (the default): the account itself is the show (F4 allows it), so 10154 and 54 are signed by the
     * owner's own signer, local, Amber or bunker. No show key is made or backed up. "Separate show key" is the other.
     */
    enum class Signer { AS_ME, OWN_KEY }

    /** Whether the account already has its own 10154. 10154 is replaceable: one per account. */
    enum class AsMeSlot { FREE, TAKEN, /** Too few relays answered to say: treated as taken so nothing gets replaced. */ UNKNOWN }

    /** [known]: every relay that counts answered, so finding none means there is none. */
    fun asMeSlot(found: Boolean, known: Boolean): AsMeSlot = when {
        found -> AsMeSlot.TAKEN
        known -> AsMeSlot.FREE
        else -> AsMeSlot.UNKNOWN
    }

    /** The choice a new show starts on: "as me" unless that slot is used. */
    fun defaultSigner(slot: AsMeSlot): Signer = if (slot == AsMeSlot.FREE) Signer.AS_ME else Signer.OWN_KEY

    /** Why "Publish as me" is greyed out, or null when it can be picked. */
    fun asMeBlocked(slot: AsMeSlot): String? = when (slot) {
        AsMeSlot.FREE -> null
        AsMeSlot.TAKEN -> "Your account already is a show. Edit that one, or give this show its own key."
        AsMeSlot.UNKNOWN -> "Couldn't check your relays for a show on your account, so this needs its own key."
    }

    /** The show is the account itself. */
    fun isAsMe(show: String, owner: String): Boolean = owner.isNotEmpty() && show.lowercase() == owner.lowercase()

    /**
     * The relays a show-key show names in its public 10002: the public broadcast relays, or the fallback write relays
     * when none is left after the filter (matches Apple's `showRelayListWriteRelays`). Never Desktop Vault hosts.
     */
    fun showRelayListRelays(blastrRelays: List<String>): List<String> =
        blastrRelays.filter { PublicRelayList.tags(emptyList(), emptyList(), listOf(it)).isNotEmpty() }
            .ifEmpty { RelayConfiguration.FALLBACK_WRITE_RELAYS }

    /**
     * What a show publish signs as the show. "As me" sends the 10154 only: the owner's kind 0, 10002 and 10063 are
     * theirs and never rewritten. A show key gets all four.
     */
    fun showTemplates(
        show: PodcastEventBuilder.Show,
        signer: Signer,
        writeRelays: List<String>,
        servers: List<String>,
    ): List<AudioEventTemplate> = when (signer) {
        Signer.AS_ME -> listOf(PodcastEventBuilder.show(show))
        Signer.OWN_KEY -> listOf(
            PodcastEventBuilder.show(show), PodcastEventBuilder.profile(show),
            PodcastEventBuilder.relayList(writeRelays), PodcastEventBuilder.serverList(servers),
        )
    }

    fun signerNote(signer: Signer): String = when (signer) {
        Signer.AS_ME -> "Your account is the show. Episodes go out under your name, zaps go to your lightning address, " +
            "and there's no extra key to keep safe. One per account."
        Signer.OWN_KEY -> "Your show gets its own Nostr key. You stay its host: your account lists it, so apps can check the claim."
    }

    const val REMOVE_AS_ME_BODY = "It comes off your list of shows, so apps stop showing it as yours. " +
        "Episodes already out stay on Nostr under your account; nothing is deleted."

    // ── Fields ──

    /** Why the show can't be saved yet, or null. */
    fun showProblem(title: String, image: String?, website: String?): String? = when {
        title.isBlank() -> "Give the show a name."
        !image.isNullOrEmpty() && !isHttps(image) -> "The cover must be an https link."
        !website.isNullOrEmpty() && !isHttps(website) -> "The website must be an https link."
        else -> null
    }

    /** Why the episode can't go out yet, or null. */
    /** Why an episode (or, with [what] "song", a song) can't go out yet, or null. */
    fun episodeProblem(title: String, hasFile: Boolean, uploaded: Boolean, what: String = "episode"): String? = when {
        title.isBlank() -> "Give the $what a title."
        !hasFile -> "Pick an audio file."
        !uploaded -> "Waiting for a public server to take the file."
        else -> null
    }

    fun isHttps(s: String): Boolean {
        val u = runCatching { URI(s.trim()) }.getOrNull() ?: return false
        return u.scheme?.lowercase() == "https" && !u.host.isNullOrEmpty()
    }

    // ── Remove show (§2c, Tron S6) ──

    const val REMOVE_TITLE = "Remove this show?"
    const val REMOVE_BODY = "It comes off your list of shows, so apps stop showing you as its host. " +
        "Nostr can't take a key back: anyone who has this show's key can still post as the show. " +
        "The key stays on this device and in your Vault backup; nothing is deleted."

    /** The owner list with [show] taken out. */
    fun removing(show: String, from: List<String>): List<String> {
        val s = show.lowercase()
        return from.map(String::lowercase).filter { it != s }
    }

    // ── Theft alarm (Tron S4) ──

    fun theftLine(count: Int, show: String): String? {
        if (count <= 0) return null
        val what = if (count == 1) "an event" else "$count events"
        return "Someone else is posting as $show: $what that none of your devices signed. Your show's key may have leaked."
    }

    // ── Editing keeps the guid ──

    /** The guid an edit keeps, or a new one for a new show. */
    fun guid(existing: String?): String = existing?.takeIf { it.isNotEmpty() } ?: PodcastEventBuilder.newGuid()

    // ── Relay OKs ──

    /** The write relays a show-key event waits on: wss:// only (the app's sends refuse others), no loopback, once each. */
    fun okRelays(writeRelays: List<String>): List<String> = writeRelays.map { it.trim() }
        .filter { it.startsWith("wss://") && !it.contains(' ') && !com.nostrvault.service.NostrService.isLoopbackRelay(it) }
        .distinct()

    /** True when at least one relay took an event of the [required] kind ([taken]: kind to relays that said `OK`). */
    fun landed(taken: List<Pair<Int, Int>>, required: Int): Boolean = taken.any { it.first == required && it.second > 0 }
}
