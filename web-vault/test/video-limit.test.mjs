// A post and a diVine refuse a video over 100 MB before reading it, as the Vault and group chats do: a browser reads a
// file whole into memory, so a huge one takes the tab down.
import test from "node:test"
import assert from "node:assert/strict"
import { account, mediaServer, nav, picture } from "./support/composers.mjs"
import { Node, draw, settle } from "./support/screen.mjs"
const { ComposeScreen } = await import("../src/screens/ComposeScreen.jsx")
const { DivineCompose } = await import("../src/screens/compose/DivineCompose.jsx")

Object.assign(Node.prototype, { load() {}, pause() {}, play: async () => {} }) // a <video> in the small document

const LIMIT = 100_000_000, WHY = /That video is too big to post \(at most 100 MB\)\. Try a shorter clip\./
/** A file that says it is `size` bytes and fails the test if anything reads it. */
const sized = (size, name, type) => {
  const f = new File(["v"], name, { type })
  Object.defineProperty(f, "size", { value: size })
  f.arrayBuffer = async () => { f.read = true; return new ArrayBuffer(1) }
  return f
}
const drop = (c, ...files) => c.fire(c.root.all(n => n.on.drop)[0], "drop", { dataTransfer: { files } })
const chooser = c => c.root.all(n => n.localName === "input" && n.attributes.type === "file").at(-1)

test("a note refuses a video over 100 MB, unread, and still takes what was picked with it", async t => {
  nav.start()
  const server = mediaServer(t), c = await draw(ComposeScreen, { ctx: account().ctx }), big = sized(LIMIT + 1, "long.mp4", "video/mp4")
  await drop(c, big, picture()); await settle(8)
  assert.match(c.text(), WHY)
  assert.ok(!big.read)
  assert.equal(server.puts, 1, "only the picture goes up")
  assert.match(c.text(), /1 of 4/)
  c.unmount()
})

test("a video of exactly 100 MB is taken", async t => {
  nav.start(); mediaServer(t)
  const c = await draw(ComposeScreen, { ctx: account().ctx })
  await drop(c, sized(LIMIT, "fits.mp4", "video/mp4"))
  assert.doesNotMatch(c.text(), WHY); assert.match(c.text(), /1 of 4/)
  c.unmount()
})

test("a diVine refuses a video over 100 MB before opening it", async () => {
  nav.start()
  const made = document.createElement, tags = []
  const c = await draw(DivineCompose, { ctx: account().ctx }), input = chooser(c)
  document.createElement = name => { tags.push(name); return made(name) }
  try {
    input.files = [sized(LIMIT + 1, "long.mp4", "video/mp4")]
    await c.fire(input, "change")
  } finally { document.createElement = made }
  assert.match(c.text(), WHY)
  assert.equal(tags.includes("video"), false)
  assert.equal(c.button("Post").disabled, true)
  c.unmount()
})
