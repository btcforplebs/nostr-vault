// The search bar the Vault tab and the Web of Trust page share (the iPhone's VaultSearchBar, the one Logen tuned the
// animation on): it opens out of the magnifying glass on the right, a circle that widens into the bar while the field
// fades in, and the ✕ where the glass was folds it back into the circle before `onClose` runs. Only the bar's clip and
// the field's opacity move (search-bar.css), so nothing around it relays out mid-animation. Escape clears what is
// typed, then closes. Vault search and WoT search differ only in their results (VaultSearch.jsx, WotSearch.jsx).
import { useEffect, useRef, useState } from "preact/hooks"
if (import.meta.env) import("../styles/search-bar.css")

/** How long the fold back takes before `onClose` (Motion.expand's 0.38 s response; search-bar.css). */
export const FOLD_MS = 380
const GLASS = "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM20.5 20.5 16 16"
const CROSS = "M18 6 6 18M6 6l12 12"
const Glyph = ({ d, class: cls }) => <svg class={cls} viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={d} /></svg>

export function SearchBar({ text, setText, onSubmit, onClose, onClear, placeholder, label = placeholder, focusRequest = 0 }) {
  const [open, setOpen] = useState(false)
  const field = useRef(null)
  const folding = useRef(null)
  // Drawn closed first, then opened on the next frame, so the browser has a circle to widen from.
  useEffect(() => {
    field.current?.focus({ preventScroll: true }) // at once: a phone raises its keyboard only for a focus near the tap
    let r2
    const r1 = requestAnimationFrame(() => { r2 = requestAnimationFrame(() => setOpen(true)) })
    return () => { cancelAnimationFrame(r1); cancelAnimationFrame(r2); clearTimeout(folding.current) }
  }, [])
  useEffect(() => { if (focusRequest) field.current?.focus() }, [focusRequest])
  const close = () => {
    if (folding.current) return
    field.current?.blur(); setOpen(false)
    folding.current = setTimeout(onClose, FOLD_MS)
  }
  const clear = () => { (onClear ?? (() => setText("")))(); field.current?.focus() }
  return (
    <form class={`search-bar${open ? " open" : ""}`} role="search" onSubmit={e => { e.preventDefault(); onSubmit?.(text) }}>
      <span class="search-bar-field">
        <input ref={field} type="search" value={text} onInput={e => setText(e.currentTarget.value)} placeholder={placeholder} aria-label={label}
          enterkeyhint="search" autocapitalize="off" autocorrect="off" spellcheck={false}
          onKeyDown={e => { if (e.key === "Escape") { e.preventDefault(); text ? clear() : close() } }} />
        {text && <button type="button" class="search-bar-clear" aria-label="Clear search" onClick={clear}>
          <svg viewBox="0 0 24 24" width="12" height="12" fill="none" stroke="currentColor" stroke-width="3" stroke-linecap="round" aria-hidden="true"><path d="M16 8l-8 8M8 8l8 8" /></svg>
        </button>}
      </span>
      <button type="button" class="search-bar-close" aria-label="Close search" title="Close search" onClick={close}>
        <Glyph class="glass" d={GLASS} /><Glyph class="cross" d={CROSS} />
      </button>
    </form>
  )
}
