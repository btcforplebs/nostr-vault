// The Web of Trust as a list (parity #7): the people the globe shows for the layer picked, in the globe's order
// (your follows, then the people your follows vouch for, then further out), each by how many of your follows follow
// them. No JSX, so tests can import it. A row's words match the layer menu (wot.js LAYERS): Hop 2 is the extended
// people only, as the Hop 2 layer shows; the people further out are Hop 3-5 (Apple and Android say the same).

/** -> [{ pk, layer: "follow" | "extended" | "further", links }]: the layer's people (wot.js LAYERS ids), only those
 *  `lit` leaves lit when it is a Set (the Follow you back filter). */
export function listPeople(web, layer = "everyone", lit = null) {
  if (!web) return []
  const links = pk => web.linkers.get(pk)?.length ?? 0
  const byLinks = (a, b) => links(b) - links(a) || (a < b ? -1 : 1)
  const groups = layer === "following" ? [["follow", web.follows]] : layer === "close" ? [["extended", web.extended]]
    : [["follow", web.follows], ["extended", web.extended], ["further", web.further]]
  const out = []
  for (const [name, pks] of groups) for (const pk of [...pks].sort(byLinks)) if (!lit || lit.has(pk)) out.push({ pk, layer: name, links: links(pk) })
  return out
}

/** A row's second line: where they sit, and how many of your follows follow them. */
export function rowLine({ layer, links }) {
  const where = HOP_WORDS[layer] ?? HOP_WORDS.further
  return links ? `${where} · followed by ${links.toLocaleString()} you follow` : where
}

/** Where a person sits, in the layer menu's words. Also the globe's label (WotGlobe.jsx). */
export const HOP_WORDS = { follow: "You follow them", extended: "Hop 2", further: "Hop 3-5" }

/** The globe's screen-reader label: follows, Hop 2 and Hop 3-5 counted apart, as the layers split them. */
export function globeLabel(web, whose = null) {
  const n = x => x.length.toLocaleString()
  return `Globe of ${whose ? `${whose}'s` : "your"} web: ${n(web.follows)} follows, ${n(web.extended)} at Hop 2, ${n(web.further)} at Hop 3-5. Drag to spin, scroll or pinch to zoom, double-click to come back to the start.`
}

/** Rows drawn at a time; "Show more" adds the next lot. */
export const LIST_PAGE = 100
