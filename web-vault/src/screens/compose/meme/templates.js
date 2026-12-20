// Where a meme's picture comes from: Imgflip's free top 100 (api.imgflip.com/get_memes, fetched once a visit and
// filtered here, never the paid search API) or a GIF from nostr.build's GIF search (gif-search.js). As the iPhone's
// MemeTemplate.swift / ImgflipTemplates.

export const IMGFLIP_ENDPOINT = "https://api.imgflip.com/get_memes"

/** { id, name, image, thumb, aspect, boxes, gif } — `boxes`: the text boxes it was made for (at most 3 to start). */
export function decodeImgflip(body) {
  if (!body?.success || !Array.isArray(body?.data?.memes)) throw new Error("Couldn't load meme templates. Check your connection and try again.")
  return body.data.memes.flatMap(m => {
    let url
    try { url = new URL(m.url) } catch { return [] }
    // Only Imgflip's own image host, and only over https.
    if (url.protocol !== "https:" || !(url.hostname === "imgflip.com" || url.hostname.endsWith(".imgflip.com"))) return []
    if (!(m.width > 0 && m.height > 0)) return []
    return [{ id: `imgflip:${m.id}`, name: String(m.name ?? "Meme"), image: url.href, thumb: url.href,
      aspect: m.width / m.height, boxes: Math.max(1, Number(m.box_count) || 2), gif: false }]
  })
}

/** Every typed word has to be in the name. */
export function filterTemplates(list, query) {
  const words = String(query ?? "").toLowerCase().split(/\s+/).filter(Boolean)
  if (!words.length) return list
  return list.filter(t => { const n = t.name.toLowerCase(); return words.every(w => n.includes(w)) })
}

let kept = null
/** The top 100, once a visit (a failed load is tried again next time). */
export function imgflipTop100(fetchImpl = fetch) {
  if (!kept) kept = fetchImpl(IMGFLIP_ENDPOINT, { credentials: "omit", referrerPolicy: "no-referrer" })
    .then(r => { if (!r.ok) throw new Error("Couldn't load meme templates. Check your connection and try again."); return r.json() })
    .then(decodeImgflip)
    .catch(e => { kept = null; throw e })
  return kept
}

/** A GIF from the GIF search as a meme template: the editor writes on the whole GIF, frame by frame. */
export const templateOfGif = g => ({ id: `gif:${g.id}`, name: g.title || "GIF", image: g.url, thumb: g.still || g.preview,
  aspect: g.aspect > 0.05 ? g.aspect : 1, boxes: 2, gif: true })
