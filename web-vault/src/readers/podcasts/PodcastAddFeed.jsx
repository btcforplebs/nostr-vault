// "Add RSS link" (Audio plan B6; iPhone PodcastAddFeedView, Android PodcastAddFeedScreen.kt): paste a show's feed, check
// it reads, then open its page to subscribe. A feed whose host doesn't allow browsers says so (plan §8, no proxy).
import { useState } from "preact/hooks"
import { loadShow } from "./podcast-feed-loader.js"
import { subscriptionFeedUrl } from "./podcast-subscriptions.js"

export function PodcastAddFeed({ onOpenShow }) {
  const [text, setText] = useState("")
  const [checking, setChecking] = useState(false)
  const [error, setError] = useState("")
  const check = async e => {
    e?.preventDefault?.()
    const url = subscriptionFeedUrl(text)
    if (!url) { setError("That isn't a web link."); return }
    setChecking(true)
    setError("")
    const st = await loadShow({ type: "feed", url }, { force: true })
    setChecking(false)
    if (st.state === "loaded") onOpenShow({ type: "feed", url })
    else setError(st.error)
  }
  return (
    <form class="podcast-add" onSubmit={check}>
      <p class="muted small">Paste a show's RSS link. Most podcast hosts and show pages list one. On the web, a show loads only when its host lets browsers read the feed.</p>
      <input type="url" class="music-search" value={text} onInput={e => setText(e.currentTarget.value)} placeholder="https://example.com/feed.xml"
        aria-label="RSS link" autocapitalize="off" autocorrect="off" spellcheck={false} />
      <button type="submit" class="primary" disabled={checking || !text.trim()} aria-busy={checking}>{checking ? "Checking…" : "Check"}</button>
      {error && <p class="status-line small">{error}</p>}
    </form>
  )
}
