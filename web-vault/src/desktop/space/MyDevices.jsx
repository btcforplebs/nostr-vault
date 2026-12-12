// Your devices: a "Your space" panel. The same rows, names and words as the Your devices page (screens/devices/):
// each of your devices with Connected or when it was last seen, read again every REFRESH_MS while the page is in front
// and not while it is hidden (useDevices.js). Twin of the iPad's MyDevicesPanel.swift. Reads only; each row opens
// that device's page.
import { useDevices } from "../../screens/devices/useDevices.js"
import { DeviceRow } from "../../screens/devices/DeviceRow.jsx"
import { pageRows, connectedCount, DEVICES_HASH } from "../../screens/devices/device-words.js"
import { deviceStatus } from "./my-devices.js"
import { pairedDevices } from "../../net/pair-devices.js"
import "../../styles/my-devices.css"

/** Kept for the space's card source (widget-sources.jsx). */
export const useMyDevices = useDevices

export function MyDevices({ ctx, open: shown = true, tools = null }) {
  const data = useDevices(ctx)
  const now = Math.floor(Date.now() / 1000)
  let paired = []
  try { paired = pairedDevices() } catch {}
  const rows = data ? pageRows(data.devices, paired).map(r => ({ ...r, s: deviceStatus(data.adverts.get(r.hex), now, { checked: data.checked }) })) : []
  const count = connectedCount(rows.map(r => r.s))
  return (
    <section class={shown ? "sp-panel my-devices devices-page" : "sp-panel my-devices devices-page closed"} aria-label="Your devices">
      <header class="sp-head">
        <span class="sp-icon" aria-hidden="true">📱</span>
        <h3>Your devices</h3>
        {rows.length > 0 && <span class="md-count" role="img" aria-label={count}>{count.replace(/ of /, "/").replace(/ connected$/, "")}</span>}
        {tools}
      </header>
      <div class="sp-rows">
        {!data ? <p class="sp-empty">Checking…</p>
          : !rows.length ? <p class="sp-empty">No devices yet. Add one under Your devices.</p>
          : rows.map(r => <DeviceRow key={r.hex} r={r} now={now} />)}
      </div>
      <a class="sp-foot" href={DEVICES_HASH}>Your devices ›</a>
    </section>
  )
}
