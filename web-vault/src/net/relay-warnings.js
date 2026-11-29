// Settings › Relays' warnings (outbox model §2, Logen's approved words 2026-11-29, the same on every platform): what is
// missing or thin in the relay list (My posts = write, Mentions = read) and the message inbox (kind 10050). The web
// has no Search column, so its warning isn't here. Each is { id, text }, worst first.
import { RECOMMENDED_RELAYS } from "./pool.js"
import { relayKey } from "./own-relays.js"

const sameRelay = (a, b) => (relayKey(a) ?? a) === (relayKey(b) ?? b)

export const RELAY_WARNINGS = {
  noPosts: "No relay for your posts. Turn one on, or nobody can read what you post.",
  noMentions: "No relay for mentions. Replies and tags from other people won't reach you.",
  oneMentions: "Only one relay for mentions. Add a second, so replies still reach you if it goes down.",
  noMessages: "No relay for messages. People can't send you private messages.",
  oneMessages: "Only one relay for messages. Add a second, so messages still arrive if it goes down.",
  manyPosts: "More than 4 relays for your posts. Other apps only check a few; 2 or 3 is plenty.",
}

/** The warnings for these rows ({ url, read, write }) and `messages` (how many message relays, or null while that list
 *  is still loading: then nothing is said about it). -> [{ id, text }] */
export function relayWarnings(rows, messages = null) {
  const posts = rows.filter(r => r.write).length, mentions = rows.filter(r => r.read).length
  const out = []
  const say = id => out.push({ id, text: RELAY_WARNINGS[id] })
  if (!posts) say("noPosts")
  if (!mentions) say("noMentions")
  else if (mentions === 1) say("oneMentions")
  if (messages === 0) say("noMessages")
  else if (messages === 1) say("oneMessages")
  if (posts > 4) say("manyPosts")
  return out
}

/** Whether `url` is one of the recommended relays (its Recommended badge). */
export const isRecommended = url => RECOMMENDED_RELAYS.some(r => sameRelay(r, url))

/** "Use recommended relays" (RelayDraft.useRecommended): every recommended relay on with both jobs, first and in that
 *  order; every other relay kept but turned off (neither job), so Save leaves it out and a switch brings it back. */
export function recommendedRows(rows) {
  const rec = RECOMMENDED_RELAYS.map(url => ({ url: rows.find(r => sameRelay(r.url, url))?.url ?? url, read: true, write: true }))
  return [...rec, ...rows.filter(r => !isRecommended(r.url)).map(r => ({ ...r, read: false, write: false }))]
}
