// A group's admin tools (Logen 2026-12-03 "do it all in vault"; Apple Views/Groups/GroupAdminSection.swift), shown only
// to an account in the group's relay-signed 39001 (group-admin.js isGroupAdmin): edit details, invite only, make and
// share an invite code, and delete the group; plus the small Remove (a member, 9001) and Delete (a message, 9005)
// buttons Info and the chat put on their rows. Every action waits for the relay and shows its refusal.
import { useEffect, useState } from "preact/hooks"
import { GroupEditSheet } from "./GroupEditSheet.jsx"
import { deleteGroup, deleteGroupMessage, makeInvite, removeMember, setInviteOnly } from "../net/groups-admin.js"
import { groupShareText } from "../net/group-link.js"
import { getGroups } from "../net/groups.js"

/** A button that asks once ("Sure?") before it runs `act`, which returns null or why not. */
function Confirmed({ label, ask, yes, busyLabel, act, onDone, className = "link small" }) {
  const [asking, setAsking] = useState(false)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const go = async () => {
    setBusy(true); setErr("")
    const why = await act()
    setBusy(false); setAsking(false)
    if (why) setErr(why); else onDone?.()
  }
  return <span class="group-confirm">
    {asking
      ? <><span class="small">{ask}</span> <button type="button" class="link small" disabled={busy} onClick={() => setAsking(false)}>Cancel</button> <button type="button" class="link small danger" disabled={busy} onClick={go} aria-busy={busy || undefined}>{busy ? busyLabel : yes}</button></>
      : <button type="button" class={className} onClick={() => setAsking(true)}>{label}</button>}
    {err && <span class="error small" role="alert"> {err}</span>}
  </span>
}

export const RemoveMemberButton = ({ groupRef: ref, pubkey }) =>
  <Confirmed label="Remove" ask="Remove from the group?" yes="Remove" busyLabel="Removing…" act={() => removeMember(ref, pubkey)} />

export const DeleteMessageButton = ({ groupRef: ref, id }) =>
  <Confirmed label="Delete" ask="Delete for everyone?" yes="Delete" busyLabel="Deleting…" act={() => deleteGroupMessage(ref, id)} />

export function GroupAdminTools({ ctx, groupRef: ref, st, onDeleted }) {
  const [editing, setEditing] = useState(false)
  const [toggling, setToggling] = useState(false)
  const [err, setErr] = useState("")
  const [invite, setInvite] = useState(null) // { code } | { reason } | "making"
  const [copied, setCopied] = useState(false)
  const name = st?.info?.name ?? ref.id
  const closed = !!st?.info?.isClosed
  // What the admin asked for, shown until the relay's new 39000 says so (or the relay refuses): the box doesn't snap back.
  const [want, setWant] = useState(null)
  useEffect(() => { if (want !== null && closed === want) setWant(null) }, [closed, want])
  const shown = want ?? closed
  const toggle = async () => {
    const next = !shown
    setToggling(true); setErr(""); setWant(next)
    const why = await setInviteOnly(ref, next)
    setToggling(false)
    if (why) { setErr(why); setWant(null) }
  }
  const make = async () => { setInvite("making"); setCopied(false); setInvite(await makeInvite(ref)) }
  const text = invite?.code ? groupShareText(name, ref, getGroups().relayKey(ref.relay), invite.code) : ""
  const share = async () => {
    try { if (navigator.share) { await navigator.share({ text }); return } } catch (e) { if (e?.name === "AbortError") return }
    try { await navigator.clipboard.writeText(text); setCopied(true) } catch { setCopied(false) }
  }
  return (
    <section class="group-admin" aria-label="Admin tools">
      <h4>Admin</h4>
      <button type="button" onClick={() => setEditing(true)}>Edit name, about and photo</button>
      <label class="group-admin-toggle">
        <input type="checkbox" checked={shown} disabled={toggling || !st?.metadataTags} onChange={toggle} />
        Invite only {toggling && <span class="muted small">Saving…</span>}
      </label>
      {err && <p class="error small" role="alert">Not changed: {err}</p>}
      {closed && want === null && <button type="button" disabled={invite === "making"} onClick={make}>{invite === "making" ? "Making a code…" : "Make an invite code"}</button>}
      {invite?.reason && <p class="error small" role="alert">No code: {invite.reason}</p>}
      {invite?.code && (
        <div class="group-invite">
          <p>Invite code: <strong class="group-invite-code">{invite.code}</strong></p>
          <textarea readOnly rows={5} value={text} aria-label="Invite to share" onFocus={e => e.currentTarget.select()} />
          <button type="button" class="primary small" onClick={share}>{copied ? "Copied" : "Share invite"}</button>
        </div>
      )}
      <Confirmed className="danger" label="Delete group" ask={`Delete ${name} for everyone? This can't be undone.`} yes="Delete group" busyLabel="Deleting…"
        act={() => deleteGroup(ref)} onDone={onDeleted} />
      {editing && <GroupEditSheet ctx={ctx} groupRef={ref} st={st} onClose={() => setEditing(false)} />}
    </section>
  )
}
