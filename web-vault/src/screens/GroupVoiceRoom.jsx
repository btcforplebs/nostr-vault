// A group's voice room (group audio G5; Apple Views/Groups/GroupVoiceRoomView.swift, G3): who is in it and who is
// speaking, Mute and Leave. Audio only, one room at a time (net/groups-voice.js). Joining asks the group's own relay for
// a LiveKit pass with a NIP-98 sign-in by the ACCOUNT's signer (never the mesh key), then loads livekit-client: the boot
// bundle and the napplets never carry it. A listen-only pass (a non-member of a public group) joins muted, says so,
// and has no Unmute.
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { useVoiceRoom } from "../components/GroupVoiceBar.jsx"
import { currentRoom, joinVoiceRoom, onRoomReaction, requestToken, tokenErrorText } from "../net/groups-voice.js"
import { ReactionBar, ReactionOverlay, useReactionBurst } from "../components/ReactionOverlay.jsx"
import { groupHost, groupKey } from "../net/group-ref.js"
import { groupRefOptions } from "../net/groups.js"
import { checkSigned } from "../net/sync.js"
import { voiceFaceShown } from "../net/voice-minimise.js"
import { GroupDisc } from "../components/GroupVoiceMiniBar.jsx"
import { useDmTrust } from "../components/useDmTrust.js"
import { useBlocks } from "../components/useBlocks.js"
import { getGroups } from "../net/groups.js"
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
  return {
    connecting: room.phase === "connecting",
    failed: room.phase === "failed" ? room.reason : "",
    listenOnly: !room.canPublish,
    muted: room.muted,
    note: room.reason,
    // A tap on a face opens that person's profile (#/profile/, as on a note). Leaving the group chat keeps the room
    // live: the app-wide mini bar takes over with Mute and Back to room (net/voice-minimise.js).
    people: room.here.map(pk => ({ pubkey: pk, speaking: speaking.has(pk), href: `#/profile/${pk}`, face: !!trust && voiceFaceShown(pk, trust) })),
  }
}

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

  // Reactions (voice room plan §5): LiveKit data to the people in the room now, nothing stored.
  const reactions = useReactionBurst(groupKey(ref))
  useEffect(() => onRoomReaction(r => { const at = currentRoom()?.state.ref; if (at && groupKey(at) === groupKey(ref)) reactions.add(r) }), [groupKey(ref)])
  const react = e => { if (reactions.allow()) currentRoom()?.react(e) }
  const faces = new Set((view?.people ?? []).filter(p => p.face).map(p => p.pubkey))

  const leave = async () => { await currentRoom()?.leave(); onClose?.() }
  const toggleMute = () => currentRoom()?.setMuted(!room?.muted)

  return (
    <section class="group-voice-room" aria-label={`Voice room of ${name}`}>
      <header class="group-voice-head">
        <h3>Voice room</h3>
        <button type="button" class="small" onClick={onClose}>Minimize</button>
      </header>
      {toBrowser && <p class="status-line" role="status">{VOICE_HANDOFF_NOTE} <a href={voiceHandoffUrl(ref)} target="_blank" rel="noopener">Open it again</a></p>}
      {!toBrowser && <>
      <p class="muted small">Audio goes through {groupHost(ref)}'s voice server, which can hear it.</p>
      {(joining || view?.connecting) && <p class="status-line" role="status">Joining…</p>}
      {!view && !joining && !status && <div class="group-voice-controls"><button type="button" class="primary" disabled={!canSign} onClick={join}>Join</button></div>}
      {(status || view?.failed) && <p class="status-line error" role="alert">{status || view.failed} <button type="button" class="link" onClick={join}>Try again</button></p>}
      {view && !view.connecting && !view.failed && <>
        {view.listenOnly && <p class="status-line" role="status">Listen only: {groupHost(ref)} lets you listen here, not talk. Join the group to talk.</p>}
        {view.note && <p class="status-line muted small" role="status">{view.note}</p>}
        <div class="reaction-stage">
        <ul class="group-voice-people">
          {view.people.map(p => (
            <li key={p.pubkey} class={p.speaking ? "speaking" : ""}>
              <a class="author-link" href={p.href}>{p.face ? <Avatar pubkey={p.pubkey} size={40} liveTap={false} /> : <GroupDisc name={name} picture={groupPicture} size={40} />}<AuthorName pubkey={p.pubkey} /></a>
              {p.speaking && <span class="small group-voice-speaking">speaking</span>}
            </li>
          ))}
        </ul>
        <ReactionOverlay bubbles={reactions.bubbles} faceOk={pk => faces.has(pk)} />
        </div>
        {!view.listenOnly && <ReactionBar onPick={react} label="React in the voice room" />}
        <div class="group-voice-controls">
          {!view.listenOnly && <button type="button" class={view.muted ? "primary" : ""} aria-pressed={view.muted} onClick={toggleMute}>{view.muted ? "Unmute" : "Mute"}</button>}
          <button type="button" class="danger" onClick={leave}>Leave</button>
        </div>
      </>}
      </>}
    </section>
  )
}
