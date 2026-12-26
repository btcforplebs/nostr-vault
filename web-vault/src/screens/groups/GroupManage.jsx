// Everything you can change about a group you're in, behind ⋯ on its page (Apple Views/Groups/GroupManageView.swift):
// notifications, share, the admins' tools, who invited whom, and Leave. A leave the relay refused keeps the row, says
// why, and offers to remove it here only.
import { useState } from "preact/hooks"
import { GroupAdminTools } from "../../components/GroupAdminTools.jsx"
import { GroupMemberTree } from "../../components/GroupMemberTree.jsx"
import { GroupMuteMenu } from "../../components/GroupMuteMenu.jsx"
import { GroupShareButton } from "../../components/GroupShareButton.jsx"
import { memberRows } from "../../net/group-page.js"
import { groupKey } from "../../net/group-ref.js"
import { forgetGroup, leaveGroup } from "../../net/groups.js"
import { PageSheet } from "./GroupPageParts.jsx"

/** `onGone`: you left, or deleted it. */
export function GroupManage({ ctx, groupRef: ref, st, g, name, admin, onGone, onClose }) {
  const [asking, setAsking] = useState(false)
  const [busy, setBusy] = useState(false)
  const [err, setErr] = useState("")
  const rows = memberRows(st)
  const leave = async () => {
    setBusy(true); setErr("")
    const r = await leaveGroup(ref)
    setBusy(false); setAsking(false)
    if (r.state === "sent") onGone()
    else setErr(r.reason)
  }
  return (
    <PageSheet title="Group settings" onClose={onClose}>
      <GroupMuteMenu me={g.me} groupKey={groupKey(ref)} name={name} variant="info" />
      <GroupShareButton name={name} groupRef={ref} relayKey={g.relayKey(ref.relay)} />
      {admin && <GroupAdminTools ctx={ctx} groupRef={ref} st={st} onDeleted={onGone} />}
      <h4>Members{rows ? ` (${rows.length})` : ""}</h4>
      {rows === null
        ? <p class="muted small">{st?.metadataLoaded ? "Members hidden by the relay." : "Loading…"}</p>
        : <GroupMemberTree ctx={ctx} groupRef={ref} rows={rows} admin={admin} canSign={g.canSign} />}
      {g.canSign && (asking
        ? <div class="mod-row">
          <span class="small">Leave {name}?</span>
          <button type="button" disabled={busy} onClick={() => setAsking(false)}>Cancel</button>
          <button type="button" class="danger-fill" disabled={busy} onClick={leave} aria-busy={busy || undefined}>{busy ? "Leaving…" : "Leave group"}</button>
        </div>
        : <button type="button" class="danger" onClick={() => setAsking(true)}>Leave group</button>)}
      {err && <p class="error small" role="alert">Not left: {err} <button type="button" class="link" onClick={() => { forgetGroup(ref); onGone() }}>Remove from this list anyway</button></p>}
    </PageSheet>
  )
}
