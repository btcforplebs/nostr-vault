// The Box screen's sections, folded into the Vault Dashboard in box mode (One Vault W1, spec §2.3): Status under the
// status card, a link to Your devices (#/devices, screens/devices/box/BoxDevicesPage.jsx), Storage and Move vault to… in In your vault, Public on the web in
// Vault settings, Update in Advanced. `box`: useBoxDashboard's answer. Each section still loads on its own.
import { StatusSection } from "./sections/StatusSection.jsx"
import { StorageSection } from "./sections/StorageSection.jsx"
import { PublicSection } from "./sections/PublicSection.jsx"
import { UpdateSection } from "./sections/UpdateSection.jsx"
import { YourDevicesView } from "../components/dashboard/YourDevicesSection.jsx"
import { deviceNames } from "../screens/devices/device-words.js"
import { TrustRankingSection } from "./sections/TrustRankingSection.jsx"
if (import.meta.env) import("./box.css")

export const BoxStatusDetails = ({ box }) => <div class="box-fold"><StatusSection state={box.data.status} /></div>

// The engine's trust ranking, distant posts and each device's hand-off, under Status (desktop Vault status, step 4).
export const BoxTrustRanking = ({ box }) => (
  <div class="box-fold"><TrustRankingSection state={box.data.vaultStatus} names={deviceNames(box.data.devices)} /></div>
)

// Your devices on a box: a link to the page, where the box's devices, Add a device, Remove and Copy now are.
export const BoxDevices = ({ box }) => {
  const list = box.data.devices?.value?.devices
  // The box doesn't say which are connected now, so the link counts them.
  return <YourDevicesView value={Array.isArray(list) ? (list.length ? `${list.length} device${list.length === 1 ? "" : "s"}` : "Add a device") : null} error={box.data.devices?.error} />
}

export const BoxStorage = ({ box }) => (
  <div class="box-fold"><StorageSection api={box.api} state={box.data.storage} status={box.data.status?.value} onMoved={() => { for (const p of ["status", "storage", "contents"]) box.load(p) }} /></div>
)

export const BoxPublic = ({ ctx, box }) => <div class="box-fold"><PublicSection ctx={ctx} state={box.data.status} /></div>

export const BoxUpdate = ({ box }) => <div class="box-fold"><UpdateSection api={box.api} state={box.data.status} /></div>
