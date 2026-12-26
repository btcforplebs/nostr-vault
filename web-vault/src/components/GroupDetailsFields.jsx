// The fields a group's creator or admin sets (create and edit, Apple Views/Groups/GroupDetailsFields.swift): name,
// about, photo and open/invite only. The photo goes up to the account's Blossom servers as a group chat photo does (redrawn
// without its metadata first, net/dm-photo.js), and the group keeps its https link.
import { useRef, useState } from "preact/hooks"
import { GroupFace } from "./GroupsSection.jsx"
import { preparePhoto } from "../net/dm-photo.js"
import { mediaServers, uploadPhoto } from "../net/upload.js"

/** Uploads a picked photo -> its link. Throws the upload's own reason. `prepare`, `upload`, `servers` are for tests. */
export async function uploadGroupPhoto(ctx, file, { prepare = preparePhoto, upload = uploadPhoto, servers } = {}) {
  const ready = await prepare(file)
  const up = await upload(ready, { ctx, servers: servers ?? await mediaServers(ctx) })
  return up.url
}

/** `d`: { name, about, picture, closed }; `set(d => next)`, a state setter: a photo that ends uploading changes only the
 *  picture of what the form holds by then (web bug hunt 2026-12-22, #9). `onBusy(bool)` while a photo goes up. */
export function GroupDetailsFields({ ctx, d, set, onBusy }) {
  const picker = useRef(null)
  const change = patch => set(now => ({ ...now, ...patch }))
  const [photo, setPhoto] = useState("") // "" | "uploading" | an error
  const pick = async files => {
    const file = [...(files ?? [])].find(f => /^image\//.test(f?.type ?? ""))
    if (!file) return
    setPhoto("uploading"); onBusy?.(true)
    try { const url = await uploadGroupPhoto(ctx, file); change({ picture: url }); setPhoto("") }
    catch (err) { setPhoto(err?.message || "Couldn't upload the photo.") } finally { onBusy?.(false) }
  }
  return <>
    <label>Name<input value={d.name} maxLength={80} onInput={e => change({ name: e.currentTarget.value })} placeholder="Group name" autocomplete="off" /></label>
    <label>About <span class="muted small">(optional)</span><textarea rows={3} value={d.about} onInput={e => change({ about: e.currentTarget.value })} placeholder="What it's for" /></label>
    <div class="group-photo-pick">
      <GroupFace name={d.name || "#"} picture={d.picture} size={48} />
      <button type="button" class="small" disabled={photo === "uploading"} onClick={() => picker.current?.click()}>{photo === "uploading" ? "Uploading…" : d.picture ? "Change photo" : "Add a photo"}</button>
      {d.picture && photo !== "uploading" && <button type="button" class="link small" onClick={() => change({ picture: "" })}>Remove</button>}
      <input ref={picker} type="file" accept="image/*" hidden onChange={e => { pick(e.currentTarget.files); e.currentTarget.value = "" }} />
    </div>
    {photo && photo !== "uploading" && <p class="error small" role="alert">{photo}</p>}
    <fieldset class="group-open-pick">
      <legend>Who can join</legend>
      <label><input type="radio" name="group-open" checked={!d.closed} onChange={() => change({ closed: false })} /> Open: anyone can join</label>
      <label><input type="radio" name="group-open" checked={d.closed} onChange={() => change({ closed: true })} /> Invite only: people need a code</label>
    </fieldset>
  </>
}
