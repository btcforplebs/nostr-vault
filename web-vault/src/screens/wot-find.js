// #/wot?find=1: the WoT page with its global search open, where the "/" key and an old #/search link go now that Search
// has left the tab bar (Logen 12-02). The page opens its search and takes the flag out of the address, so Back and a
// reload don't open it again.
export const FIND_PARAM = "find"

/** Whether `hash` asks for the search open. */
export const asksFind = hash => /^#\/wot(\?|$)/.test(hash ?? "") && new URLSearchParams(String(hash).split("?")[1] ?? "").get(FIND_PARAM) === "1"

/** The flag taken out of the address, keeping its place in history. */
export function spendFind(loc = globalThis.location, hist = globalThis.history) {
  if (!asksFind(loc?.hash)) return false
  hist?.replaceState(hist.state, "", "#/wot")
  return true
}
