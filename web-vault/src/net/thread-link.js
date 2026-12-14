// A thread's address. A repost opened from the feed carries who reposted it (#/thread/<id>?by=<pubkey>), so the thread
// page draws "X reposted" on the note that was opened, as the feed card did (Tidy's check, nv-bugperf 952b91e1).

const HEX = /^[0-9a-f]{64}$/

/** "#/thread/<id>", with "?by=<pubkey>" when `by` is a reposter's hex pubkey. */
export const threadHash = (id, by = null) => `#/thread/${id}${by && HEX.test(by) ? `?by=${by}` : ""}`

/** The reposter an address carries (its ?by=), or null when it has none or it isn't a hex pubkey. */
export function reposterOf(hash = "") {
  const i = hash.indexOf("?")
  const by = i < 0 ? null : new URLSearchParams(hash.slice(i + 1)).get("by")
  return by && HEX.test(by) ? by : null
}
