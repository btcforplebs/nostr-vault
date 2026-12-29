// Whether an uploaded file is really there. nostr.media answered an upload with 200 and a full receipt, then had no
// file (2026-12-25), so the note went out with a dead link. After a server's 200 its link is asked for, the way a reader
// would: no sign-in, the same route as the upload. Same rule as iPhone/Mac and Android.
import { isHomeNetworkHost } from "./blossom-gallery.js"
import { abortError } from "./upload-progress.js"
import { withLimit } from "./time-limit.js"

/** One ask's limit, and the waits before asking again after a 404 or 410 (5 s in all). */
export const loadLimits = { ask: 5000, waits: [1000, 1500, 2500] }

/** The link with a throwaway query. Servers' caches keep a 404 (nostr.media 15 s, Primal 60 s, Azzamo 4 hours), so the
 *  bare link isn't asked for while the file may still be on its way: that would leave readers with the kept 404. */
export function pastCache(url, mark = `${Date.now().toString(36)}${Math.random().toString(36).slice(2, 8)}`) {
  const u = new URL(url)
  u.search += `${u.search ? "&" : ""}nvcheck=${mark}`
  return u.href
}

/** true only when the server keeps saying the file isn't there (404/410). It loads, or there is no telling (no answer,
 *  offline, 401/403, 5xx, an answer the browser won't let the page read): false, and the upload stands. A GET, stopped
 *  once its status is in. Never a HEAD: our own Vault answers one with 404 until a public note names the file
 *  (haven-go relay_blob_gate.go), and a browser can't read Primal's 404 to one (no CORS header on it). A home-network or
 *  .fips link isn't asked for: over the mesh a GET is 404 too until then (mesh_safety.go), and it goes in no post. */
export async function fileMissing(url, { fetch, signal, wait }) {
  const { hostname } = new URL(url)
  if (isHomeNetworkHost(hostname) || /\.fips\.?$/i.test(hostname)) return false
  const gone = async link => {
    try {
      const res = await withLimit(loadLimits.ask, s => fetch(link, { method: "GET", cache: "no-store", signal: s }), { signal })
      res?.body?.cancel?.().catch(() => {})
      return res?.status === 404 || res?.status === 410
    } catch {
      if (signal?.aborted) throw abortError()
      return false
    }
  }
  if (!(await gone(pastCache(url)))) return false
  for (const ms of loadLimits.waits) {
    await wait(ms)
    if (signal?.aborted) throw abortError()
    if (!(await gone(pastCache(url)))) return false
  }
  return gone(url) // as it will be in the note, for a server that turns down any query
}
