// Vault Mesh › On your box: your devices the box knows, Remove on each, and Add a device (PairDeviceSection.jsx).
// `state`: the devices call's { value } | { error }. `api`: a boxApi, for adding and Remove; without one the list is
// read-only. `onChanged`: reload the devices after one is added or removed. The box's own ID is at the page's bottom.
import { useState } from "preact/hooks"
import { Part } from "../../../box/sections/Parts.jsx"
import { PairDeviceSection } from "./PairDeviceSection.jsx"
import { UNSAVED } from "../../../box/pair-device.js"
import { ago } from "../../../box/format.js"
import { boxDeviceWords } from "../device-words.js"

export function DevicesSection({ state, api, onChanged }) {
  const devices = state?.value
  return (
    <Part title="On your box" state={state}>
      {devices && <Devices devices={devices} api={api} onChanged={onChanged} />}
    </Part>
  )
}

function Devices({ devices, api, onChanged }) {
  const list = Array.isArray(devices.devices) ? devices.devices : []
  const paired = devices.paired === true
  const [removing, setRemoving] = useState(null)
  const [error, setError] = useState(null)
  const remove = async d => {
    const { title } = boxDeviceWords(d, ago)
    if (!confirm(`Remove ${title}? It can't reach the box any more until you add it again.`)) return
    setRemoving(d.npub); setError(null)
    try { await api.removeDevice(d.npub); onChanged?.() } catch (e) { setError(String(e?.message ?? e)) }
    setRemoving(null)
  }
  return (
    <div class="settings-rows">
      {paired
        ? <p class="muted small box-pad">Devices you add here reach the box, and the box keeps a copy of your posts from them. The box has no key of yours; it only keeps and passes on what you sign.</p>
        : <p class="muted small box-pad">To add it, open Vault Mesh on your phone or computer and add this box there. The box has no key of yours; it only keeps and passes on what you sign.</p>}
      {list.length === 0 && <p class="muted small box-pad">{paired ? "No devices added yet." : "None of your devices has reached the box yet."}</p>}
      {list.map(d => {
        const w = boxDeviceWords(d, ago)
        return (
          <div key={d.npub} class="settings-row box-row">
            <span class="settings-title">{w.title}<span class="muted small box-sub">{w.sub}</span></span>
            {paired && api && <button type="button" class="small" disabled={removing === d.npub} onClick={() => remove(d)}>{removing === d.npub ? "Removing…" : "Remove"}</button>}
          </div>
        )
      })}
      {devices.unsaved && <p class="error small box-pad" role="alert">{UNSAVED}</p>}
      {error && <p class="error small box-pad" role="alert">{error}</p>}
      {api && <PairDeviceSection api={api} onPaired={onChanged} unsaved={devices.unsaved === true} />}
    </div>
  )
}
