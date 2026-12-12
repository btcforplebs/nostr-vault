// Settings › Media & Cache › Low Data: Auto, On or Off (net/low-data.js). The same segmented picker as Upload Quality.
// No (i): the iPhone has no help words for it yet (settings-help.js keeps the iPhone's words only).
import { useState } from "preact/hooks"
import { lowDataMode, meteredLink, setLowDataMode } from "../net/low-data.js"

export const LOW_DATA_CHOICES = [{ value: "auto", label: "Auto" }, { value: "on", label: "On" }, { value: "off", label: "Off" }]

/** The note under the picker. `metered`: what the browser says about the link now (Auto only). */
export function lowDataNote(mode, metered) {
  const what = "Avatars and photos use small copies, big photos wait for a tap, and videos show a still until you tap them."
  if (mode === "on") return `On. ${what}`
  if (mode === "off") return "Off. Photos load in full and videos up to 10 MB load ahead, whatever the connection."
  return `Auto: on when your browser says the connection is slow, metered or cellular${metered ? " (it does now)" : ""}. ${what} Safari doesn't say, so on an iPhone turn it On.`
}

export function LowDataPicker() {
  const [value, setValue] = useState(() => lowDataMode())
  const pick = v => { setLowDataMode(v); setValue(lowDataMode()) }
  return (
    <>
      <div class="settings-row static send-delay">
        <span class="settings-title"><span id="low-data-label">Low Data</span></span>
        <div class="seg-pill" role="radiogroup" aria-labelledby="low-data-label">
          {LOW_DATA_CHOICES.map(c => (
            <button key={c.value} type="button" role="radio" aria-checked={value === c.value} class={value === c.value ? "on" : ""} onClick={() => pick(c.value)}>{c.label}</button>
          ))}
        </div>
      </div>
      <p class="settings-note muted small" aria-live="polite">{lowDataNote(value, meteredLink())}</p>
    </>
  )
}
