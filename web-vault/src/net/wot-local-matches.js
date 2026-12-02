// The WoT page search's names on hand (screens/WotSearch.jsx): people in your web whose names match what is typed,
// shown at once and mixed in with what the search relays send.
import { getProfile } from "./profiles.js"
import { parseQuery, MIN_QUERY } from "./search.js"
import { nameMatcher } from "./people-rank.js"

export const LOCAL_MAX = 30

/** Your web's people whose names match `text`: shown at once, before any relay answers. */
export function localMatches(everyone, text, profileOf = getProfile, max = LOCAL_MAX) {
  const q = parseQuery(text)
  if (q.type !== "search" || q.text.length < MIN_QUERY) return []
  const match = nameMatcher(q.text)
  const out = []
  for (const pk of everyone) {
    if (match(profileOf(pk)) <= 3) out.push(pk)
    if (out.length >= max) break
  }
  return out
}

