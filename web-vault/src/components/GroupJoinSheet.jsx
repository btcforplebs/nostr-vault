// "Join a group" (groups rebuild W2; Apple Views/Groups/GroupJoinSheet.swift): paste a group's naddr or host'group-id,
// or type its relay and id, plus an invite code if it has one. Joined only when the relay has added you
// (net/groups.js joinGroup); a refusal shows the relay's reason and saves nothing.
import { useState } from "preact/hooks"
import { Dialog } from "./Moderation.jsx"
import { groupRefOptions, joinGroup } from "../net/groups.js"
import { GROUP_REF_ERRORS, groupRef, parseGroupRef } from "../net/group-ref.js"
import { parseGroupLink } from "../net/group-link.js"

/** The typed fields -> { ref } or { error: a sentence }. `opts` (allowLoopback) is net/groups.js's test switch. */
export function typedGroup({ link, relay, id, apart }, opts) {
  // A shared group: the /g/ link, the app link, an naddr, host'id, or the whole share text (with its code).
  const inv = !apart && parseGroupLink(link, opts)
  if (inv) return inv.code ? { ref: inv.ref, code: inv.code } : { ref: inv.ref }
  const r = apart ? groupRef(/^[a-z]+:\/\//i.test(relay.trim()) ? relay : `wss://${relay.trim()}`, id, opts) : parseGroupRef(link, opts)
  return r.ref ? r : { error: GROUP_REF_ERRORS[r.error] ?? GROUP_REF_ERRORS.notAGroup }
}

export function GroupJoinSheet({ onClose, onJoined, join = joinGroup, opts = groupRefOptions() }) {
  const [apart, setApart] = useState(false)
  const [link, setLink] = useState("")
  const [relay, setRelay] = useState("")
  const [id, setId] = useState("")
  const [code, setCode] = useState("")
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const filled = apart ? relay.trim() && id.trim() : link.trim()

  const go = async e => {
    e.preventDefault()
    const t = typedGroup({ link, relay, id, apart }, opts)
    if (t.error) return setErr(t.error)
    setBusy(true); setErr("")
    const r = await join(t.ref, code.trim() || t.code || "")
    setBusy(false)
    // Requested (a closed group took it for an admin): its page shows the waiting request.
    if (r.state === "joined" || r.state === "requested") onJoined(t.ref)
    else setErr(r.reason)
  }

  return (
    <Dialog label="Join a group" onClose={busy ? () => {} : onClose}>
      <form class="group-join" onSubmit={go}>
        <h3>Join a group</h3>
        {apart ? <>
          <label>Relay<input value={relay} onInput={e => setRelay(e.currentTarget.value)} placeholder="groups.example.com" autocomplete="off" spellcheck={false} /></label>
          <label>Group id<input value={id} onInput={e => setId(e.currentTarget.value)} placeholder="group-id" autocomplete="off" spellcheck={false} /></label>
        </> : (
          <label>Group link<textarea rows={2} value={link} onInput={e => setLink(e.currentTarget.value)} placeholder="nostrvault.app/g/…, naddr1… or host'group-id" autocomplete="off" spellcheck={false} /></label>
        )}
        <button type="button" class="link small" onClick={() => { setApart(!apart); setErr("") }}>{apart ? "Paste a link instead" : "Type the relay and id instead"}</button>
        <label>Invite code <span class="muted small">(if the group gave you one)</span><input value={code} onInput={e => setCode(e.currentTarget.value)} autocomplete="off" spellcheck={false} /></label>
        {err && <p class="error small" role="alert">{err}</p>}
        <div class="mod-row">
          <button type="button" disabled={busy} onClick={onClose}>Cancel</button>
          <button type="submit" class="primary" disabled={busy || !filled} aria-busy={busy || undefined}>{busy ? "Asking the relay…" : "Join"}</button>
        </div>
      </form>
    </Dialog>
  )
}
