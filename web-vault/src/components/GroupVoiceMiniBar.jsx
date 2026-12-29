// The voice room's mini bar (web twin of Apple #3288's folded-bar room button): while this page is in a group's voice
// room and that group's chat isn't the screen, a slim bar floats above the tab bar with the group's name, the mic
// (Mute / Unmute icon; nothing for a listen-only pass) and Open the voice room (the chat with the room showing). No
// Leave here (Logen go e11876a8): leave from the room. A hold (or right-click) on the bar opens the emoji bar to react
// in the room; a tap still opens it. Scrolled down, the folded tab bar carries VoiceFoldedMic.jsx instead.
// Mounted once, app-wide (main.jsx). The room is joined as the person, so it leaves when another account signs in or
// the app signs out (this bar unmounts with the signed-in app). Pure parts: net/voice-minimise.js.
// Its circle (voice room plan §6) shows whoever is talking (speakerPick), else the group's picture; a speaker outside
// your web gets the group's picture too (voiceFaceShown). The mic state is a badge on the circle.
import { meshHost } from "../net/mesh-host.js"
import { useEffect, useRef, useState } from "preact/hooks"
import { currentRoom, leaveVoiceRoomUnlessAccount, onVoiceRoom, voiceRoomState } from "../net/groups-voice.js"
import { askRoomOpen, miniBarLine, miniBarStatus, roomChatHash, voiceFaceShown } from "../net/voice-minimise.js"
import { lineFor, TalkingFaces, useTalkers } from "./VoiceTalkers.jsx"
import { groupOnScreen } from "../net/group-notify.js"
import { getProfile, onProfiles } from "../net/profiles.js"
import { getGroups, onGroups } from "../net/groups.js"
import { useDmTrust } from "./useDmTrust.js"
import { useBlocks } from "./useBlocks.js"
import { quickBar, sendGate } from "../net/reaction-burst.js"
import { defaultReaction } from "../net/reaction-pref.js"

/** How long a press on the bar is a hold (ReactionButton.jsx's tapback uses 350 ms). */
export const MINI_HOLD_MS = 400

/** The bar's hold-to-react (Logen go e11876a8): -> { picking, close, press: props for the bar's button }. `enabled`:
 *  this pass can send (not listen-only, not joining). A hold, or a right-click / the context-menu key, opens the bar;
 *  the click that ends a hold doesn't also open the room. */
function useHoldToReact(enabled, open) {
  const [picking, setPicking] = useState(false)
  const timer = useRef(0), held = useRef(false)
  useEffect(() => { if (!enabled) setPicking(false) }, [enabled])
  useEffect(() => () => clearTimeout(timer.current), [])
  const stop = () => clearTimeout(timer.current)
  const press = {
    onPointerDown: () => { held.current = false; stop(); if (enabled) timer.current = setTimeout(() => { held.current = true; setPicking(true) }, MINI_HOLD_MS) },
    onPointerUp: stop, onPointerLeave: stop, onPointerCancel: stop,
    onContextMenu: e => { e.preventDefault(); stop(); if (enabled) { held.current = true; setPicking(true) } },
    onClick: () => { if (held.current) { held.current = false; return } if (picking) { setPicking(false); return } open() },
  }
  return { picking, close: () => setPicking(false), press }
}

/** The emoji bar over the mini bar: your default first, then the quick five. Stays up for several taps (the room's
 *  5-per-2 s cap still applies); Escape or a tap outside closes it. */
function MiniReactBar({ onClose }) {
  const ref = useRef(null), gate = useRef(sendGate())
  useEffect(() => {
    ref.current?.querySelector("button")?.focus()
    const out = e => { if (!ref.current?.parentElement?.contains(e.target)) onClose() }
    const esc = e => { if (e.key === "Escape") onClose() }
    document.addEventListener("pointerdown", out); document.addEventListener("keydown", esc)
    return () => { document.removeEventListener("pointerdown", out); document.removeEventListener("keydown", esc) }
  }, [])
  return (
    <div ref={ref} class="group-voice-mini-react reaction-bar" role="group" aria-label="React in the voice room">
      {quickBar(defaultReaction()).map(e => <button key={e} type="button" class="reaction-pick" aria-label={`React ${e}`}
        onClick={() => { if (gate.current(Date.now())) currentRoom()?.react(e) }}>{e}</button>)}
    </div>
  )
}

// GroupVoiceBar.jsx has the same hook; this bar is in the boot bundle, so it doesn't pull that file (and Avatar) in.
function useVoiceRoom() {
  const [st, set] = useState(voiceRoomState)
  useEffect(() => onVoiceRoom(set), [])
  return st
}

function useOnScreenGroup() {
  const [key, setKey] = useState(() => groupOnScreen())
  useEffect(() => {
    const read = () => setKey(groupOnScreen())
    addEventListener("hashchange", read); document.addEventListener("visibilitychange", read)
    return () => { removeEventListener("hashchange", read); document.removeEventListener("visibilitychange", read) }
  }, [])
  return key
}

/** Re-render when profiles or groups change (a picture or a name arrived). */
function useTick(subscribe) {
  const [, set] = useState(0)
  useEffect(() => subscribe(() => set(t => t + 1)), [])
}

/** The group's own picture, or its first letter (GroupsSection.jsx GroupFace's look; that file pulls in both sheets,
 *  so it isn't imported into the boot bundle). Also the room grid's face for someone outside your web. */
export function GroupDisc({ name = "", picture = "", size = 28 }) {
  const [broken, setBroken] = useState("")
  const style = { width: size, height: size }
  if (picture && broken !== picture && !meshHost(picture)) return <img class="group-voice-disc" style={style} src={picture} alt="" onError={() => setBroken(picture)} />
  return <span class="group-voice-disc group-voice-disc-letter" style={{ ...style, fontSize: Math.round(size * 0.45) }}>{(name.trim()[0] ?? "#").toUpperCase()}</span>
}

/** Keeps the old picture until the new one has loaded, then fades the new one in (SPEAKER.fadeMs, group-voice.css). */
function FadeFace({ src, fallback }) {
  const [shown, setShown] = useState(src)
  useEffect(() => {
    if (!src || meshHost(src)) { setShown(null); return }
    if (src === shown) return
    let live = true
    const img = new Image()
    img.onload = () => { if (live) setShown(src) }
    img.onerror = () => { if (live) setShown(null) }
    img.src = src
    return () => { live = false }
  }, [src])
  return shown ? <img key={shown} class="group-voice-disc group-voice-fade" src={shown} alt="" /> : fallback
}

/** The bar's icons (Apple: mic.fill / mic.slash.fill, phone.down.fill). */
export const MIC_PATH = "M9 2.5h6v10a3 3 0 0 1-6 0zM5.5 11.5a6.5 6.5 0 0 0 13 0M12 18v3.5"
export const MIC_SLASH_PATH = "M3.5 3.5l17 17"
export const PHONE_DOWN_PATH = "M2.6 13.7c5.2-4.6 13.6-4.6 18.8 0 .5.5.6 1.3.1 1.8l-1.8 1.8c-.4.4-1.1.5-1.6.1l-2.1-1.6c-.4-.3-.6-.8-.5-1.3l.3-1.6c-2.4-.8-5.2-.8-7.6 0l.3 1.6c.1.5-.1 1-.5 1.3l-2.1 1.6c-.5.4-1.2.3-1.6-.1l-1.8-1.8c-.5-.5-.4-1.3.1-1.8z"
export const MicIcon = ({ off, size = 18 }) => (
  <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true">
    <path d={MIC_PATH} />{off && <path d={MIC_SLASH_PATH} />}
  </svg>
)
export const PhoneDownIcon = ({ size = 16 }) => (
  <svg viewBox="0 0 24 24" width={size} height={size} fill="currentColor" aria-hidden="true"><path d={PHONE_DOWN_PATH} /></svg>
)

const MicBadge = ({ mic, connecting }) => connecting ? null : (
  <span class={`group-voice-mini-badge ${mic === "unmute" ? "off" : mic ? "on" : "listen"}`} aria-hidden="true">
    <svg viewBox="0 0 16 16" width="10" height="10" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round">
      {mic ? <><rect x="5.5" y="2" width="5" height="8" rx="2.5" /><path d="M3.5 8a4.5 4.5 0 0 0 9 0M8 12.5V14" /></>
        : <path d="M2.5 11V9a5.5 5.5 0 0 1 11 0v2M2.5 10.5h2v3h-2zM11.5 10.5h2v3h-2z" />}
      {mic === "unmute" && <path d="M2.5 2.5l11 11" />}
    </svg>
  </span>
)

export function GroupVoiceMiniBar({ ctx, account }) {
  const room = useVoiceRoom()
  const onScreen = useOnScreenGroup()
  useTick(onProfiles); useTick(onGroups)
  const trusted = useDmTrust(ctx ?? {})
  const { blocked, loaded } = useBlocks(ctx ?? {})
  // Another account, or signing out (unmount): the room the last one joined is left.
  useEffect(() => { leaveVoiceRoomUnlessAccount(account); return () => { leaveVoiceRoomUnlessAccount(null) } }, [account])
  const line = miniBarLine(room, onScreen)
  // Who is talking (Logen 1ec19747): the circle shows the lead (speakerPick, inside talkersPick), the faces after it
  // the rest, and the line names them. The hook wakes itself when a hold or a dwell ends.
  const talkers = useTalkers(room, account, !!line && !line.connecting)
  const pick = talkers?.pick ?? { shown: null }
  const trust = { me: account, follows: ctx?.account?.follows ?? [], trusted, blocked, blocksLoaded: loaded === true }
  // Warm the pictures of the people in the room this page may show, so a swap draws at once.
  const warm = line ? (room.here ?? []).filter(pk => pk !== account && voiceFaceShown(pk, trust)).map(pk => getProfile(pk)?.picture).filter(src => src && !meshHost(src)) : []
  useEffect(() => { for (const src of warm) { const i = new Image(); i.src = src } }, [warm.join(" ")])
  const hold = useHoldToReact(!!line?.mic && !line.connecting && room?.phase === "live", () => { askRoomOpen(line.key); location.hash = roomChatHash(room.ref) })
  if (!line) return null
  const info = getGroups().groups.get(line.key)?.info
  const face = pick.shown && voiceFaceShown(pick.shown, trust) ? getProfile(pick.shown) : null
  const talking = lineFor(talkers, true)
  const rest = talkers ? { ...talkers, talkers: talkers.talkers.filter(pk => pk !== pick.shown) } : null
  const disc = <GroupDisc name={line.name} picture={info?.picture ?? ""} size={28} />
  return (
    <div class="group-voice-mini" role="region" aria-label={`Voice room of ${line.name}`}>
      {hold.picking && <MiniReactBar onClose={hold.close} />}
      <button type="button" class="group-voice-mini-open" {...hold.press} aria-haspopup={line.mic ? "true" : undefined} aria-expanded={line.mic ? hold.picking : undefined}
        aria-label={`Open the voice room, ${line.name}, ${talking ?? miniBarStatus(line)}`} title={line.mic ? "Open the voice room. Hold to react" : "Open the voice room"}>
        <span class={`group-voice-mini-face${line.mic === "unmute" ? " muted" : ""}${line.connecting ? " joining" : ""}`} aria-hidden="true">
          {line.connecting ? disc : <FadeFace src={face?.picture || ""} fallback={disc} />}
          <MicBadge mic={line.mic} connecting={line.connecting} />
        </span>
        {pick.shown && <TalkingFaces talkers={rest} shows={pk => voiceFaceShown(pk, trust)} size={22} />}
        <span class="group-voice-mini-text">
          <span class="group-voice-mini-name">{line.name}</span>
          <span class={talking ? "small group-voice-talking" : "muted small"}>{talking ?? miniBarStatus(line)}</span>
        </span>
      </button>
      {line.mic && <button type="button" class={`group-voice-mini-icon mic${line.mic === "unmute" ? " off" : ""}`} aria-pressed={line.mic === "unmute"}
        aria-label={line.mic === "mute" ? "Mute" : "Unmute"} title={line.mic === "mute" ? "Mute" : "Unmute"}
        onClick={() => currentRoom()?.setMuted(line.mic === "mute")}><MicIcon off={line.mic === "unmute"} /></button>}
    </div>
  )
}
