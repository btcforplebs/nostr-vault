// The note being replied to or quoted folds to two lines above the composer; a click opens the whole note and the arrow
// at its top right folds it again, in Edit and in Preview (the Apple twin is #4547).
import test from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey } from "nostr-tools/pure"
import { account, nav } from "./support/composers.mjs"
import { draw } from "./support/screen.mjs"

const { ComposeScreen } = await import("../src/screens/ComposeScreen.jsx")
const { foldsNote, hidesMore } = await import("../src/screens/compose/ComposeTarget.jsx")
const cls = n => (n.attributes.class ?? n.className ?? "").split(" ")
const find = (c, name) => c.root.all(n => cls(n).includes(name))[0]
const strip = c => find(c, "compose-answered")
const arrow = c => find(c, "compose-answered-fold")

const LONG = "First paragraph of the note being answered.\n\nhttps://x.example/a.jpg\n\nSecond paragraph, only seen open."

async function composer(mode, content, kind = 1) {
  nav.start()
  const a = account()
  const parent = finalizeEvent({ kind, created_at: 1798740000, tags: [], content }, generateSecretKey())
  a.ctx.vault.feed.query = async f => (f.ids?.includes(parent.id) ? [parent] : [])
  globalThis.location.hash = `#/compose?${mode}=${parent.id}`
  return draw(ComposeScreen, { ctx: a.ctx })
}

test("what folds and when opening shows more", () => {
  assert.equal(foldsNote("reply", { kind: 30023 }), true, "a reply always gets the strip")
  assert.equal(foldsNote("quote", { kind: 1 }), true)
  assert.equal(foldsNote("quote", { kind: 30402 }), false, "a quoted listing keeps its card")
  assert.equal(hidesMore("just a short line"), false)
  assert.equal(hidesMore("look https://x.example/a.jpg"), true, "media only shows open")
  assert.equal(hidesMore("one\n\ntwo"), true, "paragraphs only show open")
})

test("a reply: folded, a click opens the whole note, the arrow folds it, in Edit and Preview", async () => {
  const c = await composer("reply", LONG)
  assert.ok(strip(c), "the strip is there")
  assert.ok(!cls(strip(c)).includes("open"), "folded at first")
  assert.doesNotMatch(c.text(), /x\.example/, "no media link while folded")
  assert.equal(arrow(c).attributes["aria-label"], "Show the whole post")
  await c.fire(strip(c), "click")
  assert.ok(cls(strip(c)).includes("open"), "a click on the strip opens it")
  assert.ok(find(c, "compose-answered-full"), "the whole note is drawn")
  assert.equal(arrow(c).attributes["aria-label"], "Fold the post")
  assert.equal(strip(c).on?.click, undefined, "a click inside the open note doesn't fold it")
  await c.press("Preview")
  assert.ok(cls(strip(c)).includes("open"), "still open in Preview")
  await c.fire(arrow(c), "click")
  assert.ok(!cls(strip(c)).includes("open"), "the arrow folds it")
  await c.press("Edit")
  await c.fire(arrow(c), "click")
  assert.ok(cls(strip(c)).includes("open"), "the arrow opens it too, in Edit")
  c.unmount()
})

test("a short one-line reply has nothing to open: no arrow", async () => {
  const c = await composer("reply", "short and sweet")
  assert.ok(strip(c))
  assert.equal(arrow(c), undefined)
  assert.ok(!cls(strip(c)).includes("can-open"))
  c.unmount()
})

test("a quoted plain note folds the same way, labelled Quoting", async () => {
  const c = await composer("quote", LONG)
  assert.ok(strip(c))
  assert.match(c.text(), /Quoting/)
  await c.fire(arrow(c), "click")
  assert.ok(cls(strip(c)).includes("open"))
  c.unmount()
})
