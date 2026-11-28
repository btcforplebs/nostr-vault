// Compose's "pick from your Vault" (screens/compose/VaultMediaPicker.jsx, vault-attachment.js): what a picked file
// puts in the draft and the note, and the selection's cap. Pure: nothing is fetched or published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { attachmentOf, pickable, toggled } from "../src/screens/compose/vault-attachment.js"
import { addPhotos, updatePhoto, placeBody, EMPTY_DRAFT } from "../src/screens/compose/draft-model.js"
import { imetaTag } from "../src/net/upload.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { isVideo } = await import("../src/screens/compose/media-kind.js")

const sha = "a".repeat(64)
const photo = { sha256: sha, url: `https://blossom.example/${sha}.jpg`, type: "image/jpeg", size: 1234, dim: "4000x3000", kind: "photo", servers: [] }

test("a picked photo is a done attachment whose imeta carries link, type, hash, size and dim", () => {
  const p = attachmentOf(photo, 7)
  assert.equal(p.status, "done")
  assert.deepEqual(imetaTag(p), ["imeta", `url ${photo.url}`, "m image/jpeg", `x ${sha}`, "dim 4000x3000", "size 1234"])
})

test("a video the server listed with no type is still a video (type from its extension)", () => {
  const v = attachmentOf({ sha256: sha, url: "https://b.example/x.mov", type: "", size: 0, kind: "video" }, 1)
  assert.equal(v.mime, "video/quicktime")
  assert.ok(isVideo(v))
  assert.ok(!("size" in v) && !("width" in v))
})

test("picked into text: goes in at the cursor as its link; into an empty box: at the end on post", () => {
  const p = attachmentOf(photo, 3)
  let d = addPhotos({ ...EMPTY_DRAFT, text: "hello world" }, [{ ...p, url: undefined }], 5, 5)
  d = updatePhoto(d, p.id, p)
  assert.equal(d.text, `hello\n${photo.url}\nworld`)
  assert.equal(placeBody(d.text, d.photos), `hello\n${photo.url}\nworld`)
  let e = addPhotos(EMPTY_DRAFT, [{ ...p, url: undefined }])
  e = updatePhoto(e, p.id, p)
  assert.equal(placeBody(e.text, e.photos), photo.url)
})

test("only photos, GIFs and videos are offered", () => {
  assert.deepEqual(["photo", "gif", "video", "audio", "other"].map(kind => pickable({ kind })), [true, true, true, false, false])
})

test("selection toggles in tap order and never passes the note's room", () => {
  let s = toggled([], "a", 2); s = toggled(s, "b", 2); assert.deepEqual(s, ["a", "b"])
  assert.deepEqual(toggled(s, "c", 2), ["a", "b"])
  assert.deepEqual(toggled(s, "a", 2), ["b"])
  assert.deepEqual(toggled([], "a", 0), [])
})

test("the picker and its lazy entry load (exports present)", async () => {
  const m = await import("../src/screens/compose/VaultMediaPicker.jsx")
  assert.equal(typeof m.VaultMediaPicker, "function")
})
