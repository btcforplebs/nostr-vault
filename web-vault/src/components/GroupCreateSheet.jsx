// "New group" in Messages › Groups (Logen 2026-12-03 "do it all in vault"; Apple Views/Groups/GroupCreateSheet.swift):
// pick a relay (Nostr Vault's group relay unless you change it), then name, about, photo and open/closed. Sends a 9007
// and then a full 9002 (net/groups-admin.js); a relay that won't let this account create groups says why here. A relay
// that wants a sign-in first asks a bunker account's signer once per tap (net/relay-auth.js allowSignerAsk).
import { useState } from "preact/hooks"
import { Dialog } from "./Moderation.jsx"
import { GroupDetailsFields } from "./GroupDetailsFields.jsx"
import { createGroup } from "../net/groups-admin.js"
import { DEFAULT_GROUP_RELAY } from "../net/group-admin.js"
import { CREATE_SIGN_IN_NEEDED } from "../net/relay-auth.js"

/** A typed relay with wss:// added when there is no scheme. */
export const typedRelay = text => { const t = String(text ?? "").trim(); return /^[a-z]+:\/\//i.test(t) ? t : `wss://${t}` }

export function GroupCreateSheet({ ctx, onClose, onCreated, create = createGroup }) {
  const [relay, setRelay] = useState(DEFAULT_GROUP_RELAY)
  const [d, setD] = useState({ name: "", about: "", picture: "", closed: false })
  const [busy, setBusy] = useState(false)
  const [uploading, setUploading] = useState(false)
  const [err, setErr] = useState("")
  const [asking, setAsking] = useState(false) // the signer app is being asked to sign in to the relay
  const [partial, setPartial] = useState(null) // { ref, reason }: made, but its details were refused

  const go = async e => {
    e.preventDefault()
    if (!d.name.trim() || busy || uploading) return
    setBusy(true); setErr(""); setAsking(false)
    const r = await create(typedRelay(relay), d, { onAsk: () => setAsking(true) })
    setBusy(false); setAsking(false)
    if (r.state === "created") onCreated(r.ref)
    else if (r.state === "createdWithoutDetails") setPartial({ ref: r.ref, reason: r.reason })
    else setErr(r.reason)
  }

  if (partial) return (
    <Dialog label="New group" onClose={() => onCreated(partial.ref)}>
      <div class="group-join">
        <h3>Group made</h3>
        <p class="error small" role="alert">The relay made the group but didn't take its name and details: {partial.reason} You can set them again from the group's Info.</p>
        <div class="mod-row"><button type="button" class="primary" onClick={() => onCreated(partial.ref)}>Open the group</button></div>
      </div>
    </Dialog>
  )

  return (
    <Dialog label="New group" onClose={busy ? () => {} : onClose}>
      <form class="group-join" onSubmit={go}>
        <h3>New group</h3>
        <label>Relay<input value={relay} onInput={e => setRelay(e.currentTarget.value)} autocomplete="off" spellcheck={false} /></label>
        <GroupDetailsFields ctx={ctx} d={d} set={setD} onBusy={setUploading} />
        {busy && asking && <p class="small" role="status">Approve the sign-in in your signer app.</p>}
        {err && <p class="error small" role="alert">{err === CREATE_SIGN_IN_NEEDED ? err : `Not created: ${err}`}</p>}
        <div class="mod-row">
          <button type="button" disabled={busy} onClick={onClose}>Cancel</button>
          <button type="submit" class="primary" disabled={busy || uploading || !d.name.trim() || !relay.trim()} aria-busy={busy || undefined}>{busy ? "Creating…" : "Create"}</button>
        </div>
      </form>
    </Dialog>
  )
}
