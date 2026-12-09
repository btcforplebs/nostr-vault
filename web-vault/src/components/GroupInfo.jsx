// A group's info (groups rebuild W2; Apple Views/Groups/GroupInfoView.swift): name, about, picture and flags from its
// 39000, admins (39001) and members (39002), read-only in v1, and Leave. A relay that hides the member list says so
// instead of showing 0. Notifications (per-group mute, GroupMuteMenu.jsx) sits above Leave. A leave the relay refused keeps the row, says why, and offers to remove it here only.
import { useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { AuthorName } from "./NoteCard.jsx"
import { forgetGroup, getGroups, leaveGroup } from "../net/groups.js"
import { canonicalId } from "../net/group-ref.js"
import { GroupFace } from "./GroupsSection.jsx"
import { GroupAdminTools, RemoveMemberButton } from "./GroupAdminTools.jsx"
import { isGroupAdmin } from "../net/group-admin.js"
import { GroupShareButton } from "./GroupShareButton.jsx"
import { GroupMuteMenu } from "./GroupMuteMenu.jsx"
import { groupKey } from "../net/group-ref.js"

/** Members as the info shows them: admins first (with their roles), then everyone else. null: hidden by the relay. */
export function memberRows(st) {
  if (!st?.members) return null
  const admins = new Map((st.admins ?? []).map(a => [a.pubkey, a.roles]))
  const rows = st.members.map(m => ({ pubkey: m.pubkey, roles: admins.get(m.pubkey) ?? [] }))
  return [...rows.filter(r => r.roles.length), ...rows.filter(r => !r.roles.length)]
}

export function GroupInfo({ ctx, groupRef: ref, st, inGroup, canSign, onLeft }) {
  const [asking, setAsking] = useState(false)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const follows = new Set(ctx.account?.follows ?? [])
  const name = st?.info?.name ?? ref.id
  const rows = memberRows(st)
  // Admin tools only for an account in the relay-signed 39001 (net/groups.js keeps no other).
  const admin = inGroup && canSign && isGroupAdmin(st, ctx.session.pubkey)
  const leave = async () => {
    setBusy(true); setErr("")
    const r = await leaveGroup(ref)
    setBusy(false); setAsking(false)
    if (r.state === "sent") onLeft()
    else setErr(r.reason)
  }
  return (
    <section class="group-info" aria-label={`About ${name}`}>
      <div class="group-info-head">
        <GroupFace name={name} picture={st?.info?.picture} size={64} />
        <div>
          <h3>{name}</h3>
          <p class="muted small">{canonicalId(ref)}{st?.info?.isPrivate ? " · Private" : ""}{st?.info?.isClosed ? " · Closed" : ""}</p>
        </div>
      </div>
      {st?.info?.about && <p class="group-about">{st.info.about}</p>}
      {!st?.metadataLoaded && !st?.info && <p class="status-line muted small">Loading the group's details…</p>}
      <h4>Members{rows ? ` (${rows.length})` : ""}</h4>
      {rows === null
        ? <p class="status-line muted small">{st?.metadataLoaded ? "Members hidden by the relay." : "Loading…"}</p>
        : <ul class="group-members">
          {rows.map(r => (
            <li key={r.pubkey}>
              <a href={`#/profile/${r.pubkey}`}><Avatar pubkey={r.pubkey} size={28} load={follows.has(r.pubkey)} /><AuthorName pubkey={r.pubkey} /></a>
              {r.roles.length > 0 && <span class="group-role small">{r.roles.join(", ")}</span>}
              {admin && r.pubkey !== ctx.session.pubkey && <RemoveMemberButton groupRef={ref} pubkey={r.pubkey} />}
            </li>
          ))}
        </ul>}
      {inGroup && <GroupShareButton name={name} groupRef={ref} relayKey={getGroups().relayKey(ref.relay)} />}
      {inGroup && <GroupMuteMenu me={ctx.session.pubkey} groupKey={groupKey(ref)} name={name} variant="info" />}
      {admin && <GroupAdminTools ctx={ctx} groupRef={ref} st={st} onDeleted={onLeft} />}
      {inGroup && canSign && (asking
        ? <div class="mod-row">
          <span class="small">Leave {name}?</span>
          <button type="button" disabled={busy} onClick={() => setAsking(false)}>Cancel</button>
          <button type="button" class="danger-fill" disabled={busy} onClick={leave} aria-busy={busy || undefined}>{busy ? "Leaving…" : "Leave group"}</button>
        </div>
        : <button type="button" class="danger" onClick={() => setAsking(true)}>Leave group</button>)}
      {err && <p class="error small" role="alert">Not left: {err} <button type="button" class="link" onClick={() => { forgetGroup(ref); onLeft() }}>Remove from this list anyway</button></p>}
    </section>
  )
}
