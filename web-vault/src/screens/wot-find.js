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

// #/wot?layer=<id>: the WoT page showing that layer (the dock's hold menu, Logen 12-03). Spent the same way as find=1.
export const LAYER_PARAM = "layer"

/** The layer id `hash` asks for, or null. Which ids exist is the page's business (wot.js LAYERS, wot-hop-layers.js). */
export const asksLayer = hash => (/^#\/wot(\?|$)/.test(hash ?? "") && new URLSearchParams(String(hash).split("?")[1] ?? "").get(LAYER_PARAM)) || null

/** The asked-for layer taken out of the address (keeping find=1 if it is there too), or null. */
export function spendLayer(loc = globalThis.location, hist = globalThis.history) {
  const id = asksLayer(loc?.hash)
  if (!id) return null
  hist?.replaceState(hist.state, "", asksFind(loc.hash) ? "#/wot?find=1" : "#/wot")
  return id
}

// The layer the WoT page shows now, so the dock's menu can tick it. "everyone" until the page has been open.
let shown = "everyone"
export const wotLayerShown = () => shown
/** The layer a tap on the WoT tab opens: the one shown while WoT is the tab, else Everyone, because the page opens
 *  fresh on Everyone (WotScreen.jsx) and the module keeps the last one it showed. As the phone, ticks only on its tab. */
export const wotLayerToOpen = route => (route === "wot" ? shown : "everyone")
export const noteWotLayer = id => { shown = id }
