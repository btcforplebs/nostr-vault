// Copy on a page with no navigator.clipboard (a box opened over plain http on the LAN): copyText falls back to
// execCommand("copy"), and says so when nothing could copy.
import test from "node:test"
import assert from "node:assert/strict"
import { copyText } from "../src/net/copy-text.js"

/** A page whose execCommand fires "copy" when `allowed`. */
function page({ allowed = true } = {}) {
  const did = { clipboard: null, selected: null, listeners: new Set() }
  const doc = {
    addEventListener: (_k, f) => did.listeners.add(f),
    removeEventListener: (_k, f) => did.listeners.delete(f),
    execCommand: () => {
      if (allowed) for (const f of did.listeners) f({ clipboardData: { setData: (_t, v) => { did.clipboard = v } }, preventDefault() {} })
      return allowed
    },
  }
  const sel = () => ({ selectAllChildren: el => { did.selected = el }, removeAllRanges: () => { did.selected = null } })
  return { did, doc, sel }
}
const KEY = "ncryptsec1test", box = { name: "the key's element" }

test("the browser's clipboard, where there is one", async () => {
  const { did, doc, sel } = page()
  let got
  assert.equal(await copyText(KEY, box, { clip: { writeText: async t => { got = t } }, doc, sel }), true)
  assert.equal(got, KEY)
  assert.equal(did.clipboard, null)
})

test("with none, or one that refuses, the page's own copy", async () => {
  for (const clip of [undefined, { writeText: async () => { throw new Error("NotAllowedError") } }]) {
    const { did, doc, sel } = page()
    assert.equal(await copyText(KEY, box, { clip: clip ?? null, doc, sel }), true)
    assert.equal(did.clipboard, KEY)
    assert.equal(did.selected, null)
    assert.equal(did.listeners.size, 0)
  }
})

test("nothing can copy: false, and the text is left selected", async () => {
  const { did, doc, sel } = page({ allowed: false })
  assert.equal(await copyText(KEY, box, { clip: null, doc, sel }), false)
  assert.equal(did.selected, box)
  assert.equal(did.listeners.size, 0)
})
