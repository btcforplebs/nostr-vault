package com.nostrvault.ui.screens

import com.nostrvault.data.local.RelaysFeedRelays
import com.nostrvault.data.model.FeedNote
import com.nostrvault.data.model.PickedOnlyMark
import com.nostrvault.service.BroadcastTally
import com.nostrvault.service.NostrEvent
import com.nostrvault.service.NostrService
import com.nostrvault.service.RelayAnswer
import com.nostrvault.service.publishOnlyTo
import com.nostrvault.ui.screens.feed.relays.RelaysFeedPosted
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * A post started from the Relays feed (plan §2e). The feed's post button
 * passes the relays picked at the moment it was tapped, so changing the
 * picker mid-draft never redirects a post. Sent with [publishOnlyTo]: only
 * those relays, no local relay, vault, Blastr or inbox copy (Logen Q3).
 */
object ComposeRelaysTarget {
    /** Outlives the composer: the send runs after the countdown, often after it closed. */
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    /** What a post with media only on this phone gets instead of the media queue. */
    const val NEEDS_HOSTED_MEDIA =
        "A Relays feed post can only go out once its media is on an outside media server. Try again when one is reachable."

    private const val NOT_MARKED =
        "Not posted. This note is now only for chosen relays, and it couldn't be signed again for them. The draft is kept."

    /**
     * [event] with its mark ([PickedOnlyMark]): never out without it, or a
     * Vault would send it on. Only a post whose relays became known after it
     * was signed (another device's copy of its draft) has to be signed again.
     */
    private suspend fun marked(nostrService: NostrService, event: NostrEvent): NostrEvent? {
        if (PickedOnlyMark.isOn(event.tags)) return event
        return runCatching { nostrService.signEventAsync(event.kind, event.content, event.tags + PickedOnlyMark.tags(emptyList())) }
            .getOrNull()?.takeIf { it.pubkey == event.pubkey }
    }

    private fun noteOf(e: NostrEvent) = FeedNote.fromEvent(e.id, e.pubkey, e.content, e.tags, e.createdAt, e.kind)

    /**
     * The route's `relays` argument as relay addresses; null, no argument, is
     * an ordinary post. An argument with no relay in it is an empty list,
     * which [refusal] stops: never an ordinary post.
     */
    fun parse(arg: String?): List<String>? =
        arg?.split(',')?.mapNotNull(RelaysFeedRelays::normalize)?.distinct()?.take(RelaysFeedRelays.MAX)

    /** The composer's line: "Posting only to relay.a, relay.b". */
    fun line(relays: List<String>): String =
        if (relays.isEmpty()) "No relays picked: this post can't be sent"
        else "Posting only to " + relays.joinToString(", ", transform = RelaysFeedRelays::host)

    /**
     * Why a post for [relays] can't go out at all, or null when at least one
     * can be tried. A draft from another device can name none, or only ones
     * this phone can't reach (`.onion`, `.fips`).
     */
    fun refusal(relays: List<String>): String? = when {
        relays.isEmpty() -> "Not posted. This note is only for chosen relays, but none are saved with it. $COPY_IT"
        relays.none { RelaysFeedRelays.normalize(it) != null } ->
            "Not posted. This note is only for ${relays.joinToString(", ", transform = RelaysFeedRelays::host)}, " +
                "which this phone can't post to. $COPY_IT"
        else -> null
    }

    private const val COPY_IT = "To post it anywhere else, copy the text into a new note."

    /**
     * [relays] in the form [publishOnlyTo] takes: iOS may write an address
     * with a trailing slash. One that isn't usable stays, and is answered as refused.
     */
    internal fun addresses(relays: List<String>): List<String> =
        relays.map { RelaysFeedRelays.normalize(it) ?: it }.distinct()

    /**
     * The message when no picked relay took it: each relay with its reason.
     * Null when at least one did.
     */
    fun failure(answers: List<RelayAnswer>): String? {
        if (answers.any { it.accepted }) return null
        val reasons = answers.joinToString("; ") { "${RelaysFeedRelays.host(it.url)}: ${it.message.ifBlank { "no reason given" }}" }
        return "None of the picked relays took it. " + reasons
    }

    /**
     * Sends [event] to [relays] only. On at least one OK: [onSent] (the draft
     * goes), the post joins the Relays feed and [onOutcome] says Posted. On
     * none: the draft stays, [onFailed] gets each relay's reason, and the pill
     * says not confirmed.
     */
    fun send(
        nostrService: NostrService,
        event: NostrEvent,
        relays: List<String>,
        note: FeedNote,
        onOutcome: (BroadcastTally.Outcome?) -> Unit,
        onSent: () -> Unit,
        onFailed: (String) -> Unit,
    ) {
        scope.launch {
            val marked = marked(nostrService, event)
            if (marked == null) {
                onFailed(NOT_MARKED)
                onOutcome(BroadcastTally.Outcome.REFUSED)
                return@launch
            }
            val addresses = addresses(relays)
            val answers = runCatching { nostrService.publishOnlyTo(marked, addresses) }
                .getOrElse { e -> addresses.map { RelayAnswer(it, false, e.message ?: "send failed") } }
            val failed = refusal(relays) ?: failure(answers)
            if (failed == null) {
                onSent()
                RelaysFeedPosted.accepted(if (marked === event) note else noteOf(marked), answers.filter { it.accepted }.map { it.url })
                onOutcome(BroadcastTally.Outcome.ACCEPTED)
            } else {
                onFailed(failed)
                onOutcome(BroadcastTally.Outcome.REFUSED)
            }
        }
    }
}
