// A group chat's one + button and the tray above its box (Apple Views/Components/ChatAttachMenu.swift and
// DMAttachmentTray, #3171): Photos & videos (several at once, kept in pick order), From your Vault (Vault › Media's grid,
// compose/VaultMediaPicker.jsx; already up, so sent by link), Paste Photo. Up to MAX_GROUP_MEDIA ride in one message.
import { useEffect, useRef, useState } from "preact/hooks"
import { freePreviews } from "../net/chat-drafts.js"
import { preparePhoto } from "../net/dm-photo.js"
import { MAX_GROUP_MEDIA } from "../net/group-photo.js"
import { attachmentOf } from "../screens/compose/vault-attachment.js"
import { withType } from "../screens/compose/media-kind.js"
import { ComposeVaultPicker } from "../screens/lazy-screens.js"
import { useGroupAttachStyles } from "./group-attach-styles.js"

/** A video goes up as it is (the browser can't re-encode it), so a huge one is refused before it starts. */
export const MAX_GROUP_VIDEO = 100 * 1024 * 1024
export const isVideoFile = f => /^video\//.test(f?.type ?? "")
const isImageFile = f => /^image\//.test(f?.type ?? "")

/** The files of a pick or paste the tray takes: photos and videos, in order, no more than `room`.
 *  -> { take: [File], dropped: how many over the room } */
export function takeFiles(files, room) {
  const media = [...(files ?? [])].map(withType).filter(f => isImageFile(f) || isVideoFile(f))
  const take = media.slice(0, Math.max(0, room))
  return { take, dropped: media.length - take.length }
}

let nextId = 0
/** The tray: items { id, file?, hosted?, preview, video } for sendGroupMedia, kept with the chat's half-written message
 *  (`draft`, useChatDraft.js). `onError(text)` says why something didn't go in. */
export function useGroupTray(draft, onError) {
  const { items, put } = draft
  const [reading, setReading] = useState(false)
  const setItems = f => put(d => ({ items: f(d.items) }))
  const live = useRef(items)
  live.current = items
  const clear = () => setItems(list => { freePreviews(list); return [] })
  const room = MAX_GROUP_MEDIA - items.length
  const full = () => onError(`A message holds at most ${MAX_GROUP_MEDIA} photos or videos.`)
  // Photos are redrawn without their metadata (dm-photo.js), one after another so the tray keeps the pick order.
  const addFiles = async files => {
    const { take, dropped } = takeFiles(files, MAX_GROUP_MEDIA - live.current.length)
    if (!take.length && !dropped) return
    if (dropped) full()
    setReading(true)
    try {
      for (const f of take) {
        if (isVideoFile(f)) {
          if (!f.size) { onError("Couldn't read that video."); continue }
          if (f.size > MAX_GROUP_VIDEO) { onError("That video is too big to send (at most 100 MB)."); continue }
          setItems(l => [...l, { id: ++nextId, file: f, preview: URL.createObjectURL(f), video: true }])
          continue
        }
        try { const ready = await preparePhoto(f); setItems(l => [...l, { id: ++nextId, file: ready, preview: URL.createObjectURL(ready), video: false }]) }
        catch (err) { onError(err?.message || "Couldn't read that photo.") }
      }
    } finally { setReading(false) }
  }
  // From the Vault: already on your media servers, so the link goes, nothing uploads.
  const addHosted = blobs => {
    const space = MAX_GROUP_MEDIA - live.current.length
    if (blobs.length > space) full()
    setItems(l => [...l, ...blobs.slice(0, Math.max(0, space)).map(b => {
      const a = attachmentOf(b, ++nextId)
      const hosted = { url: a.url, sha256: a.sha256, mime: a.mime, size: a.size, width: a.width, height: a.height }
      return { id: a.id, hosted, preview: a.url, video: b.kind === "video" || /^video\//.test(a.mime ?? "") }
    })])
  }
  const remove = id => setItems(l => { freePreviews(l.filter(i => i.id === id)); return l.filter(i => i.id !== id) })
  return { items, room, reading, addFiles, addHosted, remove, clear }
}

/** The + button and its menu. `onFiles(files)`, `onVault()`, `onPaste()`. `picker`: a ref given the file chooser, so
 *  the Vault sheet's "From this device…" opens it too. */
export function GroupAttachButton({ disabled, room, picker, onFiles, onVault, onPaste }) {
  useGroupAttachStyles()
  const [open, setOpen] = useState(false)
  const box = useRef(null)
  useEffect(() => {
    if (!open) return
    const away = e => { if (!box.current?.contains(e.target)) setOpen(false) }
    const esc = e => { if (e.key === "Escape") setOpen(false) }
    addEventListener("pointerdown", away); addEventListener("keydown", esc)
    return () => { removeEventListener("pointerdown", away); removeEventListener("keydown", esc) }
  }, [open])
  const pick = f => () => { setOpen(false); f() }
  return (
    <span class="group-attach" ref={box}>
      <button type="button" class="small group-attach-plus" aria-label="Add photos or videos" aria-haspopup="menu" aria-expanded={open}
        disabled={disabled} onClick={() => setOpen(!open)}>+</button>
      <input ref={picker} type="file" accept="image/*,video/*" multiple hidden onChange={e => { onFiles(e.currentTarget.files); e.currentTarget.value = "" }} />
      {open && (
        <div class="group-attach-menu" role="menu" aria-label="Add to the message">
          <button type="button" role="menuitem" disabled={room <= 0} onClick={pick(() => picker.current?.click())}>Photos &amp; videos</button>
          <button type="button" role="menuitem" disabled={room <= 0} onClick={pick(onVault)}>From your Vault</button>
          <button type="button" role="menuitem" disabled={room <= 0} onClick={pick(onPaste)}>Paste Photo</button>
          <p class="muted small">{room > 0 ? `Up to ${room} more` : `${MAX_GROUP_MEDIA} is the most for one message`}</p>
        </div>
      )}
    </span>
  )
}

/** Photos on the clipboard (Paste Photo in the menu), or a reason there are none. -> { files } | { why } */
export async function clipboardPhotos(clip = globalThis.navigator?.clipboard) {
  if (!clip?.read) return { why: "This browser doesn't let the page read the clipboard. Paste into the box instead." }
  try {
    const files = []
    for (const item of await clip.read()) {
      const type = item.types.find(t => /^image\//.test(t))
      if (type) { const blob = await item.getType(type); files.push(new File([blob], `pasted.${type.split("/")[1] || "png"}`, { type })) }
    }
    return files.length ? { files } : { why: "There's no photo on the clipboard." }
  } catch { return { why: "Couldn't read the clipboard. Paste into the box instead." } }
}

/** The tray over the box: each item small, in order, with its ×. */
export function GroupAttachTray({ items, busy, onRemove }) {
  if (!items.length) return null
  return (
    <div class="group-attach-tray" role="list" aria-label={`${items.length} to send`}>
      {items.map((i, n) => (
        <div key={i.id} class="dm-attachment" role="listitem">
          {i.video ? <video src={i.preview} muted playsInline preload="metadata" aria-label={`Video ${n + 1}`} /> : <img src={i.preview} alt={`Photo ${n + 1}`} />}
          {i.video && <span class="group-attach-video" aria-hidden="true">▶</span>}
          <button type="button" class="dm-attachment-remove" onClick={() => onRemove(i.id)} disabled={busy} aria-label={`Remove ${i.video ? "video" : "photo"} ${n + 1}`}>×</button>
        </div>
      ))}
    </div>
  )
}

/** The Vault's grid as a sheet (compose/VaultMediaPicker.jsx), loaded when opened. */
export function GroupVaultPicker({ ctx, room, onPick, onDevice, onClose, onFailed }) {
  return <ComposeVaultPicker ctx={ctx} room={room} onPick={onPick} onDevice={onDevice} onClose={onClose} onFailed={why => { onClose(); onFailed?.(why) }} />
}
