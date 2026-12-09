// The Post button's fan (Logen 12-04): press the floating Post button and hold, or slide up from it, and the kinds of
// post the composer writes open as a quarter circle around it; slide onto one and let go, and Compose opens already set
// to that kind. A tap still opens Compose as a note, as before. The Apple (Tal) and Android (Tao) apps fan the same.
// The kinds are New Post's own (compose/ComposeKinds.jsx COMPOSE_TYPES), in the apps' fan order (FAN_ORDER, Logen 12-04):
// Note sits straight above the button, where a slide up from the thumb lands, then Poll, Article and Recipe round to
// the left, Highlight then Song and Episode (Logen 2026-12-06, Apple PostFanKind.song/.episode #3172) last. Neither is a
// composer kind: Song opens the song publish form (#/song, screens/song/SongPublishScreen.jsx), Episode the episode form
// (#/episode, screens/podcasts/PodcastEpisodeScreen.jsx; your account is the show, "Publish as me" #3132). The composer's own switcher keeps its order.
// The gesture and its timing are the dock's (AccountSwitch.jsx holdHandlers, as the tab menus in DockTabMenu.jsx);
// only the hit test differs: on a fan the direction of the slide picks, not the row under the finger, from any distance
// past a short dead zone (Logen 2026-12-08), so a quick flick picks; letting go in the dead zone or sliding back down
// picks nothing. Opening and closing are gentle (Logen 2026-12-08, Apple PostFanOverlay): the scrim fades in as the kinds
// bloom out of the button one after another, and out as they fold back in reverse; the fan stays drawn through the fold.
import { createPortal } from "preact/compat"
import { useEffect, useRef, useState } from "preact/hooks"
import { holdHandlers } from "./AccountSwitch.jsx"
import { FEED_ICON } from "./FeedPickerMenu.jsx"
import { COMPOSE_TYPES, composeHref } from "../screens/compose/compose-types.js"
import { RELAYS_COMPOSE_TYPES, composeHrefFor, composeRelaysNow } from "../net/relays-feed.js"
import "../styles/post-fan.css"

/** From the button's centre to each kind's centre, in px. */
export const FAN_RADIUS = 216 // seven bubbles 15° apart, 56 px between centres (Apple 176 -> 208 for seven)
/** Closer to the button than this, nothing is marked: the finger hasn't picked a way yet. */
export const FAN_DEAD_PX = 44
/** This many degrees beyond either end, the slide points away from the fan (or back down). */
export const FAN_END_SLOP_DEG = 12
/** How long the fold takes before the fan leaves the page, ms: the last kind's fold (160 ms after up to 5 × 20 ms of
 *  stagger) and the scrim's 220 ms fade both fit. */
export const FAN_CLOSE_MS = 280

export const PENCIL = "M11 4H6a2 2 0 0 0-2 2v12a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2v-5M18.5 2.5a2.1 2.1 0 0 1 3 3L12 15l-4 1 1-4z"
const ICON = {
  note: PENCIL,
  article: FEED_ICON.articles,
  recipe: FEED_ICON.recipes,
  poll: FEED_ICON.polls,
  highlight: "M9 11l-6 6v3h9l3-3M22 12l-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4", // highlighter
  song: "M9 18V5l12-2v13M9 18a3 3 0 1 1-6 0 3 3 0 0 1 6 0zM21 16a3 3 0 1 1-6 0 3 3 0 0 1 6 0z", // music note
  episode: "M12 2a3 3 0 0 0-3 3v7a3 3 0 0 0 6 0V5a3 3 0 0 0-3-3zM19 10v2a7 7 0 0 1-14 0v-2M12 19v3", // mic
}

/** Fan kinds that open their own page, not Compose: [id, title, href]. */
export const FAN_EXTRAS = [["song", "Song", "#/song"], ["episode", "Episode", "#/episode"]]

/** The fan's order, nearest the thumb first, as the Apple and Android fans. A kind not named here goes last. */
export const FAN_ORDER = ["note", "poll", "article", "recipe", "highlight", "song", "episode"]
const fanRank = id => { const i = FAN_ORDER.indexOf(id); return i < 0 ? FAN_ORDER.length : i }

/** The fan's kinds, nearest the thumb first: [{ id, title, href, icon }]. `extras` (FAN_EXTRAS with the composer's own
 *  kinds) carry their own address. */
export const fanKinds = (types = COMPOSE_TYPES, extras = types === COMPOSE_TYPES ? FAN_EXTRAS : []) =>
  [...types, ...extras].sort(([a], [b]) => fanRank(a) - fanRank(b)).map(([id, title, href]) => ({ id, title, href: href ?? composeHref(id), icon: ICON[id] ?? PENCIL }))

/** Where each of `n` kinds sits from the button's centre: [{ x, y }] (screen px, y down), the first straight up, the
 *  last straight left, evenly between. */
export function fanSpots(n, r = FAN_RADIUS) {
  const step = n > 1 ? 90 / (n - 1) : 0
  return Array.from({ length: n }, (_, i) => {
    const a = (i * step * Math.PI) / 180
    return { x: Math.round(-r * Math.sin(a) * 10) / 10 || 0, y: Math.round(-r * Math.cos(a) * 10) / 10 || 0 } // no -0
  })
}

/** The kind a finger at (dx, dy) from the button's centre points at, or -1: by direction, once it's past the dead zone,
 *  however far out (a flick past the circle still picks). */
export function fanIndexAt(dx, dy, n) {
  if (!n || Math.hypot(dx, dy) < FAN_DEAD_PX) return -1
  const deg = (Math.atan2(-dx, -dy) * 180) / Math.PI // 0 straight up, 90 straight left
  const step = n > 1 ? 90 / (n - 1) : 90
  if (deg < -step / 2 - FAN_END_SLOP_DEG || deg > 90 + step / 2 + FAN_END_SLOP_DEG) return -1
  return Math.min(n - 1, Math.max(0, Math.round(deg / step)))
}

/** holdHandlers' findRow for the fan: of `items` (drawn in fanKinds' order), the one a finger at (x, y) points at from
 *  `centre`, or null. */
export const fanItemAt = (x, y, centre, items) => (centre ? items[fanIndexAt(x - centre.x, y - centre.y, items.length)] ?? null : null)

/** -> { holdProps, fan }: spread holdProps on the Post button, render `fan` next to it. `open` while the fan is up. */
export function usePostFan() {
  const [at, setAt] = useState(null) // the button's centre while open
  const [shown, setShown] = useState(null) // where the fan is drawn: `at`, kept through the fold after it closes
  const btn = useRef(null)
  const handlers = useRef(null)
  if (!handlers.current) {
    const h = holdHandlers(() => setAt(centreOf(btn.current)), {
      onDismiss: () => setAt(null),
      findRow: (x, y) => fanItemAt(x, y, centreOf(btn.current), [...(globalThis.document?.querySelectorAll(".post-fan:not(.closing) .post-fan-item") ?? [])]),
    })
    // A pointer the browser takes away (a scroll, a system gesture) shuts the fan: never left up with the page dimmed.
    handlers.current = { ...h, onPointerCancel: e => { h.onPointerCancel(e); setAt(null) } }
  }
  useEffect(() => () => handlers.current.onPointerCancel(), [])
  useEffect(() => {
    if (at) return setShown(at)
    const t = setTimeout(() => setShown(null), FAN_CLOSE_MS)
    return () => clearTimeout(t)
  }, [at])
  const close = (refocus = false) => { setAt(null); if (refocus) btn.current?.focus() }
  const list = shown && <PostFanMenu at={at ?? shown} closing={!at} onClose={close} />
  const fan = list && globalThis.document?.body ? createPortal(list, document.body) : list
  return { holdProps: { ...handlers.current, ref: btn, draggable: false, "aria-haspopup": "menu", "aria-expanded": at ? "true" : "false" }, fan, open: !!at }
}

const centreOf = el => {
  const r = el?.getBoundingClientRect?.()
  return r ? { x: r.left + r.width / 2, y: r.top + r.height / 2 } : null
}

/** The Post button's glyph: its pencil while shut; a + that turns into a × while the fan is open (post-fan.css). */
export const PostFanGlyph = () => (
  <span class="post-fan-glyph" aria-hidden="true">
    <svg class="post-fan-glyph-shut" viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round"><path d={PENCIL} /></svg>
    <svg class="post-fan-glyph-open" viewBox="0 0 24 24" width="17" height="17" fill="none" stroke="currentColor" stroke-width="2.6" stroke-linecap="round"><path d="M12 5v14M5 12h14" /></svg>
  </span>
)

/** fanKinds, with Note and Poll opened for the Relays feed's relays while it is shown (net/relays-feed.js). */
export const fanKindsFor = (relays, kinds = fanKinds()) =>
  (relays?.length ? kinds.map(k => (RELAYS_COMPOSE_TYPES.includes(k.id) ? { ...k, href: composeHrefFor(k.id, relays) } : k)) : kinds)

function PostFanMenu({ at, closing, onClose }) {
  const ref = useRef()
  const kinds = fanKindsFor(composeRelaysNow())
  const spots = fanSpots(kinds.length)
  useEffect(() => {
    if (closing) return
    const items = () => [...(ref.current?.querySelectorAll(".post-fan-item") ?? [])]
    items()[0]?.focus({ preventScroll: true })
    const away = e => { if (!ref.current?.contains(e.target)) onClose() }
    const key = e => {
      if (e.key === "Escape" || e.key === "Tab") { e.preventDefault(); onClose(true) }
      // Round the arc as it's drawn: Up and Right towards Note (on top), Down and Left towards Highlight.
      const way = { ArrowUp: -1, ArrowRight: -1, ArrowDown: 1, ArrowLeft: 1 }[e.key]
      if (way) {
        const all = items(), i = all.indexOf(document.activeElement)
        all[(i + way + all.length) % all.length]?.focus()
        e.preventDefault()
      }
    }
    // Next tick: the pointerdown that opened it must not close it.
    const t = setTimeout(() => addEventListener("pointerdown", away), 0)
    addEventListener("keydown", key, true)
    return () => { clearTimeout(t); removeEventListener("pointerdown", away); removeEventListener("keydown", key, true) }
  }, [closing])
  const pick = k => { onClose(); location.hash = k.href }
  return (
    <>
      <div class={closing ? "post-fan-scrim closing" : "post-fan-scrim"} aria-hidden="true" />
      <div class={closing ? "post-fan closing" : "post-fan"} role="menu" aria-label="New post" aria-hidden={closing ? "true" : undefined} ref={ref}
        style={{ left: `${at.x}px`, top: `${at.y}px`, "--n": kinds.length }}>
        {kinds.map((k, i) => (
          <button key={k.id} type="button" role="menuitem" class={`post-fan-item post-fan-${k.id}`} onClick={() => pick(k)}
            style={{ "--x": `${spots[i].x}px`, "--y": `${spots[i].y}px`, "--ux": spots[i].x / FAN_RADIUS, "--uy": spots[i].y / FAN_RADIUS, "--i": i }}>
            <span class="post-fan-bubble">
              <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={k.icon} /></svg>
            </span>
            <span class="post-fan-label">{k.title}</span>
          </button>
        ))}
      </div>
    </>
  )
}
