// "Hosted by" on a Nostr show's page (audio hosting plan R0; iPhone and Android show the same line). A host whose own
// 10064/10164 lists the show is a host; one only the show names reads "claims host" (podcast-host-claims.js), so a
// show can't borrow someone's name. A tap opens the person's profile.
import { useEffect, useState } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { fetchProfiles, getProfile, onProfiles } from "../../net/profiles.js"
import { hostLine } from "./podcast-host-claims.js"

const shortNpub = pk => { try { return npubEncode(pk).slice(0, 12) + "…" } catch { return pk.slice(0, 8) } }

export function PodcastHosts({ ctx, hosts, claimed }) {
  const [, setTick] = useState(0)
  const people = hostLine(hosts, claimed)
  const keys = people.map(p => p.pubkey).join(",")
  useEffect(() => {
    if (people.length) fetchProfiles(ctx?.vault, people.map(p => p.pubkey), ctx?.account?.relays?.read ?? [], { save: false }).catch(() => {})
    return onProfiles(() => setTick(t => t + 1))
  }, [keys])
  if (!people.length) return null
  return (
    <p class="muted small podcast-hosts">
      Hosted by{" "}
      {people.map((p, i) => (
        <span key={p.pubkey}>
          {i > 0 && ", "}
          <a href={`#/profile/${p.pubkey}`}>{getProfile(p.pubkey)?.name || shortNpub(p.pubkey)}</a>
          {p.claimed && <span class="podcast-claims" title="The show names this person, but their own list of shows doesn't include it."> (claims host)</span>}
        </span>
      ))}
    </p>
  )
}
