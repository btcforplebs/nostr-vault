// "Vault Mesh" on a box's dashboard: one link to the box's Your devices page (#/devices,
// screens/devices/box/BoxDevicesPage.jsx) with how many devices the box has. Off a box there is none: this browser
// links to no device.
import { Section, SettingRow } from "./parts.jsx"
import { DEVICES_HASH } from "../../screens/devices/device-words.js"

/** One row to the page. `value`: the line beside it (the box counts its devices), null while it looks. `error`: why
 *  the devices couldn't be read (a box's refusal). */
export function YourDevicesView({ value, error }) {
  return (
    <Section title="Vault Mesh">
      <SettingRow icon="antenna" title="Vault Mesh" value={value} href={DEVICES_HASH} />
      {error && <div class="dash-row"><span class="dash-sub" role="alert">{error}</span></div>}
    </Section>
  )
}
