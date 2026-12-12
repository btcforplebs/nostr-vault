// One note image (NoteMedia, MediaLightbox). An https photo is a plain <img>. A photo on a FIPS vault loads by
// itself once it nears the screen (fips-media.js), only in notes from you or people you follow and only with the
// Settings switch on: a NIP-F1 .fips link at once, an https photo after its server fails when the imeta gives its
// hash and the author lists a fipsmesh:// vault. A box saying "Loading image over FIPS…" while it loads (never the dead
// https image's broken icon), "Couldn't reach the owner's vault" if the photo is a vault link (.fips) and the read gave
// up. The author's vaults are looked up first, so the mesh box only shows when there is a vault to ask: an https photo
// whose server fails and whose author lists none says "Photo not found"; one whose vault was asked and failed stays the
// plain broken image.
// Leaving the page stops its read and lets its blob: URL go. When the gate changes (a follow added, the switch
// flipped) a photo still waiting re-checks it: one now allowed starts, one no longer allowed stops.
import { useEffect, useRef, useState } from "preact/hooks"
import { fipsRef } from "../net/fips-ref.js"
import { fipsMedia, meshAllowed, noVault, onMeshGate } from "../net/fips-media.js"
import { Spinner } from "./Loading.jsx"
import { onRetry, retry } from "../net/media-engine.js"

// Vite only (the node tests have no CSS loader): the spinner and "not reachable" box, wherever a photo is drawn.
if (import.meta.env) import("../styles/media.css")

const NEAR = "600px" // start the read this far before the photo scrolls into view

/** `item`: { url, x?, width?, height? } (noteMedia, imageItem); `author`: the note's pubkey, for its 10063.
 *  `onError`: the caller's, run only when the image stays broken (no mesh try follows). `media`, `allowed`, `gate`:
 *  tests. */
export function MediaImage({ item, author, media = fipsMedia(), allowed = meshAllowed, gate = onMeshGate, onError: broken, ...img }) {
  const first = () => (fipsRef(item.url) ? (allowed(author) ? "lookup" : "failed") : "web")
  // "web": the url itself; "lookup": asking whether the author lists a vault (no mesh yet); "wait": a mesh read is
  // due; "mesh": src is a blob: URL; "failed": not read (the gate); "unreached": the read gave up; "missing": an https
  // photo whose server failed and whose author lists no vault to ask
  const [state, setState] = useState(first)
  const [src, setSrc] = useState(state === "web" ? item.url : undefined)
  const [why, setWhy] = useState("")
  const box = useRef(), ctl = useRef()
  const gated = useRef(false) // a mesh read is due but the author may not use the mesh (yet)
  const tried = useRef(false) // this web photo's one mesh try found no vault to ask
  const [ver, setVer] = useState(0)
  useEffect(() => gate(() => setVer(v => v + 1)), [gate])
  // "Try again" (media engine): a web photo that didn't load, with no mesh try left, shows a box with the button
  // instead of the broken-image icon; the browser coming back online tries it again by itself.
  const [tries, setTries] = useState(0)
  const again = () => { retry(item.url); setTries(n => n + 1); setSrc(item.url); setState("web") }
  useEffect(() => (state === "retry" ? onRetry(u => { if (u == null || u === item.url) again() }) : undefined), [state, item.url])

  useEffect(() => {
    const s = first()
    gated.current = s === "failed"
    tried.current = false
    setState(s); setSrc(s === "web" ? item.url : undefined)
    return () => ctl.current?.abort() // a new url or gone from the page: the read stops, the URL can be released
  }, [item.url])

  // The gate changed: a photo held back only by it starts now; one waiting or reading that may no longer stops.
  useEffect(() => {
    if (!ver) return
    const ok = allowed(author)
    if (ok && gated.current) { gated.current = false; setState("lookup") }
    else if (!ok && (state === "wait" || state === "lookup")) {
      gated.current = true
      // An https photo goes back to its own (broken) image; only a .fips link has nothing else to show.
      if (fipsRef(item.url)) { setWhy("mesh photos are off for this note"); setState("failed") }
      else { setSrc(item.url); setState("web") }
    }
  }, [ver])

  // The vault first: the mesh box only shows once the author lists one to ask (Logen 2026-11-19: a 404 https photo
  // showed "Loading image over the mesh…", then a vault message, from an author with no vault at all).
  useEffect(() => {
    if (state !== "lookup") return
    let live = true
    const done = src => {
      if (!live) return
      const next = afterLookup(src, item)
      if (next !== "wait") { tried.current = true; setWhy("the author lists no vault") }
      setState(next)
    }
    Promise.resolve(media.source ? media.source(item, author) : true).then(done, () => done(undefined))
    return () => { live = false }
  }, [state, item.url])

  useEffect(() => {
    if (state !== "wait") return
    let live = true, got = false
    const start = () => {
      ctl.current?.abort()
      const c = (ctl.current = new AbortController())
      media.fallback(item, author, { signal: c.signal }).then(
        u => { got = true; if (live) { setSrc(u); setState("mesh") } },
        e => {
          if (!live || e?.name === "AbortError") return
          const next = afterMeshFail(e, item)
          if (next === "web") { tried.current = true; setSrc(item.url) }
          setWhy(String(e?.message ?? e)); setState(next)
        })
    }
    const el = box.current
    const io = el && typeof IntersectionObserver === "function"
      && new IntersectionObserver(es => { if (es.some(e => e.isIntersecting)) { io.disconnect(); start() } }, { rootMargin: NEAR })
    if (io) io.observe(el)
    else start()
    return () => { live = false; if (io) io.disconnect(); if (!got) ctl.current?.abort() }
  }, [state, item.url])

  // A web photo whose server fails gets one mesh try when there is a hash to ask for and the author may use the mesh.
  const onError = e => {
    if (state === "web" && item.x && !tried.current && allowed(author)) return setState("lookup")
    if (state === "web" && item.x && !tried.current) gated.current = true // a later follow or the switch can still start a mesh try
    if (broken) return broken(e)
    if (state === "web" && /^https?:/i.test(src ?? "")) setState("retry")
  }

  if (state === "retry") return <RetryBox item={item} onRetry={again} />
  if (state !== "web" && state !== "mesh") return <MeshBox state={state} item={item} why={why} box={box} />
  return <img key={tries} src={src} alt="" referrerpolicy="no-referrer" onError={onError} {...img} />
}

/** Where a photo goes when its mesh read fails. An https photo goes back to its own image, shown broken: it is not
 *  the vault's link, so "Couldn't reach the owner's vault" would blame the wrong server. A .fips link has no https copy:
 *  "failed" when there was no vault to ask, "unreached" when its vault was asked and didn't answer. */
export const afterMeshFail = (e, item) => (fipsRef(item.url) ? (noVault(e) ? "failed" : "unreached") : "web")

/** After asking for the author's vaults: read over the mesh when there is one; else an https photo is "missing" (its
 *  server failed, nothing else has it) and a .fips link "failed" (not reachable, as before). */
export const afterLookup = (src, item) => (src ? "wait" : fipsRef(item.url) ? "failed" : "missing")

export const LOADING_TEXT = "Loading image over the mesh…"
export const MISSING_TEXT = "Photo not found"
export const UNREACHED_TEXT = "Couldn't reach the owner's vault"

export const RETRY_TEXT = "Photo didn't load"

/** A web photo that didn't load: its place, the words and Try again (the tap stays here, not on the note). */
export function RetryBox({ item, onRetry }) {
  return <span class="media-mesh failed" style={ratio(item)} role="status">
    <span class="media-mesh-text">{RETRY_TEXT}</span>
    <button type="button" class="media-retry" onClick={e => { e.stopPropagation(); e.preventDefault(); onRetry() }}>Try again</button>
  </span>
}

/** What stands in the photo's place while it isn't one: loading over the mesh, not read, or the read gave up. */
export function MeshBox({ state, item, why = "", box }) {
  if (state === "wait") return <span ref={box} class="media-mesh" style={ratio(item)} role="status"><Spinner /><span class="media-mesh-text">{LOADING_TEXT}</span></span>
  // Asking whether there is a vault: the photo's place held, quietly (no spinner or mesh words yet).
  if (state === "lookup") return <span class="media-mesh" style={ratio(item)} aria-busy="true" />
  const text = state === "unreached" ? UNREACHED_TEXT : state === "missing" ? MISSING_TEXT : "Photo not reachable"
  return <span class="media-mesh failed" style={ratio(item)} title={why || text}><span class="media-mesh-text">{text}</span></span>
}

// Hold the photo's own shape while it loads, when the note says it.
const ratio = it => (it.width && it.height ? { aspectRatio: `${it.width} / ${it.height}` } : undefined)
