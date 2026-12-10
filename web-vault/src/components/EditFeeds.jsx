// More feeds, the picker's last row (was Edit Feeds, iPhone Views/Feed/FeedMenuEditor.swift): every feed. Tap a feed's
// name to open it; tap its star to put it in the picker or take it out (ten at most, net/feed-stars.js); drag its handle
// (or focus the handle and press ↑ / ↓) to move it. Following is always starred. Every change is saved at once
// (net/feeds.js saveMenu); unstarring the feed you're on leaves you on it, as it is still here.
import { useEffect, useRef, useState } from "preact/hooks"
import { FEED_ICON, LIST_ICON, Icon } from "./FeedPickerMenu.jsx"
import { PINNED_FEED, menuFeeds, moveItem } from "../net/feeds.js"
import { MAX_STARRED, MORE_FEEDS, defaultStars, starredIds, toggleStar } from "../net/feed-stars.js"

if (import.meta.env) import("../styles/edit-feeds.css")

const HANDLE_ICON = "M4 8h16M4 12h16M4 16h16"
const STAR_ICON = "M12 3l2.8 5.7 6.2.9-4.5 4.4 1.1 6.2L12 17.3 6.4 20.2l1.1-6.2L3 9.6l6.2-.9z"

/** `feeds`: every feed in its default order. `menu`: { order, hidden, starred }. `onChange(menu)` on every change.
 *  `current`: the feed shown; `onPick(id)` opens one. */
export function EditFeeds({ feeds, menu, onChange, onClose, current = null, onPick }) {
  const rows = menuFeeds(feeds, menu)
  const ids = rows.map(r => r.id)
  const starredCount = rows.filter(r => r.shown).length
  const full = starredCount >= MAX_STARRED
  const isDefault = defaultStars(feeds, menu) && ids.every((id, i) => id === feeds[i].id)
  const [note, setNote] = useState("") // said aloud (and shown) when an eleventh star is refused
  const box = useRef(null), list = useRef(null)
  const [dragging, setDragging] = useState(null)
  const [moved, setMoved] = useState(null) // the handle moved by ↑ / ↓, which keeps focus
  useEffect(() => { box.current?.querySelector(".edit-feeds-done")?.focus() }, [])

  const flip = id => {
    const next = toggleStar(feeds, menu, id)
    if (next) { setNote(""); onChange(next) }
    else if (id !== PINNED_FEED) setNote(`${MAX_STARRED} feeds is the most. Unstar one first.`)
  }
  const move = (from, to) => {
    if (to < 0 || to >= ids.length || to === from) return
    // The stars are written out first: an order with no stars reads as a menu saved before stars (feed-stars.js).
    onChange({ ...menu, hidden: [], starred: starredIds(feeds, menu), order: moveItem(ids, from, to) })
  }
  // Pointer drag on the handle, for a mouse and a finger alike: the row follows the row under the pointer. The moves are
  // heard on the window, as reordering moves the row's node and a finger's events can stop reaching the handle.
  useEffect(() => {
    if (dragging === null) return
    const over = e => {
      const els = [...(list.current?.children ?? [])]
      const to = els.findIndex(el => { const r = el.getBoundingClientRect(); return e.clientY >= r.top && e.clientY < r.bottom })
      if (to >= 0) move(ids.indexOf(dragging), to)
    }
    const end = () => setDragging(null)
    addEventListener("pointermove", over); addEventListener("pointerup", end); addEventListener("pointercancel", end)
    return () => { removeEventListener("pointermove", over); removeEventListener("pointerup", end); removeEventListener("pointercancel", end) }
  }, [dragging, menu])
  const startDrag = (e, id) => {
    e.preventDefault()
    setMoved(null)
    setDragging(id)
  }
  const keys = (e, i) => {
    if (e.key !== "ArrowUp" && e.key !== "ArrowDown") return
    e.preventDefault()
    setMoved(ids[i])
    move(i, i + (e.key === "ArrowUp" ? -1 : 1))
  }
  // Keeps focus on the handle that moved (the list may have moved its node), so ↑ / ↓ can be pressed again.
  useEffect(() => { if (moved) list.current?.querySelector(`[data-id="${moved}"]`)?.focus() }, [ids.join()])

  return (
    <div class="edit-feeds-backdrop" onClick={onClose}>
      <div class="edit-feeds" role="dialog" aria-modal="true" aria-labelledby="edit-feeds-title" ref={box}
        onClick={e => e.stopPropagation()} onKeyDown={e => { if (e.key === "Escape") onClose() }}>
        <div class="edit-feeds-head">
          <span />
          <strong id="edit-feeds-title">{MORE_FEEDS}</strong>
          <button type="button" class="edit-feeds-done" onClick={onClose}>Done</button>
        </div>
        <p class="edit-feeds-count" aria-live="polite">{note || `${starredCount} of ${MAX_STARRED} starred. Starred feeds are in the picker.`}</p>
        <ul class="edit-feeds-list" ref={list}>
          {rows.map((f, i) => {
            const pinned = f.id === PINNED_FEED
            const refused = !f.shown && full
            return (
              <li key={f.id} class={`${f.shown ? "shown" : ""}${dragging === f.id ? " dragging" : ""}${current === f.id ? " current" : ""}`}>
                <button type="button" class={`edit-feeds-star${pinned ? " pinned" : ""}`} aria-pressed={f.shown} aria-disabled={pinned || refused}
                  aria-label={`Star ${f.label}`} title={pinned ? "Always starred" : f.shown ? "Unstar: take it out of the picker" : refused ? `${MAX_STARRED} feeds is the most` : "Star: put it in the picker"}
                  onClick={() => flip(f.id)}>
                  <svg viewBox="0 0 24 24" width="20" height="20" fill={f.shown ? "currentColor" : "none"} stroke="currentColor" stroke-width="2"
                    stroke-linejoin="round" aria-hidden="true"><path d={STAR_ICON} /></svg>
                </button>
                <button type="button" class="edit-feeds-row" aria-current={current === f.id ? "true" : undefined}
                  onClick={() => { onPick?.(f.id); onClose() }}>
                  <span class="edit-feeds-icon"><Icon d={FEED_ICON[f.id] ?? LIST_ICON} size={17} /></span>
                  <span class="edit-feeds-name">{f.label}</span>
                  <span class="edit-feeds-check" aria-hidden="true">{current === f.id ? "✓" : ""}</span>
                </button>
                <button type="button" class="edit-feeds-handle" aria-label={`Move ${f.label}`} title="Drag, or press ↑ / ↓"
                  data-id={f.id}
                  onPointerDown={e => startDrag(e, f.id)} onKeyDown={e => keys(e, i)}>
                  <Icon d={HANDLE_ICON} size={17} />
                </button>
              </li>
            )
          })}
        </ul>
        <p class="edit-feeds-foot">Tap a feed to open it. Star up to {MAX_STARRED} for the picker. Drag to change the order. Following is always starred.</p>
        <button type="button" class="edit-feeds-reset" disabled={isDefault} onClick={() => { setNote(""); onChange({ order: [], hidden: [], starred: null }) }}>
          Reset to Default
        </button>
      </div>
    </div>
  )
}
