// nostr.build's GIF search as a grid (gif-search.js): the composer's GIF button and the Meme sheet's "GIFs" side.
// Tiles show each GIF's still (small, and nothing animates under the pointer, so a long grid never stalls Safari);
// the attribution sits in the header, as nostr.build asks. Search runs on Enter, and "Show more GIFs" pages on.
import { useEffect, useRef, useState } from "preact/hooks"
import { searchGifs } from "./gif-search.js"

/** `onPick(gif)`; `meme`: only GIFs small enough to write on. */
export function GifGrid({ onPick, meme = false, autoFocus = true }) {
  const [q, setQ] = useState("")
  const [asked, setAsked] = useState("")
  const [items, setItems] = useState([])
  const [page, setPage] = useState(0)
  const [state, setState] = useState("idle") // idle | busy | done | more | error
  const [err, setErr] = useState("")
  const stop = useRef(null)
  const last = useRef(null) // what was asked for last, for Try Again: { query, p }
  useEffect(() => () => stop.current?.abort(), [])

  const run = async (query, p) => {
    stop.current?.abort()
    last.current = { query, p }
    const c = (stop.current = new AbortController())
    setState("busy"); setErr("")
    try {
      const got = await searchGifs(query, { page: p, meme, signal: c.signal })
      if (c.signal.aborted) return
      setItems(list => (p ? [...list, ...got.filter(g => !list.some(x => x.id === g.id))] : got))
      setPage(p); setAsked(query)
      setState(got.length ? "more" : "done")
    } catch (e) {
      if (c.signal.aborted) return
      setErr(String(e?.message ?? e)); setState("error")
    }
  }
  const submit = e => { e.preventDefault(); const t = q.trim(); if (t) run(t, 0) }

  return (
    <div class="gif-grid-wrap">
      <form class="meme-search" onSubmit={submit} role="search">
        <input type="search" value={q} onInput={e => setQ(e.currentTarget.value)} placeholder="Search GIFs, then press Enter"
          aria-label="Search GIFs" autoFocus={autoFocus} enterKeyHint="search" />
      </form>
      <p class="muted small meme-credit">GIFs from <a href="https://nostr.build" target="_blank" rel="noopener noreferrer">nostr.build</a></p>
      <div class="meme-grid-scroll">
        {state === "error" && <p class="meme-message" role="alert">{err} <button type="button" class="small" onClick={() => run(last.current.query, last.current.p)}>Try Again</button></p>}
        {state === "idle" && <p class="meme-message muted">Search nostr.build for a GIF.</p>}
        {state === "done" && !items.length && <p class="meme-message muted">No GIFs found for “{asked}”.</p>}
        {items.length > 0 && (
          <ul class="meme-grid" aria-label="GIFs" aria-busy={state === "busy"}>
            {items.map(g => (
              <li key={g.id}>
                <button type="button" class="meme-tile" style={{ aspectRatio: String(g.aspect) }} onClick={() => onPick(g)} aria-label={g.title || "GIF"} title={g.title}>
                  <img src={g.still} alt="" loading="lazy" decoding="async" referrerPolicy="no-referrer" />
                </button>
              </li>
            ))}
          </ul>
        )}
        {state === "busy" && <p class="meme-message muted" role="status">Searching…</p>}
        {state === "more" && <button type="button" class="small meme-more" onClick={() => run(asked, page + 1)}>Show more GIFs</button>}
      </div>
    </div>
  )
}
