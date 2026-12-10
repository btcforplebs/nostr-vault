// Following's one-time question (Logen, Following missing-notes fix): "N people you follow have no relay list. Look
// for their notes on public relays? Yes / Not now". Shown only until it is answered, here or in Settings › Feed
// (net/public-fallback.js), and only when the outbox plan heard some follows have no list. Yes turns the setting on and
// syncs at once, so their notes come in; Not now keeps it off. The same words as the iPhone/Mac and Android apps.
import { useEffect, useState } from "preact/hooks"
import { publicFallbackAnswered, publicFallbackAsk, setPublicFallback } from "../net/public-fallback.js"

/** `plan()`: the Following outbox plan (a Promise of feed-outbox-plan.js outboxPlan's Map, with `noList`). */
export function PublicFallbackCard({ plan, onYes }) {
  const [n, setN] = useState(0)
  const [answered, setAnswered] = useState(() => publicFallbackAnswered())
  useEffect(() => {
    if (answered) return
    let live = true
    Promise.resolve(plan()).then(p => { if (live) setN(p?.noList?.length ?? 0) }, () => {})
    return () => { live = false }
  }, [answered])
  if (answered || !n) return null
  const answer = yes => { setPublicFallback(yes); setAnswered(true); if (yes) onYes?.() }
  return (
    <section class="public-fallback-card" role="group" aria-labelledby="public-fallback-ask">
      <p id="public-fallback-ask">{publicFallbackAsk(n)}</p>
      <div class="public-fallback-actions">
        <button type="button" onClick={() => answer(false)}>Not now</button>
        <button type="button" class="primary" onClick={() => answer(true)}>Yes</button>
      </div>
    </section>
  )
}
