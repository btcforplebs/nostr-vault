// Your devices on a box (#/devices; #/relay comes here): the same page as in a browser tab, with the box's "On your box"
// part instead of this browser's list (plan §3, web table). Your devices the box knows, with Remove and Add a device (the
// box shows the code, DevicesSection.jsx and PairDeviceSection.jsx), then how it copies from each (Copy now,
// SyncRows.jsx), then the box's own Device ID. The box links with its own key, never your account's.
// `api` / `sync`: a boxApi and a syncApi (tests pass mocks); built from ctx.signer when not given.
import { useEffect, useMemo, useState } from "preact/hooks"
import { boxApi } from "../../../box/api.js"
import { syncApi } from "../../../box/api-sync.js"
import { DevicesSection } from "./DevicesSection.jsx"
import { SyncRows } from "./SyncRows.jsx"
import { DeviceId } from "../DevicePage.jsx"
import { deviceNames } from "../device-words.js"
import "../../../box/box.css"
import "../../../styles/devices.css"

export function BoxDevicesPage({ ctx, api: givenApi, sync: givenSync }) {
  const api = useMemo(() => givenApi ?? boxApi({ signer: ctx.signer }), [givenApi, ctx.signer])
  const sync = useMemo(() => givenSync !== undefined ? givenSync : givenApi ? null : syncApi({ signer: ctx.signer }), [givenApi, givenSync, ctx.signer])
  const [devices, setDevices] = useState(null) // { value } | { error }
  const load = () => api.devices().then(value => setDevices({ value }), e => setDevices({ error: String(e?.message ?? e) }))
  useEffect(() => { load() }, [api])
  return (
    <main class="screen settings devices-page">
      <header class="screen-head"><h2>Your devices</h2></header>
      <div class="box-fold">
        <DevicesSection state={devices} api={api} onChanged={load} />
        <SyncRows ctx={{}} api={sync} names={deviceNames(devices)} />
      </div>
      <DeviceId npub={devices?.value?.box?.npub} label="This box's ID" />
    </main>
  )
}
