// Zap an artist, a podcaster or a commenter (Audio plan B8; iPhone AudioZapPill, Android AudioZapPill.kt): the same
// zap button as a note's, paying the person and naming what the zap is for (readers/audio-zap-item.js). Shown only
// once their profile has a lightning address. Exported for the podcast pages:
//   <AudioZap pubkey={podcasterHex} target={podcastTarget("episode", guid, link)} linkedByFeed />
// A podcaster an RSS feed names is "linked by the feed", never verified.
import { useEffect } from "preact/hooks"
import { ZapButton } from "../components/ZapButton.jsx"
import { useProfile } from "../components/useProfile.js"
import { actionContext } from "../net/actions.js"
import { fetchProfiles } from "../net/profiles.js"
import { audioZapItem } from "./audio-zap-item.js"

export function AudioZap({ pubkey, target = null, commentId = null, linkedByFeed = false }) {
  const profile = useProfile(pubkey)
  useEffect(() => {
    const ctx = actionContext()
    if (pubkey && ctx) fetchProfiles(ctx.vault, [pubkey], ctx.account.relays.read, { save: false }).catch(() => {})
  }, [pubkey])
  if (!pubkey || !(profile?.lud16 || profile?.lud06)) return null
  const item = audioZapItem(target, commentId)
  // A comment's zap counts on the comment, as a note's does (ZapButton totals by note id).
  const note = commentId ? { id: commentId, pubkey } : undefined
  return (
    <span class="note-actions audio-zap" title={linkedByFeed ? "Podcaster on Nostr, linked by the feed" : undefined}
      aria-label={linkedByFeed ? "Zap the podcaster, linked by the feed" : undefined}>
      <ZapButton pubkey={pubkey} note={note} item={item} />
    </span>
  )
}
