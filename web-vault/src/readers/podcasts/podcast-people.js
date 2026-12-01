// "Podcasters to follow" (Podcasts page plan 2026-12-01 §2 and §6; iPhone and Android twins pin the same cases): the
// people behind the shows on the page whom you don't follow yet, most shows first. Pure, so node tests load it.
//
// shows: [{ sharers: [pubkey], signer: pubkey | null, hosts: [pubkey] }], one per show on the page: the people who
// listed or linked it, a Nostr show's own key, and the hosts its 10154 names.
// -> [{ pubkey, shows }]: lowercase keys, each show counted once per person, you, your follows and anyone blocked left
// out, most shows first and ties in first-seen order, at most `cap`; [] when fewer than 2 people are left, so the shelf
// hides rather than showing one lonely face.
const HEX64 = /^[0-9a-f]{64}$/

export const PEOPLE_CAP = 20
export const PEOPLE_MIN = 2

export function podcastPeople(shows, { me = null, follows = [], blocked = [], cap = PEOPLE_CAP } = {}) {
  const lower = k => String(k ?? "").toLowerCase()
  const skip = new Set([me, ...follows, ...blocked].filter(Boolean).map(lower))
  const count = new Map() // first-seen order is the Map's order
  for (const show of shows ?? []) {
    const here = new Set([...(show?.sharers ?? []), show?.signer, ...(show?.hosts ?? [])].map(lower))
    for (const pk of here) {
      if (!HEX64.test(pk) || skip.has(pk)) continue
      count.set(pk, (count.get(pk) ?? 0) + 1)
    }
  }
  // Array sort is stable, so ties keep the Map's first-seen order.
  const people = [...count].map(([pubkey, shows]) => ({ pubkey, shows })).sort((a, b) => b.shows - a.shows).slice(0, cap)
  return people.length < PEOPLE_MIN ? [] : people
}
