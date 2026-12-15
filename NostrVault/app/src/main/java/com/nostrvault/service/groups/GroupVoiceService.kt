package com.nostrvault.service.groups

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import android.util.Log
import androidx.core.content.ContextCompat
import com.nostrvault.BuildConfig
import com.nostrvault.data.local.ConfigStore
import com.nostrvault.data.model.groups.GroupRef
import com.nostrvault.data.model.ReactionBurst
import com.nostrvault.data.model.ReactionWire
import io.livekit.android.room.datastream.StreamTextOptions
import io.livekit.android.room.datastream.incoming.TextStreamReceiver
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import com.nostrvault.data.model.groups.GroupVoice
import com.nostrvault.service.NostrService
import dagger.hilt.android.qualifiers.ApplicationContext
import io.livekit.android.ConnectOptions
import io.livekit.android.LiveKit
import io.livekit.android.RoomOptions
import io.livekit.android.events.RoomEvent
import io.livekit.android.events.collect
import io.livekit.android.room.Room
import io.livekit.android.room.participant.Participant
import io.livekit.android.room.track.RemoteTrackPublication
import io.livekit.android.room.track.Track
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.flow.MutableStateFlow
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.flow.asStateFlow
import kotlinx.coroutines.launch
import javax.inject.Inject
import javax.inject.Singleton

/**
 * One NIP-29 group voice room at a time (group audio G4,
 * RESEARCH/NV_INTEROP_CALLS_2026_12_03.md §3): gets a pass from the group's
 * relay ([GroupVoiceToken]), joins the LiveKit room audio only (no camera
 * track, ever), mutes, unmutes and leaves. A listen-only pass joins muted and
 * can't unmute. While in a room [GroupVoiceForegroundService] keeps the
 * microphone (or, listening only, the audio) going with the app in the
 * background. An account switch leaves the room. Nothing here touches the
 * mesh or the engine. All state lives on Main. Apple twin:
 * Services/Groups/GroupVoiceService.swift (G2).
 */
@Singleton
class GroupVoiceService @Inject constructor(
    @ApplicationContext private val context: Context,
    private val configStore: ConfigStore,
    private val groups: GroupService,
    nostrService: NostrService,
) {
    /** Someone in the room. [pubkey] is null for an identity that isn't a Nostr key. */
    data class Person(
        val identity: String,
        val pubkey: String?,
        val isMe: Boolean,
        val speaking: Boolean,
        val micOn: Boolean,
    )

    sealed class State {
        abstract val ref: GroupRef?

        object Idle : State() {
            override val ref: GroupRef? get() = null
            override fun toString() = "Idle"
        }
        data class Joining(override val ref: GroupRef) : State()
        data class InRoom(
            override val ref: GroupRef,
            /** false: a listen-only pass; the mic can't be turned on. */
            val canPublish: Boolean,
            val muted: Boolean,
            val people: List<Person>,
            val reconnecting: Boolean = false,
            /** Can talk, but the microphone permission was refused. */
            val noMicPermission: Boolean = false,
            /** Who is talking, loudest first (LiveKit's activeSpeakers), as pubkeys: the voice circle's face. */
            val speakingOrder: List<String> = emptyList(),
        ) : State()
        data class Failed(override val ref: GroupRef, val reason: String) : State()
    }

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val _reactions = MutableSharedFlow<ReactionBurst.Arrival>(extraBufferCapacity = 64, onBufferOverflow = BufferOverflow.DROP_OLDEST)
    /**
     * Emoji reactions in the room ([ReactionWire]): the others', and your own
     * as you send them (mine = true), so every screen shows them on the faces.
     */
    val reactions: SharedFlow<ReactionBurst.Arrival> = _reactions.asSharedFlow()
    private val sendGate = ReactionBurst.RoomSendGate()
    private val _state = MutableStateFlow<State>(State.Idle)
    val state: StateFlow<State> = _state.asStateFlow()

    private val token = GroupVoiceToken(nostrService)
    private var room: Room? = null
    private var roomJob: Job? = null
    private var joinJob: Job? = null
    /** Bumped by every join and leave, so a late step of an old join does nothing. */
    private var attempt = 0
    private var account = ""
    private var watchingAccount = false

    /** Joins [ref]'s room, leaving any other room first. */
    fun join(ref: GroupRef) {
        val current = _state.value
        if (current.ref == ref && (current is State.Joining || current is State.InRoom)) return
        leaveNow()
        watchAccount()
        val me = configStore.activeAccountHexPubkey.value
        val mine = ++attempt
        account = me
        _state.value = State.Joining(ref)
        joinJob = scope.launch {
            val outcome = try {
                token.fetch(ref, me, groups.allowLoopback)
            } catch (e: CancellationException) {
                throw e
            } catch (e: Exception) {
                GroupVoiceToken.Outcome.Failed(e.message ?: "Couldn't join.")
            }
            if (mine != attempt) return@launch
            when (outcome) {
                is GroupVoiceToken.Outcome.Failed -> _state.value = State.Failed(ref, outcome.reason)
                is GroupVoiceToken.Outcome.Ok -> connect(ref, outcome.credentials, mine)
            }
        }
    }

    private suspend fun connect(ref: GroupRef, credentials: GroupVoice.Credentials, mine: Int) {
        val r = LiveKit.create(context.applicationContext, RoomOptions(adaptiveStream = false, dynacast = false))
        room = r
        roomJob = scope.launch { r.events.collect { event -> if (mine == attempt) onEvent(ref, r, event) } }
        // Reactions (nips#2583): a text stream always carries the identity the server stamped.
        r.registerTextStreamHandler(ReactionWire.TOPIC) { receiver, identity ->
            scope.launch { if (mine == attempt) onReactionStream(r, receiver, identity.value) }
        }
        try {
            // Nothing is pulled until asked for: only audio is subscribed (subscribeAudio).
            r.connect(credentials.serverUrl, credentials.token, ConnectOptions(autoSubscribe = false))
        } catch (e: CancellationException) {
            throw e
        } catch (e: Exception) {
            log("connect failed: ${e.message}")
            if (mine == attempt) {
                closeRoom()
                _state.value = State.Failed(ref, "Couldn't connect to the voice room.")
            }
            return
        }
        if (mine != attempt) return
        subscribeAudio(r)
        // Everyone joins muted (Logen 1ec19747): walking into a room never puts
        // your voice in it before you choose to talk. The microphone, and its
        // permission prompt, wait for the first Unmute (setMuted).
        // Apple: GroupVoiceSession.connected (#3343); web: joinVoiceRoom (#3346).
        _state.value = State.InRoom(ref = ref, canPublish = credentials.canPublish, muted = true, people = people(r))
        GroupVoiceForegroundService.start(context, title(ref), GroupVoice.foregroundUsesMicrophone(credentials.canPublish, muted = true, micAllowed = hasMic()))
    }

    /** Turns the microphone off or on. Does nothing on a listen-only pass. */
    fun setMuted(muted: Boolean) {
        val s = _state.value as? State.InRoom ?: return
        val r = room ?: return
        if (!s.canPublish) return
        if (!muted && !hasMic()) {
            _state.value = s.copy(noMicPermission = true)
            return
        }
        val mine = attempt
        // Unmute is a tap in the visible app: take the microphone type now, while Android allows it, not after the publish
        // (by then the app may be in the background, where a microphone service can't start).
        if (!muted) GroupVoiceForegroundService.start(context, title(s.ref), GroupVoice.foregroundUsesMicrophone(s.canPublish, false, true))
        scope.launch {
            val ok = runCatching {
                if (muted) stopMic(r) else r.localParticipant.setMicrophoneEnabled(true)
            }.getOrDefault(false)
            // The microphone didn't come on: give the type back.
            if (!ok && !muted && mine == attempt) {
                GroupVoiceForegroundService.start(context, title(s.ref), GroupVoice.foregroundUsesMicrophone(s.canPublish, true, true))
            }
            if (mine != attempt) return@launch
            val now = _state.value as? State.InRoom ?: return@launch
            _state.value = now.copy(muted = if (ok) muted else now.muted, noMicPermission = false, people = people(r), speakingOrder = speakingOrder(r))
            // The service holds the microphone only while it is on: muted or listening it is mediaPlayback.
            if (ok) GroupVoiceForegroundService.start(context, title(now.ref), GroupVoice.foregroundUsesMicrophone(now.canPublish, muted, true))
        }
    }

    /** Leaves the room (or stops joining). */
    fun leave() {
        leaveNow()
        _state.value = State.Idle
    }

    /** Clears a failure so the bar shows Join again. */
    fun dismissFailure() {
        if (_state.value is State.Failed) _state.value = State.Idle
    }

    private fun leaveNow() {
        attempt++
        joinJob?.cancel()
        joinJob = null
        closeRoom()
        GroupVoiceForegroundService.stop(context)
    }

    private fun closeRoom() {
        roomJob?.cancel()
        roomJob = null
        room?.let { r ->
            runCatching { r.disconnect() }
            runCatching { r.release() }
        }
        room = null
    }

    private fun onEvent(ref: GroupRef, r: Room, event: RoomEvent) {
        val s = _state.value as? State.InRoom ?: return
        when (event) {
            is RoomEvent.Disconnected -> {
                log("room disconnected: ${event.reason}")
                leaveNow()
                _state.value = if (event.reason.name == "CLIENT_INITIATED") State.Idle
                else State.Failed(ref, "The voice room ended the connection.")
            }
            is RoomEvent.Reconnecting -> _state.value = s.copy(reconnecting = true)
            is RoomEvent.Reconnected -> _state.value = s.copy(reconnecting = false, people = people(r), speakingOrder = speakingOrder(r))
            is RoomEvent.ParticipantConnected, is RoomEvent.ParticipantDisconnected,
            is RoomEvent.ActiveSpeakersChanged, is RoomEvent.TrackMuted, is RoomEvent.TrackUnmuted,
            is RoomEvent.TrackPublished -> {
                subscribeAudio(r)
                _state.value = s.copy(people = people(r), speakingOrder = speakingOrder(r))
            }
            is RoomEvent.TrackUnpublished, is RoomEvent.TrackSubscribed,
            is RoomEvent.TrackUnsubscribed,
            -> _state.value = s.copy(people = people(r), speakingOrder = speakingOrder(r))
            else -> Unit
        }
    }

    /**
     * One `nostr.reaction` text stream from [identity]: skipped past 4096
     * bytes (announced or read), dropped when the identity holds no pubkey
     * or the text breaks the rules. Rate limit and mute key = the pubkey.
     */
    private suspend fun onReactionStream(r: Room, receiver: TextStreamReceiver, identity: String) {
        val pk = GroupVoice.pubkeyFromIdentity(identity) ?: return
        if (identity == r.localParticipant.identity?.value) return
        val text = runCatching { ReactionWire.readCapped(receiver.flow, receiver.info.totalSize) }
            .onFailure { if (it is CancellationException) throw it; log("reaction stream failed: ${it.message}") }
            .getOrNull() ?: return
        val w = ReactionWire.decodeText(text) ?: return
        if (room !== r) return
        _reactions.tryEmit(ReactionBurst.Arrival("$pk:${receiver.info.id}", pk, w.emoji, System.currentTimeMillis(), image = w.custom?.url))
    }

    /**
     * Sends [emoji] (or a NIP-30 [custom] one) to everyone in the room now, as
     * a LiveKit text stream on `nostr.reaction` (nothing stored), sent once. Only a member who
     * may talk can send; a listen-only pass can't publish data either. At
     * most one per 300 ms and 5 per 2 s ([ReactionBurst.RoomSendGate]). Your
     * own shows at once through [reactions]. -> false when it didn't go.
     */
    fun react(emoji: String, custom: ReactionWire.Custom? = null): Boolean {
        val s = _state.value as? State.InRoom ?: return false
        val r = room ?: return false
        if (!s.canPublish) return false
        val text = ReactionWire.encode(emoji, custom) ?: return false
        val now = System.currentTimeMillis()
        if (!sendGate.allow(now)) return false
        val localId = java.util.UUID.randomUUID().toString()
        val me = s.people.firstOrNull { it.isMe }?.pubkey ?: "me"
        _reactions.tryEmit(
            ReactionBurst.Arrival("$me:$localId", me, if (custom != null) ":${custom.shortcode}:" else emoji, now, mine = true, image = custom?.url),
        )
        scope.launch {
            // Sent once: LiveKit delivers a stream once, so it is never resent.
            runCatching { r.localParticipant.sendText(text, StreamTextOptions(topic = ReactionWire.TOPIC)).getOrThrow() }
                .onFailure { if (it is CancellationException) throw it; log("reaction send failed: ${it.message}") }
        }
        return true
    }

    /** Subscribes to every remote microphone track not subscribed yet; video and data are never pulled. */
    private fun subscribeAudio(r: Room) {
        for (p in r.remoteParticipants.values) for (pub in p.trackPublications.values) {
            val remote = pub as? RemoteTrackPublication ?: continue
            if (GroupVoice.subscribes(remote.kind) && !remote.subscribed) remote.setSubscribed(true)
        }
    }

    /**
     * Mute: the microphone track is unpublished and stopped, so the device
     * stops recording (a muted LiveKit track keeps the mic open). Unmute
     * publishes a fresh track through setMicrophoneEnabled(true).
     */
    private fun stopMic(r: Room): Boolean {
        val track = r.localParticipant.getTrackPublication(Track.Source.MICROPHONE)?.track ?: return true
        r.localParticipant.unpublishTrack(track, true)
        return true
    }

    private fun speakingOrder(r: Room): List<String> =
        r.activeSpeakers.mapNotNull { p -> p.identity?.value?.let(GroupVoice::pubkeyFromIdentity) }

    private fun people(r: Room): List<Person> {
        val me = r.localParticipant
        val others = r.remoteParticipants.values.toList()
        return (listOf<Participant>(me) + others).mapNotNull { p ->
            val identity = p.identity?.value ?: return@mapNotNull null
            Person(
                identity = identity,
                pubkey = GroupVoice.pubkeyFromIdentity(identity),
                isMe = p === me,
                speaking = p.isSpeaking,
                micOn = p.getTrackPublication(Track.Source.MICROPHONE)?.muted == false,
            )
        }
    }

    /** Another account now: its room is not this account's. */
    private fun watchAccount() {
        if (watchingAccount) return
        watchingAccount = true
        scope.launch {
            configStore.activeAccountHexPubkey.collect { hex ->
                if (hex != account && _state.value !is State.Idle) leave()
            }
        }
    }

    fun hasMic(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun title(ref: GroupRef): String {
        val name = groups.states.value[ref]?.info?.name
        return if (name.isNullOrEmpty()) "Voice room" else "Voice room · $name"
    }

    private fun log(msg: String) { if (BuildConfig.DEBUG) Log.d(TAG, msg) }

    companion object {
        private const val TAG = "GroupVoice"
    }
}
