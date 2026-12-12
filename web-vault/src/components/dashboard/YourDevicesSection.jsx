// "Your devices" on the dashboard: for now one link to the Your devices page (#/devices, screens/devices/DevicesPage.jsx),
// with how many of your devices are connected. The list, Add a device and everything else live on that page (plan
// NV_V35_DEVICES_DASHBOARD_FLOW_2026_12_11.md §2.1); the dashboard's Devices tile comes with the dashboard redesign.
import { Section, SettingRow } from "./parts.jsx"
import { loadMyDevices, deviceStatus } from "../../desktop/space/my-devices.js"
import { useDevices } from "../../screens/devices/useDevices.js"
import { DEVICES_HASH, devicesLinkValue } from "../../screens/devices/device-words.js"

/** Kept for the Dashboard napplet (napplet/DashboardPane.jsx). */
export const useYourDevices = useDevices

export function YourDevicesSection({ ctx, load = loadMyDevices }) {
  const data = useDevices(ctx, load)
  const now = Math.floor(Date.now() / 1000)
  const statuses = data ? data.devices.map(d => deviceStatus(data.adverts.get(d.hex), now, { checked: data.checked })) : null
  return <YourDevicesView statuses={statuses} />
}

/** One row to the page (split out so it can be checked without a render). `statuses`: null while it looks. `value`:
 *  the line instead (a box counts its devices). `error`: why the devices couldn't be read (a box's refusal). */
export function YourDevicesView({ statuses, value = devicesLinkValue(statuses), error }) {
  return (
    <Section title="Your devices">
      <SettingRow icon="antenna" title="Your devices" value={value} href={DEVICES_HASH} />
      {error && <div class="dash-row"><span class="dash-sub" role="alert">{error}</span></div>}
    </Section>
  )
}
