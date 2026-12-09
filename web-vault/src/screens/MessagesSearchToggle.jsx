// Messages' search behind a magnifier (Logen 079b2e26 + 82a62fad; Apple #3012 Views/DM/MessagesSearchToggle.swift):
// a button at the top right; the field shows only once it is tapped, focused, and Cancel (or Escape on an empty
// field) puts it away, cleared. The search itself is unchanged: on this device only (net/dm-search.js).
import { useEffect, useRef } from "preact/hooks"
import { MessagesSearch } from "./MessagesTools.jsx"

const LOOK = <svg viewBox="0 0 24 24" width="20" height="20" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" aria-hidden="true"><path d="M10.5 17a6.5 6.5 0 1 0 0-13 6.5 6.5 0 0 0 0 13zM20 20l-4.8-4.8" /></svg>

/** The magnifier in the header. `label` names what it searches ("Search messages", "Search requests"). */
export function MessagesSearchButton({ open, onOpen, label = "Search messages" }) {
  return (
    <button type="button" class="dm-requests-btn dm-search-btn" aria-label={label} title={label} aria-expanded={open} onClick={onOpen}>
      {LOOK}
    </button>
  )
}

/** The field, shown once the magnifier is tapped: focused as it opens; Cancel clears it and puts it away. */
export function MessagesSearchBar({ value, onInput, label, onClose }) {
  const ref = useRef(null)
  useEffect(() => { ref.current?.querySelector("input")?.focus() }, [])
  const close = () => { onInput(""); onClose() }
  // MessagesSearch clears a typed query on Escape (and says so with preventDefault); Escape on an empty field closes.
  const key = e => { if (e.key === "Escape" && !e.defaultPrevented && !value) { e.preventDefault(); close() } }
  return (
    <div class="dm-search-row" ref={ref} onKeyDown={key}>
      <MessagesSearch value={value} onInput={onInput} label={label} />
      <button type="button" class="dm-search-cancel" onClick={close}>Cancel</button>
    </div>
  )
}
