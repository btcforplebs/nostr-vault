// The folded tab bar's voice circle (web twin of Apple CollapsedVoiceRoomButton.swift, Android
// CollapsedVoiceRoomButton.kt): scrolled down, the tab bar folds (chrome-fold.js) and this small circle stands in for
// the voice room's mini bar (GroupVoiceMiniBar.jsx). It shows whoever is talking, else the group's picture, with the
// mic as a corner badge. A tap mutes and unmutes, so the room keeps going while you scroll; hold (or right-click) for
// Open room, then Leave. A listen-only pass, or a join still connecting, opens the room on a tap instead. Nothing at
// all when this page isn't in a room, so the folded bar is unchanged. Pure parts: net/voice-minimise.js foldedVoice.
import { useEffect, useRef, useState } from "preact/hooks"
import { createPortal } from "preact/compat"
import { currentRoom, onVoiceRoom, voiceRoomState } from "../net/groups-voice.js"
import { askRoomOpen, foldedVoice, roomChatHash, voiceFaceShown } from "../net/voice-minimise.js"
import { getProfile } from "../net/profiles.js"
import { getGroups } from "../net/groups.js"
import { holdHandlers } from "./AccountSwitch.jsx"
import { GroupDisc, MicIcon, PhoneDownIcon } from "./GroupVoiceMiniBar.jsx"
import { useTalkers } from "./VoiceTalkers.jsx"
import { useDmTrust } from "./useDmTrust.js"
import { useBlocks } from "./useBlocks.js"

const WAVE = "M4 10v4M8 7v10M12 4v16M16 7v10M20 10v4"

/** Opens the room: its group's chat with the room showing (the mini bar's Back to room). */
export function openVoiceRoom(room = voiceRoomState()) {
  const at = foldedVoice(room)
  if (!at) return
  askRoomOpen(at.key)
  location.hash = roomChatHash(room.ref)
}

export function VoiceFoldedMic({ ctx }) {
  const [room, setRoom] = useState(voiceRoomState)
  useEffect(() => onVoiceRoom(setRoom), [])
  const [menu, setMenu] = useState(false)
  const handlers = useRef(null)
  handlers.current ??= holdHandlers(() => setMenu(true), { onDismiss: () => setMenu(false) })
  useEffect(() => () => handlers.current.onPointerCancel(), [])
  const me = ctx?.session?.pubkey ?? null
  const trusted = useDmTrust(ctx ?? {})
  const { blocked, loaded } = useBlocks(ctx ?? {})
  const at = foldedVoice(room)
  // The same lead speaker as the mini bar (speakerPick's dwell and hold), and the same face rule.
  const talkers = useTalkers(room, me, !!at && !at.connecting)
  if (!at) return null
  const talker = talkers?.pick?.shown ?? null
  const trust = { me, follows: ctx?.account?.follows ?? [], trusted, blocked, blocksLoaded: loaded === true }
  const face = talker && voiceFaceShown(talker, trust) ? getProfile(talker)?.picture : ""
  const info = getGroups().groups.get(at.key)?.info
  const tap = e => {
    if (e.defaultPrevented) return // the click that ends a hold
    if (at.tap === "mute") currentRoom()?.setMuted(!room.muted)
    else openVoiceRoom(room)
  }
  const cls = `fold-voice${at.muted ? " muted" : ""}${at.connecting ? " joining" : ""}${at.listen ? " listen" : ""}`
  const list = menu && <FoldedVoiceMenu onClose={() => setMenu(false)} room={room} />
  return (
    <>
      <button type="button" class={cls} aria-label={at.label} title={at.label} aria-pressed={at.tap === "mute" ? !!room.muted : undefined}
        aria-haspopup="menu" aria-expanded={menu} data-fold-voice={at.tap} onClick={tap} {...handlers.current}>
        {face ? <img src={face} alt="" /> : <GroupDisc name={at.name} picture={info?.picture ?? ""} size={36} />}
        {!at.connecting && <span class="fold-voice-badge" aria-hidden="true">
          {at.listen ? <svg viewBox="0 0 16 16" width="9" height="9" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round"><path d="M2.5 11V9a5.5 5.5 0 0 1 11 0v2M2.5 10.5h2v3h-2zM11.5 10.5h2v3h-2z" /></svg>
            : <MicIcon off={at.muted} size={9} />}
        </span>}
      </button>
      {list && globalThis.document?.body ? createPortal(list, document.body) : list}
    </>
  )
}

/** Open room, then Leave (Apple's context menu order). Same look and slide-to-pick as the avatar's Switch Account menu. */
function FoldedVoiceMenu({ onClose, room }) {
  const ref = useRef()
  useEffect(() => {
    ref.current?.querySelector("[role=menuitem]")?.focus()
    const away = e => { if (!ref.current?.contains(e.target)) onClose() }
    const key = e => { if (e.key === "Escape") { e.preventDefault(); onClose() } }
    const t = setTimeout(() => addEventListener("pointerdown", away), 0)
    addEventListener("keydown", key, true)
    return () => { clearTimeout(t); removeEventListener("pointerdown", away); removeEventListener("keydown", key, true) }
  }, [])
  return (
    <div class="account-switch above fold-voice-menu" role="menu" aria-label="Voice room" ref={ref}>
      <button type="button" role="menuitem" onClick={() => { onClose(); openVoiceRoom(room) }}>
        <span class="account-switch-icon"><svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" aria-hidden="true"><path d={WAVE} /></svg></span>
        <span class="account-switch-name">Open room</span>
      </button>
      <button type="button" role="menuitem" class="danger" onClick={() => { onClose(); currentRoom()?.leave() }}>
        <span class="account-switch-icon"><PhoneDownIcon size={18} /></span>
        <span class="account-switch-name">Leave</span>
      </button>
    </div>
  )
}
