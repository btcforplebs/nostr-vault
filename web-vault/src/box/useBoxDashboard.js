// The Vault Dashboard's data in box mode (One Vault W1): the box's own status, storage, devices, contents,
// connections and log, from its API (api.js), each part on its own so a slow or refused call leaves the rest showing.
// Off the box (BOX false) it asks nothing and returns null, so the dashboard reads the browser's vault as before.
import { useEffect, useMemo, useState } from "preact/hooks"
import { BOX } from "./mode.js"
import { boxApi } from "./api.js"
import { syncApi } from "./api-sync.js"
import { isMoving } from "./sections/MoveProgress.jsx"

export const BOX_PARTS = ["status", "storage", "devices", "contents", "connections", "logs", "vaultStatus"]
const POLL_MS = 30_000
const MOVE_POLL_MS = 5_000 // while the vault moves to another drive

/** `on`: box mode (tests pass true); `api`: a boxApi (tests and the harness pass one over a mock).
 *  `sync`: a syncApi; a mock box (given api) with none has no sync rows.
 *  -> null off the box, else { api, sync, data: { part: { value } | { error } }, load(part), look() } */
export function useBoxDashboard(ctx, { on = BOX, api: given, sync: givenSync } = {}) {
  const api = useMemo(() => (on ? given ?? boxApi({ signer: ctx.signer }) : null), [on, given, ctx.signer])
  const sync = useMemo(() => (on ? givenSync ?? (given ? null : syncApi({ signer: ctx.signer })) : null), [on, given, givenSync, ctx.signer])
  const [data, setData] = useState({})
  const load = part => api[part]().then(value => setData(d => ({ ...d, [part]: { value } })), e => setData(d => ({ ...d, [part]: { error: String(e?.message ?? e) } })))
  const look = () => { for (const p of BOX_PARTS) load(p) }
  useEffect(() => {
    if (!api) return
    look()
    // Status, connections and the log move on their own; the rest is asked again by Try again or after a move.
    const t = setInterval(() => { for (const p of ["status", "connections", "logs", "vaultStatus"]) load(p) }, POLL_MS)
    return () => clearInterval(t)
  }, [api])
  const moving = isMoving(data.status?.value?.move)
  useEffect(() => {
    if (!api || !moving) return
    const t = setInterval(() => load("status"), MOVE_POLL_MS)
    return () => clearInterval(t)
  }, [api, moving])
  return api ? { api, sync, data, load, look } : null
}

/** The In your vault numbers from the box's contents answer: { usage, media } in the shape the browser's are. */
export function boxStorage(contents) {
  const c = contents?.value
  if (!c) return { usage: undefined, media: null }
  const s = c.split ?? {}
  return { usage: (s.database ?? 0) + (s.media ?? 0) + (s.other ?? 0), media: c.media ?? null }
}
