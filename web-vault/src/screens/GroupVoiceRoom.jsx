// A group's voice room (group audio G5; Apple Views/Groups/GroupVoiceRoomView.swift, G3): who is in it and who is
// speaking, Mute and Leave. Audio only, one room at a time (net/groups-voice.js). Joining asks the group's own relay for
// a LiveKit pass with a NIP-98 sign-in by the ACCOUNT's signer (never the mesh key), then loads livekit-client: the boot
// bundle and the napplets never carry it. A listen-only pass (a non-member of a public group) joins muted, says so,
// and has no Unmute.
import { useEffect, useRef, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { MessageName } from "../components/MessageName.jsx"
import { useVoiceRoom } from "../components/GroupVoiceBar.jsx"
import { currentRoom, joinVoiceRoom, onRoomReaction, requestToken, tokenErrorText } from "../net/groups-voice.js"
import { FaceReaction, RoomReactionBar, useFaceReactions } from "../components/VoiceRoomReactions.jsx"
import { groupHost, groupKey } from "../net/group-ref.js"
import { groupRefOptions } from "../net/groups.js"
import { checkSigned } from "../net/sync.js"
import { voiceFaceShown } from "../net/voice-minimise.js"
import { GroupDisc } from "../components/GroupVoiceMiniBar.jsx"
import { lineFor, TalkingFaces, useTalkers } from "../components/VoiceTalkers.jsx"
import { useDmTrust } from "../components/useDmTrust.js"
import { useBlocks } from "../components/useBlocks.js"
import { getGroups } from "../net/groups.js"
import { RoomMusic } from "../components/RoomMusic.jsx"
import { VOICE_HANDOFF_NOTE, voiceHandoffUrl, voiceNeedsBrowser } from "../net/voice-handoff.js"

/** Asks for the pass and joins. -> null, or why not (a sentence). Exported for the headless check. */
export async function enterVoiceRoom(ctx, ref, { loadLivekit = () => import("livekit-client"), name = "" } = {}) {
  const account = ctx?.session?.pubkey
  const signer = ctx?.session?.method === "readonly" ? { readOnly: true } : ctx?.signer
  const r = await requestToken({ ref, signer, account, checkSigned, allowLoopback: groupRefOptions().allowLoopback })
  if (!r.ok) return tokenErrorText(r.error, groupHost(ref))
  let livekit
  try { livekit = await loadLivekit() } catch { return "The voice room didn't load. Check the connection and try again." }
  const h = await joinVoiceRoom({ livekit, creds: r.creds, ref, name, account })
  return h.state.phase === "failed" ? h.state.reason : null
}

/** Whether opening the room joins it: only from the Join button, by an account that can sign, when this page isn't in
 *  it already. Pure, for tests. */
export const shouldAutoJoin = ({ autoJoin, canSign, inRoom, toBrowser }) => !!autoJoin && !!canSign && !inRoom && !toBrowser

/** What the room shows: null when this page isn't in `ref`'s room; else its lines. `trust`: voiceFaceShown's inputs;
 *  a person's own picture is drawn only when it says so (`face`), else the group's picture (voice room plan §6). With
 *  no `trust`, nobody's picture is drawn. Pure, for tests. */
export function roomView(room, ref, trust = null) {
  if (!room || groupKey(room.ref) !== groupKey(ref) || room.phase === "left") return null
  const speaking = new Set(room.speakers)
  // Whose microphone is off (Apple #3293, Android's tiles): ours from `muted`, everyone else's from LiveKit (micOn).
  // A state without micOn (older shape) marks nobody else.
  const self = room.account || trust?.me || ""
  const micOn = Array.isArray(room.micOn) ? new Set(room.micOn) : null
  const micOff = pk => pk === self ? !!room.muted : !!micOn && !micOn.has(pk)
  // Who is playing music (room music): ours from `music`, the others' from their now-playing.
  const playing = new Set((room.nowPlaying ?? []).map(p => p.from))
  if (room.music) playing.add(self)
  return {
    connecting: room.phase === "connecting",
    failed: room.phase === "failed" ? room.reason : "",
    listenOnly: !room.canPublish,
    muted: room.muted,
    note: room.reason,
    silent: !!room.silent,
    // A tap on a face opens that person's profile (#/profile/, as on a note). Leaving the group chat keeps the room
    // live: the app-wide mini bar takes over with Mute and Back to room (net/voice-minimise.js).
    people: room.here.map(pk => ({ pubkey: pk, speaking: speaking.has(pk), micOff: micOff(pk), mine: pk === self, music: playing.has(pk), href: `#/profile/${pk}`, face: !!trust && voiceFaceShown(pk, trust) })),
  }
}

/** The muted mark on a tile (Apple #3293): a slashed mic at the face's bottom right, red for ours (it's the Mute
 *  switch below), quieter for everyone else. */
const MicOff = ({ mine }) => (
  <span class={`group-voice-mic-off${mine ? " mine" : ""}`} role="img" aria-label="muted" title="Muted">
    <svg viewBox="0 0 16 16" width="10" height="10" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true">
      <rect x="5.5" y="2" width="5" height="8" rx="2.5" /><path d="M3.5 8a4.5 4.5 0 0 0 9 0M8 12.5V14M2.5 2.5l11 11" />
    </svg>
  </span>
)

/** `autoJoin`: opened from the Join button, so it joins at once; opened any other way (the presence strip) it opens
 *  idle, with its own Join. `canSign`: an account that can't sign gets no Join. */
export function GroupVoiceRoom({ ctx, groupRef: ref, name, onClose, autoJoin = false, canSign = true }) {
  const room = useVoiceRoom()
  const [status, setStatus] = useState("")
  const [joining, setJoining] = useState(false)
  const trusted = useDmTrust(ctx ?? {})
  const { blocked, loaded } = useBlocks(ctx ?? {})
  const me = ctx?.session?.pubkey ?? null
  const view = roomView(room, ref, { me, follows: ctx?.account?.follows ?? [], trusted, blocked, blocksLoaded: loaded === true })
  const groupPicture = getGroups().groups.get(groupKey(ref))?.info?.picture ?? ""
  const toBrowser = voiceNeedsBrowser()

  const join = async () => {
    setJoining(true); setStatus("")
    const why = await enterVoiceRoom(ctx, ref, { name })
    setJoining(false)
    if (why) setStatus(why)
  }
  // Opened from Join: join at once, unless this page is already in this room.
  useEffect(() => { if (shouldAutoJoin({ autoJoin, canSign, inRoom: !!view, toBrowser })) join() }, [groupKey(ref)])

  // Reactions (voice room plan §5, Logen go e11876a8): a LiveKit data message to the people in the room now, nothing stored, shown
  // on the sender's face where the mute mark sits. Someone you blocked reacts unseen (NIP-29: hide muted or blocked).
  const reactions = useFaceReactions(groupKey(ref))
  const blockedNow = useRef(blocked); blockedNow.current = blocked
  useEffect(() => onRoomReaction(r => {
    const at = currentRoom()?.state.ref
    if (at && groupKey(at) === groupKey(ref) && !blockedNow.current?.has?.(r.from)) reactions.add(r)
  }), [groupKey(ref)])
  const react = (e, custom) => { if (reactions.allow()) currentRoom()?.react(e, custom) }
  const faces = new Set((view?.people ?? []).filter(p => p.face).map(p => p.pubkey))
  // Who is talking, faces and a line under the header (Logen 1ec19747), the same as the mini bar.
  const talkers = useTalkers(room, me, !!view && !view.connecting && !view.failed)
  const talking = lineFor(talkers)

  const leave = async () => { await currentRoom()?.leave(); onClose?.() }
  const toggleMute = () => currentRoom()?.setMuted(!room?.muted)

  return (
    <section class="group-voice-room" aria-label={`Voice room of ${name}`}>
      <header class="group-voice-head">
        <h3>Voice room</h3>
        <button type="button" class="small" title="Keep the room going and close this" onClick={onClose}>Minimize</button>
      </header>
      {toBrowser && <p class="status-line" role="status">{VOICE_HANDOFF_NOTE} <a href={voiceHandoffUrl(ref)} target="_blank" rel="noopener">Open it again</a></p>}
      {!toBrowser && <>
      <p class="muted small">Audio goes through {groupHost(ref)}'s voice server, which can hear it.</p>
      {(joining || view?.connecting) && <p class="status-line" role="status">Joining…</p>}
      {!view && !joining && !status && <div class="group-voice-controls"><button type="button" class="primary" disabled={!canSign} onClick={join}>Join</button></div>}
      {(status || view?.failed) && <p class="status-line error" role="alert">{status || view.failed} <button type="button" class="link" onClick={join}>Try again</button></p>}
      {view && !view.connecting && !view.failed && <>
        {view.listenOnly && <p class="status-line" role="status">Listen only: {groupHost(ref)} lets you listen here, not talk. Join the group to talk.</p>}
        {view.silent && <p class="status-line" role="alert">Your browser is holding back the sound. <button type="button" class="primary small" onClick={() => currentRoom()?.hear()}>Turn On Sound</button></p>}
        {view.note && <p class="status-line muted small" role="status">{view.note}</p>}
        <p class={`group-voice-talking-line small${talking ? " group-voice-talking" : " muted"}`} aria-live="polite">
          <TalkingFaces talkers={talkers} shows={pk => faces.has(pk)} size={24} fallback={<GroupDisc name={name} picture={groupPicture} size={24} />} />
          {talking ?? (view.muted && !view.listenOnly ? "You joined muted. Unmute to talk." : "Nobody is talking")}
        </p>
        <ul class="group-voice-people">
          {view.people.map(p => (
            <li key={p.pubkey} class={p.speaking ? "speaking" : ""}>
              <a class="author-link" href={p.href}><span class="group-voice-tile">{p.face ? <Avatar pubkey={p.pubkey} size={40} liveTap={false} /> : <GroupDisc name={name} picture={groupPicture} size={40} />}{reactions.faces.has(p.pubkey) ? <FaceReaction key={reactions.faces.get(p.pubkey).key} r={reactions.faces.get(p.pubkey)} load={p.face} /> : p.micOff && <MicOff mine={p.mine} />}</span><MessageName pubkey={p.pubkey} /></a>
              {p.music && <span class="group-voice-music" role="img" aria-label="playing music" title="Playing music">♪</span>}
              {p.speaking && <span class="small group-voice-speaking">talking</span>}
            </li>
          ))}
        </ul>
        <RoomMusic room={room} listenOnly={view.listenOnly} blocked={blocked} />
        {!view.listenOnly && <RoomReactionBar ctx={ctx} onPick={react} />}
        <div class="group-voice-controls">
          {!view.listenOnly && <button type="button" class={view.muted ? "primary" : ""} aria-pressed={view.muted} onClick={toggleMute}>{view.muted ? "Unmute" : "Mute"}</button>}
          <button type="button" class="danger" onClick={leave}>Leave</button>
        </div>
      </>}
      </>}
    </section>
  )
}
