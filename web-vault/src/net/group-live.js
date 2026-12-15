// Which joined groups have a voice room going now (Logen c9604551): from each group's relay-signed 39004 (LiveKit
// participants, pyramid v1.5.1+), which net/groups.js already reads for every joined group on its one metadata REQ
// (`voiceHere`, group-fold.js). Nothing here asks a relay. A group with no 39004 yet is not live: only a list with
// someone in it says so, and the next 39004 with nobody in it clears it.
import { groupKey } from "./group-ref.js"

/** Joined groups with someone in their room -> Map(group key -> how many), for the account `g` was loaded for. */
export function liveGroups(g, me = g?.me) {
  const out = new Map()
  if (!me || g?.me !== me) return out
  for (const e of g.entries ?? []) {
    const k = groupKey(e.ref), n = g.groups?.get(k)?.voiceHere?.length ?? 0
    if (n > 0) out.set(k, n)
  }
  return out
}

/** A group row's pill: "Live · 3". */
export const livePillText = n => `Live · ${n}`
