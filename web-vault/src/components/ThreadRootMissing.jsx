// A thread whose first post no relay answered with. One bad moment with the relays used to leave "wasn't found" up until
// the thread was opened again. It is asked for again by itself after 5 s and 30 s, and each time the browser comes back
// online, while the thread is on screen; "Try again" asks at any time. A post that is really gone stops there.
import { useEffect, useRef, useState } from "preact/hooks"

/** The wait before each ask the thread makes by itself, counted from the end of the ask before it. */
export const ROOT_ASKS_MS = [5_000, 30_000]

/** `missing`: the ask is over and there is no first post. `ask()`: asks once more, a promise. `id`: the opened note,
 *  each with its own ROOT_ASKS_MS. One ask at a time: a reconnect during one is asked for when it ends. */
export function useRootRetry({ missing, id, ask, waits = ROOT_ASKS_MS }) {
  const [made, setMade] = useState({ id, n: 0 })
  const n = made.id === id ? made.n : 0
  const latest = useRef(ask)
  latest.current = ask
  useEffect(() => {
    if (!missing || !globalThis.addEventListener) return
    let live = true, busy = false, again = false
    const run = async () => {
      if (busy) { again = true; return }
      busy = true
      try { await latest.current() } catch {}
      busy = false
      if (live && again) { again = false; run() }
    }
    // `made` moves when the ask ends, so the next wait starts there and this effect outlives its own ask.
    const timer = n < waits.length ? setTimeout(async () => { await run(); if (live) setMade({ id, n: n + 1 }) }, waits[n]) : null
    addEventListener("online", run)
    return () => { live = false; clearTimeout(timer); removeEventListener("online", run) }
  }, [missing, id, n])
}

export function ThreadRootMissing({ onRetry }) {
  return <div class="empty thread-root-missing">
    <p>The note this thread starts from wasn't found.</p>
    <button type="button" class="secondary" onClick={onRetry}>Try again</button>
  </div>
}
