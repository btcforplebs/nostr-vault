// New diVine: nothing is cleared unless a relay took it, Cancel stops it, and a video that never opens is let go.
import test from "node:test"
import assert from "node:assert/strict"
import { account, mediaServer, nav } from "./support/composers.mjs"
import { draw, settle } from "./support/screen.mjs"

const { DivineCompose, readClip } = await import("../src/screens/compose/DivineCompose.jsx")
const make = document.createElement
const create = name => {
  const n = make(name)
  if (name === "video") (Object.assign(n, { duration: 3, videoWidth: 10, videoHeight: 10 }), setTimeout(() => { n.onloadedmetadata?.(); n.onseeked?.() }))
  if (name === "canvas") Object.assign(n, { getContext: () => ({ drawImage() {} }), toBlob: f => f(new Blob(["p"], { type: "image/jpeg" })) })
  return n
}
async function withVideo(a) {
  document.createElement = create
  const c = await draw(DivineCompose, { ctx: a.ctx })
  const input = c.root.all(n => n.localName === "input" && n.attributes.type === "file")[0]
  input.files = [new File(["v"], "a.mp4", { type: "video/mp4" })]
  await c.fire(input, "change"); await settle()
  document.createElement = make
  await c.type(c.root.all(n => n.localName === "textarea")[0], "my caption")
  return c
}

test("no relay took it: the video and its words stay, and it says so", async t => {
  nav.start(); mediaServer(t).take(true)
  const a = account({ relay: () => { throw new Error("blocked: test") } }), c = await withVideo(a)
  await c.press("Post"); await settle(8)
  assert.equal(a.published.length, 1)
  assert.match(c.text(), /Not sent to any relay\. Your diVine is still here: try again\./)
  assert.equal(c.root.all(n => n.localName === "textarea")[0].value, "my caption")
  c.unmount()
})

test("sent: the form is cleared", async t => {
  nav.start(); mediaServer(t).take(true)
  const a = account(), c = await withVideo(a)
  await c.press("Post"); await settle(8)
  assert.equal(a.stored.length, 1)
  assert.equal(c.root.all(n => n.localName === "textarea").length, 0)
  c.unmount()
})

test("Cancel stops the upload, and a signer that answers later posts nothing", async t => {
  nav.start()
  const server = mediaServer(t), a = account(), c = await withVideo(a)
  await c.press("Post"); await settle()
  await c.press("Cancel"); assert.match(c.text(), /Discard this diVine\?/)
  await c.press("Discard Changes")
  assert.equal(server.stopped, 1); assert.equal(nav.backs, 1)
  c.unmount()

  mediaServer(t).take(true)
  let sign
  const b = account({ gate: new Promise(r => { sign = r }) }), d = await withVideo(b)
  await d.press("Post"); await settle(8)
  assert.equal(b.asked().length, 1)
  await d.press("Cancel"); await d.press("Discard Changes"); d.unmount()
  sign(); await settle()
  assert.equal(b.stored.length + b.published.length, 0)
})

test("a video that never opens is given up on", async () => {
  await assert.rejects(readClip(new File(["v"], "odd.mp4"), { createElement: () => ({}) }, 20), /Couldn't read that video\./)
})
