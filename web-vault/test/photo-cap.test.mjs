// Feed photos over 1 MB wait for a tap (Logen ec8e012e; RESEARCH/NV_WEB_RUNTIME_WEIGHT_2026_12_10.md #1): the size is
// read before the body (Content-Length, or counted as it comes), the download stops, and a tile says the size.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { originalOf, resetSmallImages, smallImageNet, TooBig, PHOTO_CAP_BYTES } = await import("../src/components/small-image.js")
const { BigPhotoTile, photoSize } = await import("../src/components/BigPhotoTile.jsx")

/** A server: `files` url -> { bytes, length? (false = no Content-Length) }; records asks, aborts and bytes read. */
function server(files) {
  const log = { asked: [], aborted: [], read: 0 }
  smallImageNet.fetch = async (url, init) => {
    log.asked.push(url)
    const f = files[url]
    init?.signal?.addEventListener("abort", () => log.aborted.push(url))
    const chunk = 64 * 1024
    let sent = 0
    return {
      ok: true,
      headers: { get: k => k === "content-length" ? (f.length === false ? null : String(f.bytes)) : k === "content-type" ? "image/jpeg" : null },
      body: { getReader: () => ({
        read: async () => { if (sent >= f.bytes || init?.signal?.aborted) return { done: true }; const n = Math.min(chunk, f.bytes - sent); sent += n; log.read += n; return { done: false, value: new Uint8Array(n) } },
        cancel: async () => {},
      }) },
      blob: async () => { log.read += f.bytes; return new Blob([new Uint8Array(f.bytes)], { type: "image/jpeg" }) },
    }
  }
  return log
}

test("over the cap with a Content-Length: stopped before the body, the size kept, not asked again; a tap loads it", async () => {
  resetSmallImages()
  const url = "https://r2a.example/big.jpg"
  const log = server({ [url]: { bytes: 9_800_000 } })
  const err = await originalOf(url, { maxBytes: PHOTO_CAP_BYTES }).catch(e => e)
  assert.ok(err instanceof TooBig)
  assert.equal(err.size, 9_800_000)
  assert.deepEqual(log.aborted, [url], "the download is aborted")
  assert.equal(log.read, 0, "no body read")
  await assert.rejects(originalOf(url, { maxBytes: PHOTO_CAP_BYTES }), TooBig)
  assert.equal(log.asked.length, 1, "the size is remembered: no second ask")
  const blob = await originalOf(url) // the tap: no cap
  assert.equal(blob.size, 9_800_000)
  assert.equal(log.asked.length, 2)
})

test("no Content-Length: counted as it comes and stopped just past the cap (size unknown); a small one loads whole", async () => {
  resetSmallImages()
  const log = server({ "https://h.example/chunked.jpg": { bytes: 5_000_000, length: false }, "https://h.example/small.jpg": { bytes: 300_000, length: false } })
  const err = await originalOf("https://h.example/chunked.jpg", { maxBytes: PHOTO_CAP_BYTES }).catch(e => e)
  assert.ok(err instanceof TooBig)
  assert.equal(err.size, -1)
  assert.ok(log.read <= PHOTO_CAP_BYTES + 64 * 1024, `read ${log.read}`)
  const small = await originalOf("https://h.example/small.jpg", { maxBytes: PHOTO_CAP_BYTES })
  assert.equal(small.size, 300_000)
  assert.equal(small.type, "image/jpeg")
})

test("a photo under the cap with a length loads as before", async () => {
  resetSmallImages()
  server({ "https://h.example/ok.jpg": { bytes: 900_000 } })
  assert.equal((await originalOf("https://h.example/ok.jpg", { maxBytes: PHOTO_CAP_BYTES })).size, 900_000)
})

test("the tile: says the size, one tap loads, the photo's shape kept, an accessible name", () => {
  assert.equal(photoSize(9_800_000), "9.8 MB")
  assert.equal(photoSize(1_200_000), "1.2 MB")
  assert.equal(photoSize(23_400_000), "23 MB")
  assert.equal(photoSize(-1), "over 1 MB")
  let loaded = 0
  const t = BigPhotoTile({ size: 9_800_000, item: { width: 4000, height: 3000 }, onLoad: () => loaded++ })
  assert.equal(t.type, "button")
  assert.equal(t.props["aria-label"], "Load photo, 9.8 MB")
  assert.equal(t.props.style.aspectRatio, "4000 / 3000")
  t.props.onClick({ stopPropagation() {} })
  assert.equal(loaded, 1)
  const text = JSON.stringify(t.props.children)
  assert.match(text, /Photo · /)
  assert.match(text, /Tap to load/)
})

test("NoteMedia caps feed photos: the imeta size before any fetch, else the server's answer; the tap lifts it", () => {
  const nm = readFileSync(new URL("../src/components/NoteMedia.jsx", import.meta.url), "utf8")
  assert.match(nm, /said > PHOTO_CAP_BYTES\) return <BigPhotoTile/)
  assert.match(nm, /maxBytes: cap/)
  assert.match(nm, /cap=\{load \? 0 : PHOTO_CAP_BYTES\}/)
  // Avatars get no tile: they load the host's small copy (Avatar.jsx hostSmall), never capped.
  const av = readFileSync(new URL("../src/components/Avatar.jsx", import.meta.url), "utf8")
  assert.doesNotMatch(av, /maxBytes|BigPhoto/)
  assert.match(av, /hostSmall\(want\)/)
})
