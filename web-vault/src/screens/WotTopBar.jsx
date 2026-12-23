// The Web of Trust tab's top bar, as the iPhone's (TrustWebView+WOTTabBar, +Search): on the left one glass pill, the
// layer's icon + name + chevron, that opens the layers with their counts and Rebuild your web; on the right one glass
// capsule with Search (WotSearch.jsx) and the Follow you back filter. Talk with you and Live arrivals are left out: the browser
// keeps no history of who you talk with, and has no relay of its own streaming new notes to fly.
import { useEffect, useRef, useState } from "preact/hooks"
import { LAYERS } from "../net/wot.js"
import { HOP_LAYERS, LOCKED_LINE } from "../net/wot-hop-layers.js"
import { WotIcon } from "./wot-icons.jsx"
export { WOT_ICON, WotIcon } from "./wot-icons.jsx"

/** "15K", as the iPhone's layer menu counts. */
export const compact = n => n.toLocaleString(undefined, { notation: "compact" })

/** Closes a popup on a tap outside `ref` or on Escape, while `open`. */
function useDismiss(open, setOpen, ref) {
  useEffect(() => {
    if (!open) return
    const away = e => { if (!ref.current?.contains(e.target)) setOpen(false) }
    const esc = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", esc)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", esc) }
  }, [open])
}

/** The left pill (layerMenu): the picked layer; its menu lists each with "Title · 15K", then Hop 3, 4 and 5 (greyed while
 *  `locked(id)`: picking one calls `onLocked` instead), then Your ranking and Rebuild your web. A count that is null shows no number.
 *  `missing` is how many follows' lists didn't come back, said under Rebuild. */
export function LayerMenu({ layer, counts, onPick, onRebuild, rebuilding, missing, locked = () => true, onLocked = () => {}, onRanking }) {
  const [open, setOpen] = useState(false)
  const ref = useRef(null)
  useDismiss(open, setOpen, ref)
  const title = [...LAYERS, ...HOP_LAYERS].find(([id]) => id === layer)?.[1] ?? "Everyone"
  const n = counts?.[layer]
  return (
    <div class="wot-layer-menu" ref={ref}>
      <button type="button" class="wot-pill wot-layer-pill" aria-haspopup="menu" aria-expanded={open}
        aria-label={`Showing: ${title}${n != null ? `, ${n.toLocaleString()} people` : ""}`} onClick={() => setOpen(!open)}>
        <span class="wot-layer-icon"><WotIcon name={layer} /></span>
        <span class="wot-layer-name">{title}</span>
        <svg class="wot-chevron" viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="3"
          stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M6 9l6 6 6-6" /></svg>
      </button>
      {open && <div class="wot-menu" role="menu" aria-label="Showing">
        {LAYERS.map(([id, name]) => (
          <button key={id} type="button" role="menuitemradio" aria-checked={layer === id} class={layer === id ? "on" : ""}
            onClick={() => { setOpen(false); onPick(id) }}>
            <span class="check" aria-hidden="true">{layer === id ? "✓" : ""}</span>
            <WotIcon name={id} size={17} /><span>{name}{counts?.[id] != null ? ` · ${compact(counts[id])}` : ""}</span>
          </button>
        ))}
        {HOP_LAYERS.map(([id, name]) => {
          const off = locked(id)
          return (
            <button key={id} type="button" role="menuitemradio" aria-checked={layer === id}
              class={[layer === id && "on", off && "locked"].filter(Boolean).join(" ")} title={off ? LOCKED_LINE : undefined}
              onClick={() => { setOpen(false); off ? onLocked(id) : onPick(id) }}>
              <span class="check" aria-hidden="true">{layer === id ? "✓" : ""}</span>
              <WotIcon name={id} size={17} /><span>{name}{!off && counts?.[id] != null ? ` · ${compact(counts[id])}` : ""}</span>
            </button>
          )
        })}
        <span class="wot-menu-sep" role="separator" />
        {onRanking && <button type="button" role="menuitem" onClick={() => { setOpen(false); onRanking() }}>
          <span class="check" aria-hidden="true" /><WotIcon name="everyone" size={17} /><span>Your ranking</span>
        </button>}
        <button type="button" role="menuitem" disabled={rebuilding} onClick={() => { setOpen(false); onRebuild() }}>
          <span class="check" aria-hidden="true" />
          <WotIcon name="rebuild" size={17} />
          <span>{rebuilding ? "Rebuilding…" : "Rebuild your web"}
            {missing > 0 && !rebuilding && <small>{missing === 1 ? "1 follow's list didn't arrive" : `${missing.toLocaleString()} follows' lists didn't arrive`}</small>}</span>
        </button>
      </div>}
    </div>
  )
}

/** The right capsule: Search, then Follow you back (a filter: the people it leaves out go dim). */
export function WotToolbar({ searchOpen, onSearch, followsBack, onFollowsBack, listOpen = false, onList }) {
  return (
    <div class="wot-pill wot-tools" role="toolbar" aria-label="Web of Trust tools">
      <button type="button" class={`wot-tool${searchOpen ? " on" : ""}`} aria-pressed={searchOpen} title="Search" aria-label="Search" onClick={onSearch}>
        <WotIcon name="search" />
      </button>
      <span class="wot-tool-divider" aria-hidden="true" />
      <button type="button" class={`wot-tool${followsBack ? " on" : ""}`} aria-pressed={followsBack} title="Follow you back" aria-label="Follow you back" onClick={onFollowsBack}>
        <WotIcon name="followsBack" />
      </button>
      {onList && <>
        <span class="wot-tool-divider" aria-hidden="true" />
        <button type="button" class={`wot-tool${listOpen ? " on" : ""}`} aria-pressed={listOpen} title="See your web as a list" aria-label="See your web as a list" onClick={onList}>
          <svg viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" aria-hidden="true"><path d="M8 6h12M8 12h12M8 18h12M4 6h.01M4 12h.01M4 18h.01" /></svg>
        </button>
      </>}
    </div>
  )
}
