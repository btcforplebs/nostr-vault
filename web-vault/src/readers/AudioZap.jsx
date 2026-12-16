// Zap an artist, a podcaster or a commenter (Audio plan B8; iPhone AudioZapPill, Android AudioZapPill.kt): the same
// zap button as a note's, paying the person and naming what the zap is for (readers/audio-zap-item.js). Shown only
// once their profile has a lightning address; with `explain` (a Nostr song in Now Playing, song rows), once the profile
// was asked for and names none, a "Can't take zaps" note instead of nothing. Exported for the podcast pages:
//   <AudioZap pubkey={podcasterHex} target={podcastTarget("episode", guid, link)} linkedByFeed />
// A podcaster an RSS feed names is "linked by the feed", never verified.
import { useEffect, useState } from "preact/hooks"
import { ZapButton } from "../components/ZapButton.jsx"
import { useProfile } from "../components/useProfile.js"
import { actionContext } from "../net/actions.js"
import { fetchProfiles } from "../net/profiles.js"
import { lightningOf } from "../net/zaps.js"
import { audioZapItem } from "./audio-zap-item.js"

export function AudioZap({ pubkey, target = null, commentId = null, linkedByFeed = false, explain = false, name = null }) {
  const profile = useProfile(pubkey)
  const [asked, setAsked] = useState(null) // the pubkey whose profile ask finished
  useEffect(() => {
    const ctx = actionContext()
    let live = true
    if (pubkey && ctx) fetchProfiles(ctx.vault, [pubkey], ctx.account.relays.read, { save: false }).catch(() => {}).then(() => live && setAsked(pubkey))
    return () => { live = false }
  }, [pubkey])
  if (!pubkey) return null
  if (!lightningOf(profile)) return explain && asked === pubkey ? <NoZapNote name={profile?.name || name} /> : null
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

/** "Can't take zaps": the artist's profile names no lightning address (song rows, Now Playing). */
export function NoZapNote({ name }) {
  const who = String(name ?? "").trim() || "This artist"
  return <span class="muted small song-no-zap" role="note" title={`${who} can't take zaps yet: no lightning address on their profile.`}>Can't take zaps</span>
}
