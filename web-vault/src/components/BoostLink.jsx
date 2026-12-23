// A boost post's link: its Play row (readers/podcasts/BoostPlayCard.jsx) once that code is here and the episode is
// found, until then the link's own card, or nothing when the post has no link for it. The podcast code loads only for a
// boost post, never with the feed.
import { useEffect, useState } from "preact/hooks"
import { LinkCard } from "./LinkCard.jsx"

let Card = null
export function BoostLink({ boost, url = null, load = true }) {
  const [, setReady] = useState(!!Card)
  useEffect(() => {
    if (Card) return
    let live = true
    import("../readers/podcasts/BoostPlayCard.jsx").then(m => { Card = m.BoostPlayCard; if (live) setReady(true) }, () => {})
    return () => { live = false }
  }, [])
  const link = url ? <LinkCard url={url} load={load} /> : null
  return Card ? <Card boost={boost} url={url} load={load} fallback={link} /> : link
}
