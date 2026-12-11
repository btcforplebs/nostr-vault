// Your devices, read once and again every REFRESH_MS while the page is in front (auto-look.js): the devices in your
// media server list and the ones linked to this browser, with each one's last advert (my-devices.js). Shared by the
// Your devices page, the dashboard's link to it, the Dashboard napplet and the Your space panel.
import { useEffect, useState } from "preact/hooks"
import { lookInFront } from "../../components/auto-look.js"
import { loadMyDevices, REFRESH_MS } from "../../desktop/space/my-devices.js"

/** -> null until the first look, then { devices, adverts: Map<hex, event[]>, checked }. `load` is for tests. */
export function useDevices(ctx, load) {
  load ??= loadMyDevices
  const [data, setData] = useState(null)
  useEffect(() => {
    let alive = true
    const look = () => load(ctx).then(d => { if (alive) setData(d) }).catch(() => { if (alive) setData(d => d ?? { devices: [], adverts: new Map(), checked: false }) })
    look()
    const stop = lookInFront(look, { every: REFRESH_MS })
    return () => { alive = false; stop() }
  }, [ctx.session.pubkey])
  return data
}
