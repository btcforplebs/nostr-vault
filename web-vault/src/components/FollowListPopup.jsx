// The list behind a profile's two numbers (Logen 2026-12-02, 098b4597), as the iPhone's follow list sheet: titled
// with the person's name, tabs `Following 123` / `In web of trust 494` (or `In network 1.3K`) carrying the header's
// very numbers and words (follow-counts.js), opened on the tab of the number tapped. Following lists the people the
// header counted; the follower tab lists Vertex's top followers by rank (net/vertex.js keptVertexAnswer().top, at most
// 100). Fewer rows than the number: "Showing X of N". Only a picture of someone in your web loads (as ZappersList), and names are read into memory only.
import { useEffect, useState } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { Dialog } from "./Moderation.jsx"
import { Avatar } from "./Avatar.jsx"
import { AuthorName } from "./NoteCard.jsx"
import { useProfile } from "./useProfile.js"
import { useWebTrust } from "./useWebTrust.js"
import { fetchProfiles, getProfile } from "../net/profiles.js"
import { DEFAULT_RELAYS, PROFILE_RELAYS, uniq } from "../net/pool.js"
import { followingEmptyText, showingLine, tabTitle } from "./follow-counts.js"

const PAGE = 100

export function FollowListPopup({ ctx, pubkey, tab: first = "following", following = null, followers = [], counts, empty, onClose }) {
  const [tab, setTab] = useState(first)
  const [shown, setShown] = useState(PAGE)
  const p = useProfile(pubkey)
  const web = useWebTrust(ctx)
  const name = p?.display_name || p?.name || npubEncode(pubkey).slice(0, 12) + "…"
  const rows = (tab === "following" ? following : followers) ?? [] // following: null until their list is read
  const visible = rows.slice(0, shown)
  const line = showingLine(rows.length, counts[tab])
  // Names for the rows on screen, kept in memory only: these are mostly strangers.
  const missing = visible.filter(k => !getProfile(k)).join(",")
  useEffect(() => {
    if (!missing || !ctx?.vault) return
    fetchProfiles(ctx.vault, missing.split(","), uniq([...(ctx.account?.relays?.read ?? []), ...DEFAULT_RELAYS, ...PROFILE_RELAYS]), { save: false }).catch(() => {})
  }, [missing])
  const open = pk => { onClose(); location.hash = `#/profile/${pk}` }
  return (
    <Dialog label={name} onClose={onClose}>
      <div class="follow-list-head"><h3>{name}</h3><button type="button" class="small" onClick={onClose}>Close</button></div>
      <div class="follow-list-tabs" role="tablist">
        {[["following", "Following"], ["followers", tabTitle(counts.followers.words)]].map(([id, label]) => (
          <button key={id} type="button" role="tab" aria-selected={tab === id} class={tab === id ? "on" : ""} onClick={() => { setTab(id); setShown(PAGE) }}>
            {label} <b>{counts[id].text}</b></button>))}
      </div>
      {line && <p class="muted small follow-list-showing">{line}</p>}
      {!rows.length
        ? <p class="muted small">{tab === "followers" ? empty : followingEmptyText(following)}</p>
        : <ul class="follow-list">{visible.map(pk => (
          <li key={pk}><button type="button" class="follow-list-row" onClick={() => open(pk)}>
            <Avatar pubkey={pk} size={32} load={web.inside(pk)} /><AuthorName pubkey={pk} /></button></li>))}
        </ul>}
      {rows.length > shown && <button type="button" class="small" onClick={() => setShown(n => n + PAGE)}>Show more</button>}
    </Dialog>
  )
}
