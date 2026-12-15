package com.nostrvault.ui.screens.groups

import com.nostrvault.service.groups.GroupVoiceService

/**
 * What the app-wide voice controls show and do while a group voice room
 * keeps going in the background: the "in a room" bar above the tab bar
 * ([GroupVoiceInRoomBar]) and the folded bar's microphone disc
 * ([CollapsedVoiceRoomButton]). Plain functions of the room's state, so
 * they are tested without Compose. Apple twin: the GroupVoiceSession
 * extension collapsedTap / micSymbol / collapsedLabel (#3288) and
 * GroupVoiceInRoomBar.status.
 */
object GroupVoiceBar {
    /** What a tap on the folded bar's voice disc does. */
    enum class Tap {
        /** Switch the microphone: a member, in the room. */
        ToggleMute,
        /** Open the room: still joining, or a listen-only pass (no microphone). */
        OpenRoom,
    }

    enum class Mic { On, Off, Listening }

    /** In a room or joining one: the bar and the folded disc show. */
    fun isActive(state: GroupVoiceService.State): Boolean =
        state is GroupVoiceService.State.Joining || state is GroupVoiceService.State.InRoom

    fun canToggleMute(state: GroupVoiceService.State): Boolean =
        state is GroupVoiceService.State.InRoom && state.canPublish

    /** A hold on the mini bar opens the emoji bar: in the room as a member (a listen-only pass can't send). */
    fun canReact(state: GroupVoiceService.State): Boolean = canToggleMute(state)

    /** null: not in a room, so the folded bar shows no voice disc. */
    fun collapsedTap(state: GroupVoiceService.State): Tap? = when {
        !isActive(state) -> null
        canToggleMute(state) -> Tap.ToggleMute
        else -> Tap.OpenRoom
    }

    /** The microphone icon for this state; a listen-only pass shows headphones. */
    fun mic(state: GroupVoiceService.State): Mic = when {
        state is GroupVoiceService.State.InRoom && !state.canPublish -> Mic.Listening
        state is GroupVoiceService.State.InRoom && !state.muted -> Mic.On
        else -> Mic.Off
    }

    /** The spoken name of the folded disc. */
    fun collapsedLabel(state: GroupVoiceService.State): String = when (collapsedTap(state)) {
        Tap.ToggleMute -> if ((state as GroupVoiceService.State.InRoom).muted) "Unmute" else "Mute"
        Tap.OpenRoom -> "Open the voice room"
        null -> ""
    }

    /** The bar's second line: "Joining voice room…", "Listening", "Muted · 3 in the room". */
    fun status(state: GroupVoiceService.State): String = when (state) {
        is GroupVoiceService.State.Joining -> "Joining voice room…"
        is GroupVoiceService.State.InRoom -> when {
            state.reconnecting -> "Reconnecting…"
            !state.canPublish -> "Listening"
            else -> (if (state.muted) "Muted" else "Mic on") + " · ${state.people.size.coerceAtLeast(1)} in the room"
        }
        else -> ""
    }

    /** Someone in the room is talking: the disc's ring brightens. */
    fun anyoneSpeaking(state: GroupVoiceService.State): Boolean =
        (state as? GroupVoiceService.State.InRoom)?.people?.any { it.speaking } == true

    /**
     * Who a tap on a room tile opens: that person's profile, pushed over the
     * room (Back returns to it; the room keeps going). null for a LiveKit
     * identity that isn't a Nostr key, so that tile does nothing. Your own
     * tile opens your profile too. Apple twin: GroupVoiceRoomView person(_:).
     */
    fun profileTarget(person: GroupVoiceService.Person): String? = person.pubkey?.takeIf { it.isNotBlank() }

    /** The tile's spoken name, e.g. "Alice, talking, muted"; TalkBack adds "Open profile" from the click label. */
    fun tileLabel(person: GroupVoiceService.Person, name: String): String = buildList {
        add(name)
        if (person.speaking) add("talking")
        if (!person.micOn) add("muted")
    }.joinToString(", ")
}
