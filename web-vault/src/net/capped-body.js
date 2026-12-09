// Reading a small JSON answer from someone else's server with a size cap. `res.json()` and `res.text()` buffer
// whatever the server sends, so a hostile host (an oEmbed provider, a lightning address, a group relay's NIP-11)
// could answer with a gigabyte. Here a declared length over the cap is refused unread and a streamed body is cut off
// the moment it passes it. Apple twin: Models/CappedBody.swift (#3234, 64 KB); net/zaps.js and groups-voice.js read
// their answers the same way.

/** The cap for small JSON answers: a NIP-11 document, an oEmbed card or an LNURL pay request is a few KB. */
export const SMALL_JSON_BYTES = 64 * 1024

/** The body as text, up to `max` bytes; null when it is (or says it is) longer. A response with no readable stream
 *  (tests' doubles) is read whole and then measured. */
export async function cappedText(res, max = SMALL_JSON_BYTES) {
  const declared = Number(res?.headers?.get?.("content-length"))
  if (Number.isFinite(declared) && declared > max) { try { await res.body?.cancel?.() } catch {} return null }
  const reader = res?.body?.getReader?.()
  if (!reader) {
    const t = typeof res?.text === "function" ? await res.text() : JSON.stringify(await res.json())
    return new TextEncoder().encode(t).byteLength > max ? null : t
  }
  const chunks = []
  let size = 0
  for (;;) {
    const { done, value } = await reader.read()
    if (done) break
    size += value?.byteLength ?? 0
    if (size > max) { try { await reader.cancel() } catch {} return null }
    if (value?.byteLength) chunks.push(value)
  }
  const all = new Uint8Array(size)
  let at = 0
  for (const c of chunks) { all.set(c, at); at += c.byteLength }
  return new TextDecoder().decode(all)
}

/** The body parsed as JSON, up to `max` bytes; null when it is too big or isn't JSON. Never throws. */
export async function cappedJson(res, max = SMALL_JSON_BYTES) {
  try {
    const t = await cappedText(res, max)
    return t == null ? null : JSON.parse(t)
  } catch { return null }
}
