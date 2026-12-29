// A link whose host is a FIPS mesh name (`….fips`). The web vault has no mesh (the browser FIPS node was removed
// 2026-12-18), and a plain <img>, <video>, link card or fetch of one would send the name, and the npub in it, to DNS.
// So such links are never loaded: they stay text. The one exception is the page's own address: a box opened at its own
// .fips name serves its photos and music from there (box/box-media.js), and the browser has already looked it up.

// `.fips` ending the name, or cut off from it by what a sentence put there ("http://….fips),"): not `.fips.com`.
const NAME = /\.fips(?![\w-]|\.[\w-])/i

/** Whether a link's host is a FIPS name (`….fips`, on any port, trailing dot or punctuation too). */
export function meshHost(url) {
  try { return NAME.test(new URL(url).hostname) } catch {} // not a URL ("http://….fips:8080)."): read as text
  return NAME.test(/^https?:\/\/([^/?#\s]*)/i.exec(String(url ?? ""))?.[1] ?? "")
}

/** Whether loading a link would look up a FIPS name: any but the page's own address (same host and port). Every check
 *  before a picture, video, sound or file is loaded asks this one; a link shown as text asks meshHost. */
export function meshAway(url, loc = globalThis.location) {
  if (!meshHost(url)) return false
  try { return new URL(url).origin !== loc?.origin } catch { return true }
}
