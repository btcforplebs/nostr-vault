// A link whose host is a FIPS mesh name (`….fips`). The web vault has no mesh (the browser FIPS node was removed
// 2026-12-18), and a plain <img>, <video>, link card or fetch of one would send the name, and the npub in it, to DNS.
// So such links are never loaded: they stay text.

// `.fips` ending the name, or cut off from it by what a sentence put there ("http://….fips),"): not `.fips.com`.
const NAME = /\.fips(?![\w-]|\.[\w-])/i

/** Whether a link's host is a FIPS name (`….fips`, on any port, trailing dot or punctuation too). */
export function meshHost(url) {
  try { return NAME.test(new URL(url).hostname) } catch {} // not a URL ("http://….fips:8080)."): read as text
  return NAME.test(/^https?:\/\/([^/?#\s]*)/i.exec(String(url ?? ""))?.[1] ?? "")
}
