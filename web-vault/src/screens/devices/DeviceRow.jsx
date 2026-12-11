// One row of Your devices (the page, the Your space panel): the dot, the name, its kind and Connected or Last seen, and
// it opens that device's page. `r`: a device-words.js pageRows row with its status `s`.
import { deviceHash, statusWords } from "./device-words.js"
import "../../styles/devices.css"

export function DeviceRow({ r, now }) {
  const st = statusWords(r.s, now)
  return (
    <a class="settings-row device-row" href={deviceHash(r.hex)}>
      <span class={`device-dot ${st.dot}`} role="img" aria-label={st.dot === "on" ? "Connected" : "Not connected"} />
      <span class="settings-title device-text">
        <span class="device-name">{r.title}</span>
        <span class="muted small device-sub">{r.kind} · {st.text}</span>
      </span>
      <span class="settings-chevron" aria-hidden="true">›</span>
    </a>
  )
}
