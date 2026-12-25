// Compose's "Photo or video": pick from your Vault first (Logen, 2026-11-28), the browser's file chooser second. The
// grid is Vault › Media's own mosaic (BlossomGallery Mosaic, net/media-mosaic.js) with its small-copy thumbs
// (BlossomThumb, VideoTile): your photos, GIFs and videos on your media servers, newest first by day. Tapping tiles
// selects them (up to the note's room); Add puts them in the note as links that are already up, so nothing uploads.
// "From this device" opens the browser's chooser instead, as the button did before.
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "preact/hooks"
import { mediaServers } from "../../net/upload.js"
import { withBox } from "../../box/box-media.js"
import { isPublicHost, normalizedHost } from "../../net/public-relay.js"
import { listBlobs } from "../../net/blossom-gallery.js"
import { emptyMediaReason } from "../../net/media-empty-reason.js"
import { columnsFor, clampAspect, learnShape, shapesNow } from "../../net/media-mosaic.js"
import { BlossomThumb } from "../../components/BlossomThumb.jsx"
import { SkeletonGrid } from "../../components/Loading.jsx"
import { pickable, toggled } from "./vault-attachment.js"
import { Mosaic, VideoTile, keepMedia, keptMedia, needsAsking, sections } from "../BlossomGallery.jsx"

/** Names a home router hands out, which public-relay.js doesn't know. */
const ROUTER_NAME = /\.(home|fritz\.box|localdomain)$/
/** A link that can go to other people: https on a public host, so it never says where this home or its box is. */
function shareable(link) {
  let u
  try { u = new URL(link) } catch { return false }
  return u.protocol === "https:" && !u.username && !u.password && isPublicHost(u.hostname) && !ROUTER_NAME.test(normalizedHost(u.hostname))
}
const shareableLink = b => {
  if (shareable(b.url)) return b.url
  const server = (b.servers ?? []).find(shareable)
  return server ? `${server.replace(/\/+$/, "")}/${b.sha256}${/\.[a-z0-9]{1,10}(?=$|[?#])/i.exec(b.url ?? "")?.[0] ?? ""}` : null
}

/** Picked files as others can open them: `ready` with a public https link (another server's copy when the box, the mesh
 *  or plain http came first), and the ones with none. -> { ready, home } */
export function forOthers(blobs) {
  const ready = [], home = []
  for (const b of blobs) { const url = shareableLink(b); if (url) ready.push(url === b.url ? b : { ...b, url }); else home.push(b) }
  return { ready, home }
}

/** `room`: attachments the note can still take. `onPick(blobs)`, `onDevice()` (the file chooser), `onClose()`. */
export function VaultMediaPicker({ ctx, room, onPick, onDevice, onClose }) {
  const me = ctx.session.pubkey
  const ref = useRef(null)
  const kept = keptMedia(me)
  const [found, setFound] = useState(() => kept?.found ?? null)
  const [servers, setServers] = useState(() => kept?.servers ?? [])
  const [sel, setSel] = useState([])
  useEffect(() => { const d = ref.current; if (d && !d.open) d.showModal?.(); return () => d?.open && d.close() }, [])
  useEffect(() => {
    if (!needsAsking(keptMedia(me))) return
    let live = true
    ;(async () => {
      const s = withBox(await mediaServers(ctx).catch(() => []))
      if (!live) return
      setServers(s)
      const r = await listBlobs(s, me, { ctx, on: p => live && !keptMedia(me) && setFound({ ...p, done: false }) })
      if (!live) return
      keepMedia(me, { servers: s, found: { ...r, done: true }, at: Date.now() })
      setFound({ ...r, done: true })
    })().catch(e => live && setFound({ blobs: [], status: { error: String(e?.message ?? e) }, done: true }))
    return () => { live = false }
  }, [me])
  // The mosaic as on Media: shapes learned before, read once; columns from the sheet's width.
  const shapes = useMemo(() => shapesNow(), [])
  const [box, setBox] = useState(null)
  const [columns, setColumns] = useState(3)
  useLayoutEffect(() => {
    if (!box) return
    const fit = () => setColumns(columnsFor(box.clientWidth))
    fit()
    const watch = typeof ResizeObserver === "function" ? new ResizeObserver(fit) : null
    watch?.observe(box)
    return () => watch?.disconnect()
  }, [box])

  const blobs = (found?.blobs ?? []).filter(pickable)
  const groups = sections(blobs, "newest")
  const why = found?.done && !blobs.length ? emptyMediaReason({ servers, status: found.status, readOnly: !!ctx.signer?.readOnly }) : ""
  const [homeOnly, setHomeOnly] = useState(0)
  const add = () => {
    const by = new Map(blobs.map(b => [b.sha256, b])), { ready, home } = forOthers(sel.map(s => by.get(s)).filter(Boolean))
    setHomeOnly(home.length)
    if (home.length) return setSel(ready.map(b => b.sha256))
    onPick(ready)
  }
  return (
    <dialog ref={ref} class="mod-dialog compose-vault-picker" aria-label="Add from your Vault" onClose={onClose}
      onCancel={e => { e.preventDefault(); onClose() }} onClick={e => { e.stopPropagation(); if (e.target === ref.current) onClose() }}>
      <div class="mod-body">
        <header class="compose-vault-head">
          <button type="button" class="small" onClick={onClose}>Cancel</button>
          <h3>Your Vault</h3>
          <button type="button" class="small primary" disabled={!sel.length} onClick={add}>{sel.length ? `Add ${sel.length}` : "Add"}</button>
        </header>
        <button type="button" class="small compose-vault-device" onClick={onDevice}>From this device…</button>
        <p class="muted small compose-vault-room">{room > 0 ? `Pick up to ${room}.` : "This note is full."}</p>
        {homeOnly > 0 && <p class="status-line error" role="alert">{homeOnly === 1 ? "One of those is" : `${homeOnly} of those are`} only on your home network, so nobody else could open {homeOnly === 1 ? "it" : "them"}. Copy {homeOnly === 1 ? "it" : "them"} to a media server in Vault › Media first.</p>}
        <div class="compose-vault-grid" ref={setBox}>
          {!found || (!found.done && !blobs.length)
            ? <SkeletonGrid count={12} gridClass="vault-grid" tileClass="vault-thumb blossom-tile" label="Asking your media servers" />
            : !blobs.length ? <div class="empty"><p><strong>No photos or videos in your Vault yet</strong></p>{why && <p class="muted small">{why}</p>}</div>
            : groups.map(g => (
              <section key={g.day || "all"}>
                {g.day && <div class="section-label blossom-day">{g.day}</div>}
                <Mosaic blobs={g.blobs} columns={columns} shapes={shapes} tile={(b, aspect) => {
                  const n = sel.indexOf(b.sha256) + 1
                  return (
                    <button key={b.sha256} type="button" class={`vault-thumb blossom-tile${n ? " picked" : ""}`} style={{ aspectRatio: String(clampAspect(aspect)) }}
                      aria-pressed={n > 0} aria-label={`${b.kind}${g.day ? ` uploaded ${g.day}` : ""}`} disabled={!n && sel.length >= room}
                      onClick={() => setSel(s => toggled(s, b.sha256, room))}
                      onLoadCapture={e => learnShape(b.sha256, e.target.naturalWidth, e.target.naturalHeight)}
                      onLoadedMetadataCapture={e => learnShape(b.sha256, e.target.videoWidth, e.target.videoHeight)}>
                      {b.kind === "video" ? <VideoTile blob={b} /> : <BlossomThumb blob={b} />}
                      {b.kind === "video" && <span class="blossom-play" aria-hidden="true"><svg viewBox="0 0 24 24" width="22" height="22"><path d="M8 5.5v13l11-6.5z" fill="currentColor" /></svg></span>}
                      <span class="compose-vault-check" aria-hidden="true">{n || ""}</span>
                    </button>
                  )
                }} />
              </section>
            ))}
        </div>
      </div>
    </dialog>
  )
}
