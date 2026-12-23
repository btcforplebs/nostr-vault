// Who on your web is live: the Live button's sheet, streams first, then HiveTalk rooms. A row opens the stream in the
// app's player, or its page (a room's on HiveTalk) in a new tab. It keeps up while it is open. The web twin of Apple's
// WotLiveList and Android WotLiveList.kt.
import { useEffect } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { Avatar } from "../components/Avatar.jsx"
import { OPEN_LIVE_EVENT } from "../components/useLiveRing.js"
import { getProfile } from "../net/profiles.js"
import { emptyLine, liveWords } from "../net/wot-live-sessions.js"

if (import.meta.env) { import("../styles/dashboard.css"); import("../styles/wot-live.css") }

const nameOf = pk => getProfile(pk)?.name || `npub…${npubEncode(pk).slice(-6)}`

/** Opens a session: a button that starts the app's player when it can play the stream, else a link to its page. With
 *  neither it does nothing. */
export function OpenLive({ session, class: cls, label, onOpened, children }) {
  if (session.stream || !session.link) return (
    <button type="button" class={cls} aria-label={label} disabled={!session.stream}
      onClick={() => { onOpened?.(); dispatchEvent(new CustomEvent(OPEN_LIVE_EVENT, { detail: session.stream })) }}>{children}</button>
  )
  return <a class={cls} href={session.link} target="_blank" rel="noopener noreferrer" aria-label={label} onClick={() => onOpened?.()}>{children}</a>
}

export function WotLiveList({ live, load, onClose }) {
  useEffect(() => {
    const key = e => { if (e.key === "Escape") onClose() }
    addEventListener("keydown", key)
    return () => removeEventListener("keydown", key)
  }, [])
  const { sessions, looked } = live
  return (
    <div class="dash-sheet wot-live-sheet" role="dialog" aria-modal="true" aria-labelledby="wot-live-title">
      <div class="dash-scrim" onClick={onClose} />
      <div class="dash-panel">
        <header class="dash-bar-top">
          <span />
          <h2 id="wot-live-title">Live now</h2>
          <button type="button" class="dash-link done" onClick={onClose} autofocus>Done</button>
        </header>
        <div class="dash-scroll">
          {!sessions.length ? <p class="wot-live-nobody" role="status">{emptyLine(looked)}</p> : (
            <ul class="wot-live-rows">{sessions.map(s => <li key={s.id}><Row session={s} load={load} onOpened={onClose} /></li>)}</ul>
          )}
        </div>
      </div>
    </div>
  )
}

function Row({ session: s, load, onOpened }) {
  const host = s.members[0], who = liveWords.people(s, nameOf), detail = liveWords.detail(s)
  return (
    <OpenLive session={s} class={`wot-live-row ${s.kind}`} label={`${who}, ${detail}. ${s.kind === "room" ? "Opens the room on HiveTalk" : "Opens the stream"}`} onOpened={onOpened}>
      <Avatar pubkey={host} size={36} load={load(host)} stars liveTap={false} />
      <span class="wot-live-text"><b>{who}</b><small>{detail}</small></span>
      <span class="wot-live-badge">{s.kind === "room" ? "ROOM" : "LIVE"}</span>
    </OpenLive>
  )
}
