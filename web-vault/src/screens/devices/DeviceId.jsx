// A device's ID, small, at the bottom of a box's Your devices page (box/BoxDevicesPage.jsx).
import { useState } from "preact/hooks"
import { shortId } from "./device-words.js"

/** The device's ID, small, at the bottom (plan §2.3). */
export function DeviceId({ npub, label = "Device ID" }) {
  const [copied, setCopied] = useState(false)
  if (!npub) return null
  const copy = () => navigator.clipboard?.writeText(npub).then(() => { setCopied(true); setTimeout(() => setCopied(false), 1500) }).catch(() => {})
  return (
    <section class="settings-group device-id">
      <div class="section-label">{label}</div>
      <div class="settings-rows">
        <div class="settings-row">
          <span class="settings-title mono" title={npub}>{shortId(npub)}</span>
          <button type="button" class="small" onClick={copy}>{copied ? "Copied" : "Copy"}</button>
        </div>
      </div>
    </section>
  )
}
