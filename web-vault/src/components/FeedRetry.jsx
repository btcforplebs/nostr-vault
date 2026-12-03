// An empty Following feed after a failed sync: it tries again on its own (and when the browser comes back online),
// says so in plain words, and offers one "Try again" (net/feed-fallback.js; Logen go ee12548d). The no-Refresh rule
// (FeedScreen, Logen 2026-11-04) is for a working feed: a broken first feed needs a way out.
// Also the line a new account sees while its first events (its follow list) are still waiting for a relay
// (net/first-publish.js).
import { useEffect, useState } from "preact/hooks"
import { feedRetryWait, shouldRetryFeed, FEED_FAILED_EMPTY } from "../net/feed-fallback.js"
import { onFirstPublishChange } from "../net/first-publish.js"

/** `failed`: { n } after each failed sync, null after a good one. Calls `retry()` on a backoff and on "online". */
export function useFeedRetry({ failed, have, follows, enabled, retry }) {
  const on = enabled && shouldRetryFeed({ failed, have, follows })
  useEffect(() => {
    if (!on || !globalThis.addEventListener) return
    const t = setTimeout(() => { if (!document.hidden) retry() }, feedRetryWait((failed?.n ?? 1) - 1))
    const online = () => retry()
    addEventListener("online", online)
    return () => { clearTimeout(t); removeEventListener("online", online) }
  }, [on, failed?.n])
}

export function FeedFailedEmpty({ onRetry, busy }) {
  return <div class="empty feed-failed">
    <p>{FEED_FAILED_EMPTY}</p>
    <button type="button" class="secondary" disabled={busy} onClick={onRetry}>Try again</button>
  </div>
}

export const FIRST_PUBLISH_WAITING = "Your follows will be saved when you're back online."

/** Shown while this account's first events haven't reached a relay yet. */
export function FirstPublishNote({ me }) {
  const [waiting, setWaiting] = useState(false)
  useEffect(() => onFirstPublishChange(p => setWaiting(p.includes(me))), [me])
  return waiting ? <div class="status-line muted small" role="status">{FIRST_PUBLISH_WAITING}</div> : null
}
