// A profile's ⋯ › Relays: the relays that person publishes to and reads from, as their relay list (kind 10002) names
// them (net/profile-reach.js theirRelayList). Read only: nothing here changes your own relays.
import { useEffect, useState } from "preact/hooks"
import { Dialog } from "./Moderation.jsx"
import { theirRelayList } from "../net/profile-reach.js"

const host = url => url.replace(/^wss?:\/\//i, "")
const useOf = r => (r.write && r.read ? "Posts and reads" : r.write ? "Posts" : "Reads")

export function PersonRelaysDialog({ ctx, pubkey, name, onClose, load = theirRelayList }) {
  const [state, setState] = useState({ status: "loading", rows: [] })
  useEffect(() => {
    let live = true
    load(ctx, pubkey)
      .then(({ event, rows }) => live && setState({ status: event ? "ok" : "none", rows }))
      .catch(() => live && setState({ status: "failed", rows: [] }))
    return () => { live = false }
  }, [pubkey])
  const { status, rows } = state
  return (
    <Dialog label={`${name}'s relays`} onClose={onClose}>
      <h3>Relays</h3>
      <p class="muted small">Where {name} publishes, from their relay list.</p>
      {status === "loading" && <p class="muted" role="status">Loading…</p>}
      {status === "none" && <p class="muted">{name} hasn't published a relay list.</p>}
      {status === "failed" && <p class="error small" role="alert">Couldn't load their relay list. Try again later.</p>}
      {rows.length > 0 && (
        <ul class="person-relays">
          {rows.map(r => (
            <li key={r.url}>
              <span class="person-relay-host">{host(r.url)}</span>
              <span class="muted small">{useOf(r)}</span>
            </li>
          ))}
        </ul>
      )}
      <div class="mod-row"><button type="button" class="primary" onClick={onClose}>Done</button></div>
    </Dialog>
  )
}
