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
import com.nostrvault.data.model.groups.NowPlayingWire
import com.nostrvault.relay.HavenQuoteDecoder
import com.nostrvault.service.music.MusicPlayer
import com.nostrvault.service.music.RoomAudioGuard
import io.livekit.android.room.track.LocalAudioTrack
import io.livekit.android.room.track.DataPublishReliability
import kotlinx.coroutines.channels.BufferOverflow
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.flow.SharedFlow
import kotlinx.coroutines.flow.asSharedFlow
import com.nostrvault.data.model.groups.GroupVoice
import com.nostrvault.service.NostrService
import com.nostrvault.ui.notification.ErrorStyle
import com.nostrvault.ui.notification.NotificationManager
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
    private val notifications: NotificationManager,
) {
    /** Someone in the room. [pubkey] is null for an identity that isn't a Nostr key. */
    data class Person(
        val identity: String,
        val pubkey: String?,
        val isMe: Boolean,
        val speaking: Boolean,
        val micOn: Boolean,
    )

    /** The song you play into the room: its title and its now-playing link (null = none sent). */
    data class RoomMusic(val title: String, val link: String?)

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
            /** The song this device plays into the room, or null. */
            val music: RoomMusic? = null,
            /** Who else says they are playing a song ([NowPlayingWire]); the newest is shown. */
            val nowPlaying: List<NowPlayingWire.Entry> = emptyList(),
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
    /** The song playing into the room through the microphone, or null. */
    private var music: RoomMusicSession? = null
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
        // NV's player never plays over a room: a song playing now pauses, and Play waits for Leave.
        RoomAudioGuard.setCallActive(true)
        if (MusicPlayer.isPlaying.value) MusicPlayer.pause()
        GroupVoiceForegroundService.start(context, title(ref), GroupVoice.foregroundUsesMicrophone(credentials.canPublish, muted = true, micAllowed = hasMic()))
    }

    /** Turns the microphone off or on. Does nothing on a listen-only pass. */
    fun setMuted(muted: Boolean) {
        val s = _state.value as? State.InRoom ?: return
        val r = room ?: return
        if (!s.canPublish) return
        // With music on the track stays published: Mute only silences the voice under the song.
        music?.let { m ->
            m.setMicSilenced(muted)
            _state.value = s.copy(muted = muted, noMicPermission = false)
            return
        }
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
        music?.stop()
        music = null
        RoomAudioGuard.setCallActive(false)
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
            is RoomEvent.ParticipantConnected -> {
                // Data messages aren't stored: a newcomer hears what you play from you, to them only.
                val newcomer = event.participant.identity
                val link = music?.choice?.link
                if (link != null && newcomer != null) sendNowPlaying(r, link, listOf(newcomer))
                subscribeAudio(r)
                _state.value = s.copy(people = people(r), speakingOrder = speakingOrder(r))
            }
            is RoomEvent.ParticipantDisconnected -> {
                val gone = event.participant.identity?.value?.let(GroupVoice::pubkeyFromIdentity)
                val stillHere = r.remoteParticipants.values.any { it.identity?.value?.let(GroupVoice::pubkeyFromIdentity) == gone }
                val playing = if (gone == null || stillHere) s.nowPlaying else s.nowPlaying.filter { it.pubkey != gone }
                _state.value = s.copy(people = people(r), speakingOrder = speakingOrder(r), nowPlaying = playing)
            }
            is RoomEvent.ActiveSpeakersChanged, is RoomEvent.TrackMuted, is RoomEvent.TrackUnmuted,
            is RoomEvent.TrackPublished -> {
                subscribeAudio(r)
                _state.value = s.copy(people = people(r), speakingOrder = speakingOrder(r))
            }
            is RoomEvent.DataReceived -> {
                // Reactions (nips#2583). The sender is the pubkey in the packet's
                // LiveKit identity, never the payload; no participant identity
                // (not known yet) means the packet is dropped.
                val pk = event.participant?.identity?.value?.let(GroupVoice::pubkeyFromIdentity) ?: return
                if (event.topic == NowPlayingWire.TOPIC) {
                    val m = NowPlayingWire.decode(event.data, event.topic, HavenQuoteDecoder) ?: return
                    _state.value = s.copy(nowPlaying = NowPlayingWire.apply(s.nowPlaying, pk, m, System.currentTimeMillis()))
                    return
                }
                val w = ReactionWire.decode(event.data, event.topic) ?: return
                _reactions.tryEmit(
                    ReactionBurst.Arrival("$pk:${java.util.UUID.randomUUID()}", pk, w.emoji, System.currentTimeMillis(), image = w.image),
                )
            }
            is RoomEvent.TrackUnpublished, is RoomEvent.TrackSubscribed,
            is RoomEvent.TrackUnsubscribed,
            -> _state.value = s.copy(people = people(r), speakingOrder = speakingOrder(r))
            else -> Unit
        }
    }

    /**
     * Sends [emoji] (or a custom emoji's https [imageUrl], with [emoji] its `:shortcode:` for your own face) to everyone in the room now, as
     * one reliable LiveKit data message on `nostr.reaction` (nothing stored), sent once. Only a member who
     * may talk can send; a listen-only pass can't publish data either. At
     * most one per 300 ms and 5 per 2 s ([ReactionBurst.RoomSendGate]). Your
     * own shows at once through [reactions]. -> false when it didn't go.
     */
    fun react(emoji: String, imageUrl: String? = null): Boolean {
        val s = _state.value as? State.InRoom ?: return false
        val r = room ?: return false
        if (!s.canPublish) return false
        val bytes = ReactionWire.encode(emoji, imageUrl) ?: return false
        val now = System.currentTimeMillis()
        if (!sendGate.allow(now)) return false
        val localId = java.util.UUID.randomUUID().toString()
        val me = s.people.firstOrNull { it.isMe }?.pubkey ?: "me"
        _reactions.tryEmit(
            ReactionBurst.Arrival("$me:$localId", me, emoji, now, mine = true, image = imageUrl),
        )
        scope.launch {
            // Sent once: LiveKit delivers a reliable packet once, so it is never resent.
            runCatching { r.localParticipant.publishData(bytes, DataPublishReliability.RELIABLE, ReactionWire.TOPIC).getOrThrow() }
                .onFailure { if (it is CancellationException) throw it; log("reaction send failed: ${it.message}") }
        }
        return true
    }

    /**
     * Plays [choice] into the room on your microphone track (room music, RESEARCH/NV_ROOM_MUSIC_2026_12_16.md):
     * muted, the track is published with your voice silenced, so only the song goes out; you hear it on this
     * device too. Everyone gets its link on `nv.nowplaying`. Only one at a time: refused while someone else's
     * is live, on a listen-only pass, or without the microphone. -> false when it didn't start.
     */
    fun playMusic(choice: RoomMusicChoice): Boolean {
        val s = _state.value as? State.InRoom ?: return false
        val r = room ?: return false
        if (!s.canPublish || !hasMic() || NowPlayingWire.shown(s.nowPlaying) != null) return false
        if (choice.file == null && choice.url == null) return false
        music?.stop()
        music = null
        val mine = attempt
        // A tap in the visible app: the microphone type now, as for Unmute.
        GroupVoiceForegroundService.start(context, title(s.ref), GroupVoice.foregroundUsesMicrophone(true, false, true))
        _state.value = s.copy(music = RoomMusic(choice.title, choice.link))
        scope.launch {
            val published = runCatching {
                r.localParticipant.getTrackPublication(Track.Source.MICROPHONE) != null || r.localParticipant.setMicrophoneEnabled(true)
            }.getOrDefault(false)
            if (mine != attempt) return@launch
            val now = _state.value as? State.InRoom ?: return@launch
            val track = r.localParticipant.getTrackPublication(Track.Source.MICROPHONE)?.track as? LocalAudioTrack
            if (!published || track == null || now.music == null) {
                log("room music: no microphone track")
                _state.value = now.copy(music = null)
                if (now.muted) stopMic(r)
                GroupVoiceForegroundService.start(context, title(now.ref), GroupVoice.foregroundUsesMicrophone(now.canPublish, now.muted, true))
                return@launch
            }
            lateinit var session: RoomMusicSession
            session = RoomMusicSession(track, choice, micSilenced = now.muted) { _ ->
                // The song ended or couldn't be read: the same as Stop.
                scope.launch { if (music === session) stopMusic() }
            }
            music = session
            session.start()
            choice.link?.let { sendNowPlaying(r, it, null) }
            _state.value = now.copy(people = people(r), speakingOrder = speakingOrder(r))
        }
        return true
    }

    /** Stops your song: the room hears that it stopped, and Mute is a real mute again. */
    fun stopMusic() {
        val m = music ?: run {
            (_state.value as? State.InRoom)?.let { if (it.music != null) _state.value = it.copy(music = null) }
            return
        }
        m.stop()
        music = null
        val s = _state.value as? State.InRoom ?: return
        val r = room ?: return
        if (m.choice.link != null) sendNowPlaying(r, null, null)
        if (s.muted) stopMic(r)
        GroupVoiceForegroundService.start(context, title(s.ref), GroupVoice.foregroundUsesMicrophone(s.canPublish, s.muted, hasMic()))
        _state.value = s.copy(music = null, people = people(r), speakingOrder = speakingOrder(r))
    }

    /** [link] (null = stopped) on `nv.nowplaying`, to [to] only or to everyone. */
    private fun sendNowPlaying(r: Room, link: String?, to: List<Participant.Identity>?) {
        val bytes = NowPlayingWire.encode(link, HavenQuoteDecoder) ?: return
        scope.launch {
            runCatching { r.localParticipant.publishData(bytes, DataPublishReliability.RELIABLE, NowPlayingWire.TOPIC, to).getOrThrow() }
                .onFailure { if (it is CancellationException) throw it; log("now playing send failed: ${it.message}") }
        }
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
        // Taken out by an admin, or the group deleted: the row stays, the room doesn't.
        scope.launch {
            groups.removedFrom.collect { ref ->
                if (!isIn(ref)) return@collect
                // Your own Leave needs no notice.
                if (groups.pendingLeaves.values.none { it.ref == ref }) notifications.showError(REMOVED, ErrorStyle.WARNING)
                leave()
            }
        }
        // Leaving or deleting a group yourself takes its row away, and ends its voice room.
        scope.launch {
            var before = emptySet<GroupRef>()
            groups.entries.collect { entries ->
                val after = entries.map { it.ref }.toSet()
                val lost = GroupRemovals.lostGroup(_state.value.ref, before, after)
                before = after
                if (lost) leave()
            }
        }
    }

    private fun isIn(ref: GroupRef): Boolean = _state.value.let { it.ref == ref && (it is State.Joining || it is State.InRoom) }

    fun hasMic(): Boolean =
        ContextCompat.checkSelfPermission(context, Manifest.permission.RECORD_AUDIO) == PackageManager.PERMISSION_GRANTED

    private fun title(ref: GroupRef): String {
        val name = groups.states.value[ref]?.info?.name
        return if (name.isNullOrEmpty()) "Voice room" else "Voice room · $name"
    }

    private fun log(msg: String) { if (BuildConfig.DEBUG) Log.d(TAG, msg) }

    companion object {
        private const val TAG = "GroupVoice"
        const val REMOVED = "You're no longer in this group, so you left its voice room."
    }
}
