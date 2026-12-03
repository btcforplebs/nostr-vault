// "Edit details" in a group's Info, for its admins (Apple Views/Groups/GroupEditSheet.swift): name, about, photo and
// open/closed, sent as one full 9002 on top of the group's current details (net/groups-admin.js editGroup).
import { useState } from "preact/hooks"
import { Dialog } from "./Moderation.jsx"
import { GroupDetailsFields } from "./GroupDetailsFields.jsx"
import { editGroup } from "../net/groups-admin.js"
import { detailsOf } from "../net/group-admin.js"

export function GroupEditSheet({ ctx, groupRef: ref, st, onClose, edit = editGroup }) {
  const [d, setD] = useState(() => detailsOf(st?.info, ref))
  const [busy, setBusy] = useState(false)
  const [uploading, setUploading] = useState(false)
  const [err, setErr] = useState("")
  const go = async e => {
    e.preventDefault()
    if (busy || uploading) return
    setBusy(true); setErr("")
    const why = await edit(ref, d)
    setBusy(false)
    if (why) setErr(why); else onClose()
  }
  return (
    <Dialog label="Edit group" onClose={busy ? () => {} : onClose}>
      <form class="group-join" onSubmit={go}>
        <h3>Edit group</h3>
        <GroupDetailsFields ctx={ctx} d={d} set={setD} onBusy={setUploading} />
        {err && <p class="error small" role="alert">Not saved: {err}</p>}
        <div class="mod-row">
          <button type="button" disabled={busy} onClick={onClose}>Cancel</button>
          <button type="submit" class="primary" disabled={busy || uploading} aria-busy={busy || undefined}>{busy ? "Saving…" : "Save"}</button>
        </div>
      </form>
    </Dialog>
  )
}
