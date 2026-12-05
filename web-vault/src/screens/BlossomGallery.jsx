// Vault › Media (iPhone MediaGalleryView): your files on your Blossom servers, filtered to Photos, Videos or GIFs and
// sorted Newest first (by day), Oldest first (by day) or by Media type, as the iPhone's MediaSortOption. Every tile
// says how many of your servers hold it. A tile opens the file with Copy link, the servers that hold it, the notes on your
// vault that use it ("Posted in N notes", net/media-notes.js: the phone's swipe up), Copy to the servers missing
// it, and Delete from mirrors (every media server, any other that listed it and the server in its link, after asking). "In your notes" keeps the pictures your notes carry.
// In box mode the box's own files come first: it heads the server list and takes uploads first (box/box-media.js).
import { useEffect, useLayoutEffect, useMemo, useRef, useState } from "preact/hooks"
import { READ_ONLY } from "../signer/readonly.js"
import { emptyMediaReason } from "../net/media-empty-reason.js"
import { mediaServers } from "../net/upload.js"
import { BlossomStats } from "./BlossomStats.jsx"
import { BlossomUpload } from "./BlossomUpload.jsx"
import { withBox, copyToServers } from "../box/box-media.js"
import { blobSizeStore } from "../net/blob-size.js"
import { listBlobs, deleteBlob, deleteTargets, outcome, byDay, TYPE_FILTERS, mergeNoteTiles, withoutEmoji } from "../net/blossom-gallery.js"
import { watchFileNotes } from "../net/file-notes-live.js"
import { sealMeshAuth } from "../net/pair-hello.js"
import { SkeletonGrid, Waiting } from "../components/Loading.jsx"
import { BlossomThumb } from "../components/BlossomThumb.jsx"
import { Avatar } from "../components/Avatar.jsx"
import { useProfile } from "../components/useProfile.js"
import { ago } from "../components/time.js"
import { vaultNotesUsing, notePreview } from "../net/media-notes.js"
import { MediaListRows } from "./MediaListRows.jsx"
import { clampAspect, columnsFor, deal, learnShape, shapeOf, shapesNow } from "../net/media-mosaic.js"
import { MinimizeButton } from "../components/MinimizeVideo.jsx"
import { VideoExtras } from "../components/VideoExtras.jsx"
if (import.meta.env) import("../styles/blossom.css")

const hostOf = url => { try { return new URL(url).host } catch { return url } }

/** The iPhone's sorts, less "On relay first": the web has no relay-held media to put first. Largest/Smallest are the
 *  size sorts (W1): one undated run, files with no size last, ties newest first. */
export const SORTS = [{ id: "newest", label: "Newest first" }, { id: "oldest", label: "Oldest first" }, { id: "type", label: "Media type" },
  { id: "largest", label: "Largest first" }, { id: "smallest", label: "Smallest first" }]
const SORT_KEY = "nv-gallery-sort"
export const loadSort = (storage = globalThis.localStorage) => { const s = storage?.getItem(SORT_KEY); return SORTS.some(x => x.id === s) ? s : "newest" }
const saveSort = (s, storage = globalThis.localStorage) => { try { storage?.setItem(SORT_KEY, s) } catch {} }

/** Grid (the mosaic) or list (MediaListRows), kept in this browser; grid when unset or unknown. */
export const LAYOUTS = ["grid", "list"]
const LAYOUT_KEY = "nv-gallery-layout"
export const loadLayout = (storage = globalThis.localStorage) => { const s = storage?.getItem(LAYOUT_KEY); return LAYOUTS.includes(s) ? s : "grid" }
export const saveLayout = (l, storage = globalThis.localStorage) => { try { storage?.setItem(LAYOUT_KEY, l) } catch {} }

const sized = b => Number.isFinite(b.size) && b.size > 0

/** Photos, GIFs, videos, audio, then anything else (MediaGalleryView.typeRank). */
export const isAudio = b => b.kind === "audio" || (b.kind === "other" && /^audio\//i.test(b.type ?? ""))
export const typeRank = b => ({ photo: 0, gif: 1, video: 2 })[b.kind] ?? (isAudio(b) ? 3 : 4)

/** The files in `sort` order, as sections: dated runs for the date sorts, one untitled run otherwise. */
/** Files with no listed size take the one this browser learned by asking (net/blob-size.js), if any. */
export const withLearnedSizes = (blobs, store = blobSizeStore()) => blobs.map(b => (b.size > 0 ? b : (n => (n ? { ...b, size: n } : b))(store.cached(b.sha256))))

export function sections(blobs, sort, locale, now) {
  if (sort === "largest" || sort === "smallest") {
    const dir = sort === "largest" ? -1 : 1
    const by = (a, b) => (sized(b) - sized(a)) || (sized(a) && dir * (a.size - b.size)) || b.uploaded - a.uploaded
    return blobs.length ? [{ day: "", blobs: [...blobs].sort(by) }] : []
  }
  if (sort === "type") return blobs.length ? [{ day: "", blobs: [...blobs].sort((a, b) => typeRank(a) - typeRank(b) || b.uploaded - a.uploaded) }] : []
  return byDay([...blobs].sort((a, b) => (sort === "oldest" ? a.uploaded - b.uploaded : b.uploaded - a.uploaded)), locale, now)
}

const SERVERS_KEY = "nv-gallery-servers:"
export const rememberedServers = (pubkey, storage = globalThis.localStorage) => { try { const s = JSON.parse(storage?.getItem(SERVERS_KEY + pubkey) ?? "null"); return Array.isArray(s) && s.length && s.every(x => typeof x === "string") ? s : null } catch { return null } }
const rememberServers = (pubkey, s, storage = globalThis.localStorage) => { try { storage?.setItem(SERVERS_KEY + pubkey, JSON.stringify(s)) } catch {} }

// The last full list per account, for this tab's life: opening Media again draws it and doesn't ask the servers
// again (each /list may want a signed auth) until Refresh, or until it is MEDIA_FRESH_MS old: an upload made from
// Compose then shows on a later visit.
const shown = new Map() // pubkey -> { servers, found, at }
export const MEDIA_FRESH_MS = 5 * 60_000
/** Whether opening Media asks the servers: no list kept this visit, or the kept one is old. */
export const needsAsking = (kept, now = Date.now()) => !kept || !(now - (kept.at ?? 0) < MEDIA_FRESH_MS)
/** The list Media last drew for `pubkey` this visit ({ servers, found, at }), or undefined: Compose's Vault picker
 *  (screens/compose/VaultMediaPicker.jsx) draws it at once instead of asking the servers again. */
export const keptMedia = pubkey => shown.get(pubkey)
/** Remember a full list for `pubkey` (the picker's own ask), so Media opens on it too. */
export const keepMedia = (pubkey, kept) => shown.set(pubkey, kept)

export function BlossomGallery({ ctx, filter = "all", refreshes = 0 }) {
  const me = ctx.session.pubkey
  const [servers, setServers] = useState(() => shown.get(me)?.servers ?? null)
  const [found, setFound] = useState(() => shown.get(me)?.found ?? null) // { blobs, status, done }
  const [open, setOpen] = useState(null) // sha256
  const [note, setNote] = useState("")
  const [sort, setSort] = useState(loadSort)
  const [layout, setLayout] = useState(loadLayout)
  const runs = useRef(0) // only the newest listing may draw
  const load = async () => {
    const run = ++runs.current
    // With a list on screen, the new one replaces it only when every server has answered: a partial list would drop
    // the files the slower servers hold, then put them back.
    const quiet = !!shown.get(me)
    let asking = null // the server list whose answers may draw
    const list = s => { asking = s; return listBlobs(s, me, { ctx, on: quiet ? undefined : p => run === runs.current && asking === s && setFound({ ...p, done: false }) }) }
    // The servers this browser last used are asked while the account's list (kind 10063) is looked up; asked again
    // only if that list says otherwise.
    const was = rememberedServers(me)
    const early = was && !quiet ? (setServers(was), list(was)) : null
    const s = withBox(await mediaServers(ctx).catch(() => [])) // in box mode the box first (box/box-media.js)
    rememberServers(me, s)
    const same = was && s.length === was.length && s.every((x, i) => x === was[i])
    if (!quiet && !same) setServers(s)
    const r = early && same ? await early : await list(s)
    if (run !== runs.current) return
    shown.set(me, { servers: s, found: { ...r, done: true }, at: Date.now() })
    setServers(s); setFound({ ...r, done: true })
  }
  const drawn = useRef(null) // the account this card last opened for
  useEffect(() => {
    const entering = drawn.current !== me
    drawn.current = me
    // Opening Media again draws the kept list without asking; the Vault's own look (refreshes, every few minutes) asks.
    if (entering && !needsAsking(shown.get(me))) return
    load()
  }, [me, refreshes])
  // Live file notes on this browser vault's /files (net/file-notes-live.js): a paired phone's upload shows at once, before
  // the servers are asked again. The in-page vault only (owners is null in box mode).
  const [noteTiles, setNoteTiles] = useState([])
  const [emojiOnly, setEmojiOnly] = useState(() => new Set()) // saved emoji images: the Emoji page shows them, not Media
  const handled = useRef(new Set()) // note-only files the viewer copied or deleted: the watcher's later lists keep them
  const vault = ctx.vault
  useEffect(() => {
    setNoteTiles([]); setEmojiOnly(new Set()); handled.current = new Set()
    if (!vault?.owners) return
    const onChange = (tiles, state) => { setNoteTiles(tiles); setEmojiOnly(state?.emojiOnly() ?? new Set()) }
    return watchFileNotes({ haven: vault.haven, owner: me, auth: challenge => sealMeshAuth({ challenge }), onChange })
  }, [me, vault])
  // The mosaic (net/media-mosaic.js): shapes learned before this visit, read once, and columns from the width.
  const shapes = useMemo(() => shapesNow(), [])
  const [box, setBox] = useState(null) // the page's element once drawn (a callback ref: it comes after the loading state)
  const [columns, setColumns] = useState(3)
  useLayoutEffect(() => {
    if (!box) return
    const fit = () => setColumns(columnsFor(box.clientWidth))
    fit()
    const watch = typeof ResizeObserver === "function" ? new ResizeObserver(fit) : null
    watch?.observe(box)
    return () => watch?.disconnect()
  }, [box])
  // Uploads, deletes and copies change the list on screen; the kept one follows (its age doesn't).
  useEffect(() => { if (found?.done) shown.set(me, { servers, found, at: shown.get(me)?.at ?? Date.now() }) }, [found])

  const listed = found && withoutEmoji(mergeNoteTiles(found.blobs, noteTiles.filter(t => !handled.current.has(t.sha256))), emojiOnly)
  if (!found || (!found.done && !listed.length)) return <><Waiting>Loading media…</Waiting><SkeletonGrid count={12} gridClass="vault-grid" tileClass="vault-thumb blossom-tile" label="Asking your media servers" /></>
  const blobs = listed.filter(TYPE_FILTERS[filter] ?? TYPE_FILTERS.all)
  const why = found.done && !listed.length ? emptyMediaReason({ servers, status: found.status, readOnly: !!ctx.signer?.readOnly }) : ""
  // A size this browser learned from a server (net/blob-size.js, Z1) sorts like a listed one.
  const groups = sections(sort === "largest" || sort === "smallest" ? withLearnedSizes(blobs) : blobs, sort)
  const order = groups.flatMap(g => g.blobs) // the viewer steps through the grid's order
  const current = listed.find(b => b.sha256 === open)
  // A note-only tile the viewer copies or deletes becomes a listed file (or none), so its servers show.
  const update = (sha, f) => {
    const note = current?.fromNote && current.sha256 === sha ? (({ fromNote, ...b }) => b)(current) : null
    if (note) { handled.current.add(sha); setNoteTiles(t => t.filter(x => x.sha256 !== sha)) }
    setFound(x => ({ ...x, blobs: f(note && !x.blobs.some(b => b.sha256 === sha) ? [note, ...x.blobs] : x.blobs) }))
  }
  return (
    <div class="blossom" ref={setBox}>
      <BlossomStats blobs={found.blobs} servers={servers} status={found.status} pending={!found.done} />
      <BlossomUpload ctx={ctx} servers={servers} onAdded={added => setFound(x => ({ ...x, blobs: [...added, ...x.blobs.filter(b => !added.some(a => a.sha256 === b.sha256))] }))} />
      {note && <div class="status-line">{note}</div>}
      {listed.length > 1 && (
        <div class="status-line" style={{ display: "flex", alignItems: "center", gap: 12, flexWrap: "wrap" }}>
          <label class="blossom-sort">Sort by{" "}
            <select value={sort} onChange={e => { setSort(e.currentTarget.value); saveSort(e.currentTarget.value) }}>
              {SORTS.map(x => <option key={x.id} value={x.id}>{x.label}</option>)}
            </select>
          </label>
          <span class="blossom-layout" role="group" aria-label="Layout">
            {LAYOUTS.map(l => <button key={l} type="button" class={`small${layout === l ? " on" : ""}`} aria-pressed={layout === l}
              onClick={() => { setLayout(l); saveLayout(l) }}>{l === "grid" ? "Grid" : "List"}</button>)}
          </span>
        </div>
      )}
      {!blobs.length ? <div class="empty"><p><strong>No media found</strong></p>{listed.length > 0 ? <p class="muted small">Try changing your filter settings</p>
        : why && <p class="muted small">{why}</p>}</div>
        : groups.map(g => (
        <section key={g.day || "all"}>
          {g.day && <div class="section-label blossom-day">{g.day}</div>}
          {layout === "list" ? <MediaListRows blobs={g.blobs} servers={servers} thumb={b => <Thumb blob={b} />} onOpen={setOpen} /> : <Mosaic blobs={g.blobs} columns={columns} shapes={shapes} tile={(b, aspect) => (
            <button key={b.sha256} class="vault-thumb blossom-tile" style={{ aspectRatio: String(aspect) }} onClick={() => setOpen(b.sha256)} aria-label={`${isAudio(b) ? "audio" : b.kind}${g.day ? ` uploaded ${g.day}` : ""}`}
              onLoadCapture={e => learnShape(b.sha256, e.target.naturalWidth, e.target.naturalHeight)}
              onLoadedMetadataCapture={e => learnShape(b.sha256, e.target.videoWidth, e.target.videoHeight)}>
              <Thumb blob={b} />
              {b.kind === "video" && <span class="blossom-play" aria-hidden="true"><svg viewBox="0 0 24 24" width="22" height="22"><path d="M8 5.5v13l11-6.5z" fill="currentColor" /></svg></span>}
              {b.fromNote ? <span class="blossom-badge" title="Just added from one of your devices">New</span>
                : servers.length > 0 && <span class="blossom-badge" title={b.servers.length < servers.length ? "Not on every server" : "On every server"}>{b.servers.length}/{servers.length}</span>}
            </button>
          )} />}
        </section>
      ))}
      {current && <Viewer ctx={ctx} blob={current} servers={servers} order={order} onStep={setOpen} onClose={() => setOpen(null)}
        onDeleted={msg => { update(current.sha256, l => l.filter(b => b.sha256 !== current.sha256)); setOpen(null); setNote(msg) }}
        onMirrored={held => update(current.sha256, l => l.map(b => b.sha256 === current.sha256 ? { ...b, servers: held } : b))} />}
    </div>
  )
}

/** One section as a mosaic: `columns` columns, each tile as tall as its file's known shape (square when unknown, or
 *  for a file that isn't a picture or video), so a tile never changes size when its picture loads. */
export function Mosaic({ blobs, columns, shapes, tile }) {
  const aspectOf = b => (b.kind === "other" || b.kind === "audio" ? 1 : shapeOf(b, shapes))
  return (
    <div class="vault-grid mosaic">
      {deal(blobs, columns, aspectOf).map((col, i) => <div key={i} class="mosaic-col">{col.map(b => tile(b, clampAspect(aspectOf(b))))}</div>)}
    </div>
  )
}

function Thumb({ blob, big = false, pages = false }) {
  if (blob.kind === "video") return big ? <ViewerVideo blob={blob} pages={pages} /> : <VideoTile blob={blob} />
  // Audio opened plays in a plain row (the browser's own controls); in the grid it is a labelled square.
  if (big && isAudio(blob)) return <audio class="blossom-audio" src={blob.url} controls preload="metadata" />
  if (blob.kind === "other" || blob.kind === "audio") return <span class="blossom-file" style={{ overflowWrap: "anywhere", textAlign: "center", padding: 4 }}>{isAudio(blob) ? "♪ " : ""}{blob.type || "file"}</span>
  return big ? <img src={blob.url} alt="" loading="eager" decoding="async" /> : <BlossomThumb blob={blob} />
}

/** The viewer's video: speed, ∓10 s and seek over it (VideoExtras.jsx), hold then slide when a sideways swipe steps. */
function ViewerVideo({ blob, pages }) {
  const ref = useRef(null)
  return <>
    <video ref={ref} class="vx-video" src={blob.url} preload="metadata" controls playsinline />
    <VideoExtras key={blob.url} video={ref} mode={pages ? "hold" : "swipe"} />
  </>
}

/** A video tile asks its server for nothing until it is on screen (Tim's media-call audit): no src and preload "none"
 *  before, then the first frame (#t=0.1, preload "metadata"). Without IntersectionObserver it loads at once. */
export function VideoTile({ blob }) {
  const ref = useRef(null)
  const [on, setOn] = useState(typeof IntersectionObserver !== "function")
  useEffect(() => {
    if (on || !ref.current) return
    const seen = new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) { seen.disconnect(); setOn(true) } })
    seen.observe(ref.current)
    return () => seen.disconnect()
  }, [blob.url, on])
  return <video ref={ref} src={on ? `${blob.url}#t=0.1` : undefined} preload={on ? "metadata" : "none"} muted playsinline />
}

/** The file before / after `sha` in the grid's order, or null at either end. */
export const neighbour = (order, sha, step) => { const i = order.findIndex(b => b.sha256 === sha); return i < 0 ? null : order[i + step]?.sha256 ?? null }

function Viewer({ ctx, blob, servers, order = [], onStep, onClose, onDeleted, onMirrored }) {
  const ref = useRef(null)
  const [busy, setBusy] = useState("")
  const [msg, setMsg] = useState("")
  const [asking, setAsking] = useState(false)
  const swipe = useRef(null)
  const readOnly = !!ctx.signer?.readOnly
  useEffect(() => { const d = ref.current; if (d && !d.open) d.showModal?.(); return () => d?.open && d.close() }, [])
  useEffect(() => { setMsg(""); setAsking(false) }, [blob.sha256])
  // Previous and next as the phone's swipe: the arrows, the arrow keys, or a sideways swipe on the picture.
  const prev = neighbour(order, blob.sha256, -1), next = neighbour(order, blob.sha256, 1)
  const step = sha => { if (sha && !busy) onStep(sha) }
  const keys = e => { if (e.key === "ArrowLeft") step(prev); else if (e.key === "ArrowRight") step(next) }
  const touchStart = e => { swipe.current = e.touches[0]?.clientX ?? null }
  const touchEnd = e => { const x = e.changedTouches[0]?.clientX; if (swipe.current != null && x != null && Math.abs(x - swipe.current) > 50) step(x < swipe.current ? next : prev); swipe.current = null }
  const missing = servers.filter(s => !blob.servers.includes(s))
  const targets = deleteTargets(blob, servers)
  const run = (label, f) => async () => {
    setBusy(label); setMsg("")
    try { await f() } catch (e) { setMsg(String(e?.message ?? e)) } finally { setBusy("") }
  }
  const copy = run("copy", async () => { await navigator.clipboard.writeText(blob.url); setMsg("Link copied.") })
  const mirror = run("mirror", async () => {
    const r = await copyToServers(blob, servers, { ctx })
    onMirrored([...blob.servers, ...r.filter(x => x.ok).map(x => x.server)])
    setMsg(outcome(r, "Copied"))
  })
  const remove = run("delete", async () => {
    const r = await deleteBlob(blob, { ctx, servers })
    if (r.some(x => x.ok)) onDeleted(outcome(r, "Deleted"))
    else setMsg(outcome(r, "Deleted"))
  })
  return (
    <dialog ref={ref} class="mod-dialog blossom-viewer" aria-label="File" onClose={onClose} onCancel={e => { e.preventDefault(); onClose() }} onKeyDown={keys}
      onClick={e => { if (e.target === ref.current) onClose() }}>
      <div class="mod-body">
        <div class="blossom-view" onTouchStart={touchStart} onTouchEnd={touchEnd}>
          <Thumb blob={blob} big pages={!!(prev || next)} />
          {prev && <button class="blossom-step prev" aria-label="Previous file" disabled={!!busy} onClick={() => step(prev)}>‹</button>}
          {next && <button class="blossom-step next" aria-label="Next file" disabled={!!busy} onClick={() => step(next)}>›</button>}
        </div>
        <div class="mono small blossom-url" title={blob.url}>{blob.url}</div>
        <div class="muted small">{blob.type || "file"}{blob.size ? ` · ${(blob.size / 1048576).toFixed(blob.size < 1048576 ? 2 : 1)} MB` : ""}</div>
        <div class="blossom-servers">
          {servers.map(s => <div key={s} class="small"><span class={blob.servers.includes(s) ? "ok" : "missing"}>{blob.servers.includes(s) ? "✓" : "–"}</span> {hostOf(s)}</div>)}
        </div>
        <PostedIn vault={ctx.vault} blob={blob} onOpen={onClose} />
        <div class="row">
          <button class="small" disabled={!!busy} onClick={copy}>Copy link</button>
          <a class="button small" href={blob.url} target="_blank" rel="noopener noreferrer">Open</a>
          {blob.kind === "video" && <MinimizeButton video={() => ref.current?.querySelector(".blossom-view video")} url={blob.url}
            meta={{ title: "Video from your Vault", author: ctx.session?.pubkey ?? null }} onDone={onClose} />}
          {!readOnly && missing.length > 0 && <button class="small" disabled={!!busy} onClick={mirror} aria-busy={busy === "mirror" || undefined}>{busy === "mirror" ? "Copying…" : `Copy to ${missing.length} more`}</button>}
        </div>
        {!readOnly && (asking
          ? <>
              <p class="muted small">Delete this file from {targets.length === 1 ? hostOf(targets[0]) : `${targets.length} servers: ${targets.map(hostOf).join(", ")}`}? Notes that show it will show a broken picture. This can't be undone.</p>
              <p class="muted small">If your mobile or desktop vault has a copy, it stays: the web can't delete from it. Delete it there with Delete everywhere.</p>
              <div class="row"><button class="danger small" disabled={!!busy} onClick={remove} aria-busy={busy === "delete" || undefined}>{busy === "delete" ? "Deleting…" : "Delete from media servers"}</button><button class="small" disabled={!!busy} onClick={() => setAsking(false)}>Cancel</button></div>
            </>
          : <button class="danger small" disabled={!!busy} onClick={() => setAsking(true)}>Delete…</button>)}
        {readOnly && <p class="muted small">{READ_ONLY}</p>}
        {msg && <p class="muted small">{msg}</p>}
        <button class="small" onClick={onClose}>Close</button>
      </div>
    </dialog>
  )
}

/** "Posted in N notes": every note on the vault that uses the file (net/media-notes.js), newest first. A row opens
 *  the note. The phone's media viewer shows the same list on a swipe up. */
export function PostedIn({ vault, blob, onOpen }) {
  const [notes, setNotes] = useState(null)
  useEffect(() => {
    let live = true
    setNotes(null)
    vaultNotesUsing(vault, blob).then(n => { if (live) setNotes(n) }, () => { if (live) setNotes([]) })
    return () => { live = false }
  }, [blob.sha256, blob.url])
  if (notes === null) return <p class="muted small blossom-notes-head">Looking for notes that use it…</p>
  if (!notes.length) return <p class="muted small blossom-notes-head">No note on your vault uses this file.</p>
  return (
    <div class="blossom-notes">
      <div class="small blossom-notes-head">Posted in {notes.length === 1 ? "1 note" : `${notes.length} notes`}</div>
      {notes.map(n => <PostedRow key={n.id} note={n} onOpen={onOpen} />)}
    </div>
  )
}

function PostedRow({ note, onOpen }) {
  const p = useProfile(note.pubkey)
  return (
    <a class="blossom-note" href={`#/thread/${note.id}`} onClick={() => onOpen?.()}>
      <Avatar pubkey={note.pubkey} size={28} />
      <span class="blossom-note-text">
        <span class="small"><b>{p?.display_name || p?.name || note.pubkey.slice(0, 8)}</b> <span class="muted">· {ago(note.created_at)}</span></span>
        <span class="muted small blossom-note-preview">{notePreview(note.content)}</span>
      </span>
    </a>
  )
}
