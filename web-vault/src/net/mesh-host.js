// A link whose host is a FIPS mesh name (`….fips`). The web vault has no mesh (the browser FIPS node was removed
// 2026-12-18), and a plain <img>, <video>, link card or fetch of one would send the name, and the npub in it, to DNS.
// So such links are never loaded: they stay text.

/** Whether a link's host is a FIPS name (`….fips`, trailing dot too). */
export function meshHost(url) {
  try { return /\.fips\.?$/i.test(new URL(url).hostname) } catch { return false }
}
