// One composer with a Preview button (Logen, 2026-12-31): Preview swaps the editor for the note as the feed draws it,
// pressing it again (now Edit) goes back, and a reply keeps the note it answers above both.
import test from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey } from "nostr-tools/pure"
import { account, nav } from "./support/composers.mjs"
import { draw } from "./support/screen.mjs"

const { ComposeScreen } = await import("../src/screens/ComposeScreen.jsx")
const sheet = c => c.root.all(n => n.localName === "main")[0]
const has = (c, cls) => c.root.all(n => (n.attributes.class ?? n.className ?? "").split(" ").includes(cls)).length > 0

test("a new note: the editor alone, Preview draws the note in its place, Edit goes back", async () => {
  nav.start()
  const c = await draw(ComposeScreen, { ctx: account().ctx })
  assert.equal(c.root.all(n => n.attributes.role === "tablist").length, 0, "no Write / Preview tabs any more")
  assert.equal(has(c, "compose-preview"), false, "no live preview beside the editor")
  await c.type(c.first("textarea"), "hello from the preview")
  await c.press("Preview")
  assert.match(sheet(c).attributes.class ?? sheet(c).className, /view-preview/)
  assert.ok(has(c, "compose-preview-card"), "the note is drawn")
  assert.match(c.text(), /hello from the preview/)
  assert.ok(c.button("Post"), "Post still there in Preview")
  await c.press("Edit")
  assert.match(sheet(c).attributes.class ?? sheet(c).className, /view-write/)
  assert.equal(has(c, "compose-preview"), false)
  assert.equal(c.first("textarea").value, "hello from the preview", "the text is kept")
  c.unmount()
})

test("a reply shows the note it answers above the editor and above the preview", async () => {
  nav.start()
  const a = account()
  const parent = finalizeEvent({ kind: 1, created_at: 1798740000, tags: [], content: "the note being answered" }, generateSecretKey())
  a.ctx.vault.feed.query = async f => (f.ids?.includes(parent.id) ? [parent] : [])
  globalThis.location.hash = `#/compose?reply=${parent.id}`
  const c = await draw(ComposeScreen, { ctx: a.ctx })
  assert.ok(has(c, "compose-replying"), "shown while writing")
  await c.type(c.first("textarea"), "my answer")
  await c.press("Preview")
  assert.ok(has(c, "compose-replying"), "still shown in Preview")
  assert.match(c.text(), /the note being answered[\s\S]*my answer/, "the answered note comes first")
  c.unmount()
})
