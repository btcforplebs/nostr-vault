// Settings › Relays › "Check well-known relays" (net/dm-extra-switch.js): off by default, one for this browser. Turning it
// off stops those asks at once (net/dm-extra-relays.js).
import { useEffect, useState } from "preact/hooks"
import { onWellKnown, setWellKnown, wellKnownOn, WELL_KNOWN, WELL_KNOWN_LABEL, WELL_KNOWN_NOTE } from "../../net/dm-extra-switch.js"
import { host } from "./relays-draft.js"

export function WellKnownRelaysSection() {
  const [on, setOn] = useState(() => wellKnownOn())
  const [err, setErr] = useState("")
  useEffect(() => onWellKnown(setOn), [])
  const change = e => {
    const box = e.currentTarget
    setErr(setWellKnown(box.checked) ? "" : "Your browser didn't save this setting.")
    box.checked = wellKnownOn()
  }
  return <WellKnownRelaysView on={on} onChange={change} note={WELL_KNOWN_NOTE} relays={WELL_KNOWN} err={err} />
}

/** The section itself, here and on a box (BoxWellKnownRelaysSection.jsx). `children`: what else there is to say. */
export function WellKnownRelaysView({ on, disabled, busy, onChange, note, relays, err, children }) {
  return (
    <section class="settings-group well-known-relays" aria-labelledby="well-known-relays">
      <h3 class="section-label relays-head" id="well-known-relays"><span>Finding messages</span></h3>
      <label class="settings-row static notify-switch">
        <span class="settings-title">{WELL_KNOWN_LABEL}</span>
        <input type="checkbox" role="switch" checked={on} disabled={disabled} aria-busy={busy || undefined} onChange={onChange} aria-describedby="well-known-note" />
      </label>
      <p class="settings-note muted small" id="well-known-note">{note}</p>
      {relays.length > 0 && <ul class="settings-note muted small well-known-list">{relays.map(u => <li key={u}>{host(u)}</li>)}</ul>}
      {err && <p class="settings-note small error" role="alert">{err}</p>}
      {children}
    </section>
  )
}
