// The Podcasts page's filter button, at the right end of the search row (Podcasts page plan 2026-12-01; the web has no
// toolbar slot. iPhone PodcastsToolbarButtons, Android PodcastsToolbarButtons.kt): Show, Sort, Add RSS link… and the
// Share my shows switch. The icon is tinted while anything is not the default, as Music's menus are.
import { useEffect, useRef, useState } from "preact/hooks"
import { PodcastShareSwitch } from "./PodcastShareSwitch.jsx"
import { PODCAST_SHOWS, PODCAST_SORTS, isDefaultView } from "./podcasts-tab-state.js"

export function PodcastsFilterMenu({ ctx, view, onView, subs, onAdd }) {
  const [open, setOpen] = useState(false)
  const ref = useRef(null)
  useEffect(() => {
    if (!open) return
    const away = e => { if (!ref.current?.contains(e.target)) setOpen(false) }
    const esc = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", esc)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", esc) }
  }, [open])
  const changed = !isDefaultView(view)
  const pick = next => { setOpen(false); onView({ ...view, ...next }) }
  const item = (group, o, checked) => (
    <button key={o.id} type="button" role="menuitemradio" aria-checked={checked} onClick={() => pick({ [group]: o.id })}>
      <span class="check" aria-hidden="true">{checked ? "✓" : ""}</span><span>{o.label}</span>
    </button>
  )
  return (
    <div class="podcast-filter" ref={ref}>
      <button type="button" class={`podcast-filter-button${changed ? " on" : ""}`} aria-haspopup="menu" aria-expanded={open}
        aria-label={changed ? "Filter and sort (changed)" : "Filter and sort"} title="Filter and sort" onClick={() => setOpen(!open)}>
        <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" aria-hidden="true">
          <path d="M4 7h16M7 12h10M10 17h4" />
        </svg>
      </button>
      {open && (
        <div class="podcast-menu" role="menu" aria-label="Filter and sort">
          <p class="podcast-menu-head" role="presentation">Show</p>
          {PODCAST_SHOWS.map(o => item("show", o, view.show === o.id))}
          <div class="podcast-menu-sep" role="separator" />
          <p class="podcast-menu-head" role="presentation">Sort</p>
          {PODCAST_SORTS.map(o => item("sort", o, view.sort === o.id))}
          {view.sort === "newest" && <p class="muted small podcast-menu-note">Shows not loaded yet keep their place.</p>}
          <div class="podcast-menu-sep" role="separator" />
          {!ctx?.signer?.readOnly && (
            <button type="button" role="menuitem" onClick={() => { setOpen(false); onAdd() }}>
              <span class="check" aria-hidden="true">+</span><span>Add RSS link…</span>
            </button>
          )}
          <PodcastShareSwitch ctx={ctx} s={subs} />
        </div>
      )}
    </div>
  )
}
