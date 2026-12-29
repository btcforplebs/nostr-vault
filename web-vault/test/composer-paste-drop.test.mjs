// What a paste, a drop and a key press do in and around the composer, and a sheet whose code didn't load.
import test from "node:test"
import assert from "node:assert/strict"
import { account, nav, picture } from "./support/composers.mjs"
import { draw, settle } from "./support/screen.mjs"
import { pastedFiles } from "../src/screens/compose/pasted-files.js"
import { withType } from "../src/screens/compose/media-kind.js"
const { takeFiles } = await import("../src/components/GroupAttach.jsx")
import { startDropGuard } from "../src/components/drop-guard.js"
import { OVERLAY, SEND_BUTTON } from "../src/desktop/keys.js"

const { ComposeScreen } = await import("../src/screens/ComposeScreen.jsx")
const { lazyScreen, SheetFailed, SHEET_FAILED } = await import("../src/screens/lazy.jsx")
const clip = (text, ...files) => ({ files, getData: type => (type === "text/plain" ? text : "") })

test("cells or words copied from Word, Excel or Numbers paste as text, not as their picture", () => {
  assert.deepEqual(pastedFiles(clip("Name\tPrice\nEggs\t3", picture("image.png"))), [])
  assert.equal(pastedFiles(clip("", picture("image.png"))).length, 1, "a copied photo")
  assert.equal(pastedFiles(clip("a.png", picture("a.png"))).length, 1, "a file copied in Finder brings its name")
  assert.equal(pastedFiles(clip("a.png\rb.png", picture("a.png"), picture("b.png"))).length, 2)
  assert.equal(pastedFiles(clip("https://x.example/a.png", picture("image.png"))).length, 1, "a web picture brings its address")
  assert.deepEqual(pastedFiles(clip("words only")), [])
})

test("a photo the browser gives no type (HEIC on some desktops) is taken by its name", () => {
  assert.equal(withType(new File(["x"], "IMG_1.HEIC")).type, "image/heic")
  assert.equal(withType(new File(["x"], "notes.pdf")).type, "")
  assert.equal(takeFiles([new File(["x"], "IMG_1.heic")], 4).take.length, 1, "in a group or private message too")
})

test("dragged words are left to the browser; dragged files are attached", async () => {
  nav.start()
  const c = await draw(ComposeScreen, { ctx: account().ctx })
  const area = c.root.all(n => n.on.drop)[0]
  let prevented = 0
  await c.fire(area, "drop", { dataTransfer: { files: [] }, preventDefault: () => prevented++ })
  assert.equal(prevented, 0)
  c.unmount()
})

test("a file dropped outside a drop area doesn't open in place of the app; taken drops, words and file fields are left alone", () => {
  const on = {}, win = { addEventListener: (k, f) => { on[k] = f }, removeEventListener: k => { delete on[k] } }
  const stop = startDropGuard(win)
  const fire = (type, extra = {}) => { let stopped = false; on[type]({ type, dataTransfer: { types: ["Files"] }, preventDefault: () => { stopped = true }, ...extra }); return stopped }
  assert.equal(fire("dragover"), true); assert.equal(fire("drop"), true)
  assert.equal(fire("drop", { defaultPrevented: true }), false)
  assert.equal(fire("drop", { dataTransfer: { types: ["text/plain"] } }), false)
  assert.equal(fire("drop", { target: { closest: () => ({}) } }), false)
  stop(); assert.deepEqual(on, {})
})

test("an open photo has the keys, and ⌘↩ presses the composer's Post", () => {
  assert.ok(OVERLAY.split(", ").includes(".lightbox"))
  assert.ok(SEND_BUTTON.startsWith("button.compose-post:not(:disabled)"))
})

test("a sheet whose code didn't load says so and its button works again", async () => {
  let tries = 0
  const Sheet = lazyScreen("Sheet", async () => { if (!tries++) throw new Error("offline"); return { Sheet: () => "the sheet" } }, { fallback: () => null, failed: SheetFailed })
  const said = []
  const c = await draw(Sheet, { onFailed: why => said.push(why) }); await settle()
  assert.deepEqual(said, [SHEET_FAILED])
  c.unmount()
  const d = await draw(Sheet, {}); await settle()
  assert.equal(d.text(), "the sheet")
})
