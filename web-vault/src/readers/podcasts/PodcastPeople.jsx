// "Podcasters to follow" (NV_PODCASTS_MUSIC_STYLE_2026_12_01.md §2, Logen 2026-12-01: its own round row of people;
// iPhone PodcastPeopleShelf, Android PodcastPeopleShelf.kt): the people behind the shows on the page whom you don't
// follow yet, ranked by podcast-people.js. Round faces like Music's Top artists; a tap opens their profile, which has
// Follow. Hidden with fewer than 2 people (the helper returns []).
import { npubEncode } from "nostr-tools/nip19"
import { Avatar } from "../../components/Avatar.jsx"
import { Row } from "../MusicScreen.jsx"

const shortNpub = pk => { try { return npubEncode(pk).slice(0, 12) + "…" } catch { return pk.slice(0, 8) } }

export function PodcastPeople({ people, nameOf }) {
  if (!people.length) return null
  return (
    <section class="podcast-section podcast-people" aria-label="Podcasters to follow">
      <h3 class="music-head">Podcasters to follow</h3>
      <Row items={people.map(p => ({
        key: p.pubkey, title: nameOf(p.pubkey) || shortNpub(p.pubkey), sub: `Shares ${p.shows} show${p.shows === 1 ? "" : "s"}`,
        face: <Avatar pubkey={p.pubkey} size={120} />, open: () => { location.hash = `#/profile/${p.pubkey}` },
      }))} />
    </section>
  )
}
