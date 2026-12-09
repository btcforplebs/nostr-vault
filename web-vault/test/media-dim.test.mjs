// media-dim.js: the `dim` the group kind 9 imeta and the DM kind 15 carry (Apple MediaDim.swift, #3380).
import test from "node:test"
import assert from "node:assert/strict"
import { dimText, mediaSize, videoSize } from "../src/net/media-dim.js"

test("dimText writes WxH only for a real size", () => {
  assert.equal(dimText({ width: 1080, height: 1920 }), "1080x1920")
  assert.equal(dimText({ width: 1079.6, height: 1920.2 }), "1080x1920")
  for (const s of [null, undefined, {}, { width: 0, height: 10 }, { width: 10 }]) assert.equal(dimText(s), undefined)
})

test("mediaSize: nothing for a file that's neither photo nor video, and null where it can't be read (no DOM here)", async () => {
  assert.equal(await mediaSize({ type: "application/pdf" }), null)
  assert.equal(await mediaSize({ type: "video/mp4" }), null)
  assert.equal(await videoSize({ type: "video/mp4" }), null)
})

test("videoSize reads videoWidth/videoHeight (the turned size) from a metadata-only <video>, and frees the blob URL", async () => {
  const made = [], revoked = []
  const el = { removeAttribute() {}, load() {} }
  globalThis.document = { createElement: tag => { assert.equal(tag, "video"); return el } }
  const { createObjectURL, revokeObjectURL } = URL
  URL.createObjectURL = f => { made.push(f); return "blob:x" }
  URL.revokeObjectURL = u => revoked.push(u)
  try {
    const p = videoSize({ type: "video/mp4" })
    assert.equal(el.preload, "metadata"); assert.equal(el.src, "blob:x")
    Object.assign(el, { videoWidth: 1080, videoHeight: 1920 }); el.onloadedmetadata()
    assert.deepEqual(await p, { width: 1080, height: 1920 })
    assert.deepEqual(revoked, ["blob:x"])
    const bad = videoSize({ type: "video/mp4" }); el.onerror()
    assert.equal(await bad, null)
    assert.equal(await videoSize({ type: "video/mp4" }, { ms: 5 }), null, "a file that never loads gives up")
  } finally {
    delete globalThis.document; URL.createObjectURL = createObjectURL; URL.revokeObjectURL = revokeObjectURL
  }
})
