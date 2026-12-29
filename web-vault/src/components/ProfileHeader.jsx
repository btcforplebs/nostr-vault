import { useEffect, useState } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { Avatar } from "./Avatar.jsx"
import { Badges } from "./Badges.jsx"
import { useProfile } from "./useProfile.js"
import { fetchFollowers, fetchFollowersInWeb, keptFollowers, totalSettled, webKey } from "../net/followers.js"
import { keptVertexAnswer, vertexLookups } from "../net/vertex.js"
import { followersEmptyText } from "./follow-counts.js"
import { FollowListPopup } from "./FollowListPopup.jsx"
import { followersLabel } from "./outside-web.js"
import { MediaLightbox } from "./MediaLightbox.jsx"
import { imageItem } from "../net/note-media.js"
import { meshAway, meshHost } from "../net/mesh-host.js"
import { liteMedia } from "../net/lite-media.js"
import { decorPlan } from "../net/media-policy.js" // Low data: no banner / link-card image
import { NoteText } from "./NoteText.jsx"
import { emojiNodes } from "./CustomEmoji.jsx"
import { PublicKeyLabel } from "./PublicKeyLabel.jsx"
import { lightningOf } from "../net/zaps.js"

if (import.meta.env) import("../styles/profile.css")

/** The iOS profile header (ProfileContent+Header): banner a third of the width fading to black, a 72 ringed avatar
 *  half over it, name + the seal (on a NIP-05, as on note rows and the iPhone) with the YOU / MUTUAL / FOLLOWING /
 *  FOLLOWS YOU badge at the right edge, bio, chips, counts, then `children` (Edit Profile or Follow, and WoT).
 *  Following and Followers count only people inside your web (Logen 2026-11-27, your own profile and everyone
 *  else's): `follows` is the caller's in-web count, and `webKeys` (the gate's web, webKeysOf) are who Followers counts,
 *  asked for after the header is drawn (net/followers.js fetchFollowersInWeb); "—" until a relay counts it. Followers
 *  is one number (Logen 2026-12-02): "N in web of trust" with Follower Counts from Vertex off ("+" after N while
 *  `webReady` is false or relays are still counting), "M in network" with it on (Vertex's count, asked with `signer`,
 *  a key kept here, else the largest relay count until Vertex answers). A tap on either number opens the list behind it
 *  (FollowListPopup, Logen 098b4597) on that tab, with the same numbers: `followsList`, the people Following counts,
 *  and Vertex's top followers when it is on. */
export function ProfileHeader({ ctx = null, pubkey, follows, followsList = null, webKeys = [], webReady = true, you = true, relation = "", signer = null, children }) {
  const p = useProfile(pubkey)
  const lnShown = lightningOf(p)?.lud16
  const followers = useFollowers(pubkey, webKeys)
  const vertex = vertexLookups()
  const total = useTotalFollowers(pubkey, signer, vertex)
  const label = followersLabel({ inWeb: followers.n, total, vertex, partial: !webReady || !followers.done, fmt })
  const answer = vertex ? keptVertexAnswer(pubkey) ?? null : null // read on each draw: useTotalFollowers draws when Vertex answers
  const counts = {
    following: { n: follows ?? null, text: follows != null ? fmt(follows) : "—" },
    followers: { n: vertex ? total : followers.n, text: label.n, words: label.words },
  }
  const [listing, setListing] = useState("") // "following" | "followers": the popup, open on that tab
  const npub = npubEncode(pubkey)
  // Offline, the banner URL fails: drop the img so the gradient shows, not a broken-image icon. Keyed on the URL so a newer one gets its chance.
  const [badBanner, setBadBanner] = useState("")
  // profiles.js keeps website only as an http(s) URL, so it goes into href as-is.
  const site = p?.website?.replace(/^https?:\/\//, "").replace(/\/$/, "")
  // A tap on the picture or the banner opens it full size (ProfileSupport); a tap on the npub or lightning chip copies
  // it and says so for two seconds (ProfileContent+Header).
  const [full, setFull] = useState(null) // the URL open full size
  const [copied, setCopied] = useState("") // "npub" | "ln"
  const copy = (what, text) => navigator.clipboard?.writeText(text).then(() => { setCopied(what); setTimeout(() => setCopied(c => (c === what ? "" : c)), 2000) }).catch(() => {})
  return (
    <header class="profile-header">
      <div class="banner">{p?.banner && !meshAway(p.banner) && badBanner !== p.banner && decorPlan({ lowData: liteMedia() }) !== "none" && (
        <button type="button" class="banner-open" aria-label="Open the banner full size" onClick={() => setFull(p.banner)}><img src={p.banner} alt="" onError={() => setBadBanner(p.banner)} /></button>
      )}</div>
      <div class="profile-id">
        {p?.picture && !meshAway(p.picture)
          ? <button type="button" class="avatar-open" aria-label="Open the picture full size" onClick={() => setFull(p.picture)}><Avatar pubkey={pubkey} size={72} ring /></button>
          : <Avatar pubkey={pubkey} size={72} ring />}
        <div class="profile-names">
          <div class="profile-name-row">
            <h1>{emojiNodes(p?.display_name || p?.name || npub.slice(0, 16) + "…", p?.emoji)}</h1>
            <Badges pubkey={pubkey} />
            <span class="profile-badge">{you ? <span class="you-badge">YOU</span> : <Relation kind={relation} />}</span>
          </div>
          {p?.nip05 && <div class="profile-nip05">{p.nip05.replace(/^_@/, "")}</div>}
        </div>
      </div>
      <PublicKeyLabel pubkey={pubkey} />
      {/* The bio reads like a note: nostr:npub as @name, links as links (NoteText). Quotes stay short references
          (depth 1) and pictures wait for a tap, so a stranger's bio can't fill the header. */}
      {p?.about && <div class="about"><NoteText content={p.about} depth={1} images={false} memoryOnly={!you} /></div>}
      <div class="chips">
        {/* The address zaps go to (lightningOf: lud16 first); a bare lud06 LNURL isn't shown, it can't be read. */}
        {lnShown && <button class={`chip chip-ln${copied === "ln" ? " copied" : ""}`} type="button" title="Copy lightning address" onClick={() => copy("ln", lnShown)}>
          {copied === "ln" ? <Icon d={CHECK} /> : <Icon d="M13 2L4 14h7l-1 8 9-12h-7z" fill />}{copied === "ln" ? "Copied" : lnShown}</button>}
        {site && (meshHost(p.website) ? <span class="chip">{site}</span>
          : <a class="chip" href={p.website} target="_blank" rel="noopener noreferrer"><Icon d="M12 3a9 9 0 1 0 0 18 9 9 0 0 0 0-18zM3 12h18M12 3c2.5 2.6 3.8 5.6 3.8 9s-1.3 6.4-3.8 9c-2.5-2.6-3.8-5.6-3.8-9S9.5 5.6 12 3z" />{site}</a>)}
        <button class={`chip${copied === "npub" ? " copied" : ""}`} type="button" title="Copy npub" onClick={() => copy("npub", npub)}>
          {copied === "npub" ? <Icon d={CHECK} /> : <Icon d="M15 7a4 4 0 1 0-3.9 4.9L4 19v2h3v-2h2v-2h2l1.4-1.4" />}{copied === "npub" ? "Copied" : `${npub.slice(0, 12)}…${npub.slice(-7)}`}</button>
      </div>
      <div class="counts">
        <button type="button" class="follow-count" onClick={() => setListing("following")}><b>{counts.following.text}</b> Following</button>
        <button type="button" class="follow-count" onClick={() => setListing("followers")}><b>{label.n}</b> {label.words}</button>
      </div>
      {listing && <FollowListPopup ctx={ctx} pubkey={pubkey} tab={listing} following={followsList} followers={answer?.top ?? []} counts={counts}
        empty={followersEmptyText({ vertexOn: vertex, localKey: signer?.method === "local" && !signer.readOnly, asked: !!answer })} onClose={() => setListing("")} />}
      {children}
      {full && <MediaLightbox items={[imageItem(full)]} author={pubkey} onClose={() => setFull(null)} />}
    </header>
  )
}

// As PersonProfileView.badge: MUTUAL in the verified teal with its ∞, else FOLLOWING (green) and/or FOLLOWS YOU (grey).
function Relation({ kind }) {
  if (kind === "mutual") return <span class="rel-badge mutual"><b aria-hidden="true">∞</b>MUTUAL</span>
  if (kind === "following") return <span class="rel-badge following">FOLLOWING</span>
  if (kind === "follows-you") return <span class="rel-badge follows-you">FOLLOWS YOU</span>
  return null
}

/** pk's followers inside your web, filled in once the relays answer; a count kept from a recent open shows at once.
 *  Asked again when the web grows (the follows' lists coming in), keeping the last number up meanwhile. */
function useFollowers(pk, webKeys) {
  const web = webKey(webKeys)
  const [n, setN] = useState(() => keptFollowers(pk, Date.now(), web) ?? null)
  const [done, setDone] = useState(() => keptFollowers(pk, Date.now(), web) != null)
  useEffect(() => {
    const kept = keptFollowers(pk, Date.now(), web)
    if (kept != null) { setN(kept); setDone(true); return }
    let live = true
    setDone(false)
    fetchFollowersInWeb(pk, webKeys, c => { if (live) setN(c) }).catch(() => {}).finally(() => { if (live) setDone(true) })
    return () => { live = false }
  }, [pk, web])
  useEffect(() => { setN(keptFollowers(pk, Date.now(), web) ?? null) }, [pk])
  return { n, done }
}

/** Every follower of pk, asked only while Follower Counts from Vertex is on (`vertex`): Vertex's count, else the
 *  largest relay count (net/followers.js fetchFollowers), or null until one answers. A kept count shows at once and
 *  Vertex is still asked. */
function useTotalFollowers(pk, signer, vertex) {
  const [n, setN] = useState(() => keptFollowers(pk) ?? null)
  useEffect(() => {
    setN(keptFollowers(pk) ?? null)
    if (!vertex || totalSettled(pk)) return
    let live = true
    fetchFollowers(pk, c => { if (live) setN(c) }, { signer }).catch(() => {})
    return () => { live = false }
  }, [pk, vertex, signer])
  return n
}

const fmt = n => n >= 1e6 ? short(n / 1e6) + "M" : n >= 1000 ? short(n / 1000) + "k" : String(n)
const short = x => x.toFixed(1).replace(/\.0$/, "")

const CHECK = "M5 12.5l4.5 4.5L19 7"
const Icon = ({ d, fill }) => (
  <svg viewBox="0 0 24 24" width="14" height="14" fill={fill ? "currentColor" : "none"} stroke={fill ? "none" : "currentColor"} stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={d} /></svg>
)
