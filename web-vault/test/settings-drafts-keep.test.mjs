// Settings and lists that lost something or stayed quiet: the
// real screens and dialogs, throwaway keys, no relay or media server reached.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { guardLeave } from "../src/net/leave-guard.js"
import { loadBookmarks, bookmarksState } from "../src/net/bookmarks.js"
const { currentToasts } = await import("../src/components/Toast.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk), them = getPublicKey(generateSecretKey())
pool.querySync = async () => []
const vault = (events = []) => { const r = { query: async f => events.filter(e => f.kinds?.includes(e.kind)), event: async () => ({ ok: true }) }; return { outbox: r, feed: r } }
const ctxWith = (events, signer = {}) => ({ session: { pubkey: me, method: "nip07" }, vault: vault(events), account: { loaded: true, follows: [], relays: { read: [], write: [], listed: ["wss://r.example"] } },
  signer: { method: "nip07", crypto: null, signEvent: async t => finalizeEvent(t, sk), ...signer } })
const signed = (kind, tags, content = "", created_at = 1_700_000_000) => finalizeEvent({ kind, tags, content, created_at }, sk)

test("Edit Profile with no copy here says it's loading, never shows an empty profile", async () => {
  const { EditProfile } = await import("../src/screens/EditProfile.jsx")
  const ctx = ctxWith([]), mine = signed(0, [], JSON.stringify({ name: "sam", about: "hi" }))
  let asks = 0, answer
  const late = new Promise(r => { answer = r })
  ctx.vault.outbox.query = async () => (asks++ ? late : []) // nothing kept here; the look at the relays takes a while
  const c = await draw(EditProfile, { ctx, onClose() {} })
  assert.ok(!c.first("textarea"), "no empty form"); assert.match(c.text(), /Loading your profile/)
  answer([mine]); await settle(8)
  assert.equal(c.first("textarea")?.value, "hi")
  c.unmount()
})

test("Edit Profile asks before throwing changes away, on Cancel", async () => {
  const { EditProfile } = await import("../src/screens/EditProfile.jsx")
  let closed = 0
  const c = await draw(EditProfile, { ctx: ctxWith([signed(0, [], JSON.stringify({ name: "sam", about: "hi" }))]), onClose: () => closed++ })
  await c.type(c.first("textarea"), "hi, I moved")
  await c.press("Cancel")
  assert.equal(closed, 0); assert.match(c.text(), /Discard your profile changes\?/)
  await c.press("Keep Editing")
  assert.equal(c.first("textarea").value, "hi, I moved")
  await c.press("Cancel"); await c.press("Discard Changes")
  assert.equal(closed, 1)
  c.unmount()
})

test("the leave guard: pages the form spans don't ask, others do", () => {
  const win = new EventTarget(), asked = []
  win.location = { href: "x/#/settings/relays" }; win.setTimeout = setTimeout
  win.history = { state: { nvDepth: 1 }, go() {}, replaceState() {} }
  const g = guardLeave(win, { isDirty: () => true, stays: to => /#\/settings\/relays(\/|$)/.test(to), ask: to => asked.push(to) })
  const go = to => { win.location.href = to; win.dispatchEvent(new Event("hashchange")) }
  go("x/#/settings/relays/advanced"); assert.deepEqual(asked, [])
  go("x/#/feed"); assert.deepEqual(asked, ["x/#/feed"])
  g.stop()
})

test("Relays: a newer copy arriving goes under the changes made on screen", async () => {
  const { rebased } = await import("../src/screens/settings/relays-draft.js")
  const row = (url, read = true, write = true) => ({ url, read, write })
  const was = [row("wss://a.example"), row("wss://b.example"), row("wss://c.example")]
  const draft = [row("wss://a.example", true, false), row("wss://c.example"), row("wss://mine.example")] // a changed, b gone, mine added
  const now = [row("wss://a.example"), row("wss://b.example"), row("wss://new.example")] // elsewhere: c gone, new added
  assert.deepEqual(rebased(draft, was, now), [row("wss://a.example", true, false), row("wss://new.example"), row("wss://mine.example")])
  assert.deepEqual(rebased([], [], now), now, "the first copy is taken as it is")
  assert.deepEqual(rebased(["wss://a.example", "wss://x.example"], ["wss://a.example"], ["wss://a.example", "wss://b.example"]), ["wss://a.example", "wss://b.example", "wss://x.example"])
})

test("Relays: Check again keeps an edit made on an unchecked list", async () => {
  const { RelaysPage } = await import("../src/screens/RelaysPage.jsx")
  globalThis.location.hash = "#/settings/relays"
  const c = await draw(RelaysPage, { ctx: ctxWith([signed(10002, [["r", "wss://a.example"], ["r", "wss://b.example"]]), signed(10050, [["relay", "wss://a.example"]])]) })
  await settle(8)
  const saveBar = () => c.button(/^Save \(/)
  assert.ok(!saveBar())
  await c.press(/^Remove$|^Remove from/)
  assert.ok(saveBar(), c.text().slice(0, 600))
  const label = saveBar().textContent
  const again = c.button("Check again")
  assert.ok(again, "offers Check again")
  await c.fire(again, "click"); await settle(8)
  assert.equal(saveBar()?.textContent, label, "the change is still there")
  c.unmount()
})

test("a block that fails after its dialog was tapped away is said in a pill", async () => {
  const { BlockDialog } = await import("../src/components/Moderation.jsx")
  let fail
  const wait = new Promise((_, no) => { fail = no })
  const ctx = ctxWith([], {}); ctx.vault.outbox.query = () => wait; ctx.vault.feed.query = () => wait
  const c = await draw(BlockDialog, { ctx, pubkey: them, name: "Sam", onClose() {} })
  c.press("Block"); await settle(1)
  c.unmount(); fail(new Error("the relays didn't answer"))
  for (let i = 0; i < 60 && !currentToasts().length; i++) await settle(1)
  assert.ok(currentToasts().some(t => /^Sam wasn't blocked: /.test(t.message)), JSON.stringify(currentToasts()))
})

test("Bookmarks read offline are read again the next time, and the page says why it's empty", async () => {
  const ctx = ctxWith([]), list = signed(10003, [["e", "4".repeat(64)]])
  await loadBookmarks(ctx, { latest: async () => ({ event: undefined, checked: false }) })
  assert.equal(bookmarksState().event, null)
  await loadBookmarks(ctx, { latest: async () => ({ event: list, checked: true }) })
  assert.equal(bookmarksState().event?.id, list.id)
  let asked = 0
  await loadBookmarks(ctx, { latest: async () => { asked++; return { event: list, checked: true } } })
  assert.equal(asked, 0, "a checked list is kept")
})

test("the Bookmarks page doesn't call an unread list empty", async () => {
  const { BookmarksScreen } = await import("../src/screens/BookmarksScreen.jsx")
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { onLine: false } })
  const sk2 = generateSecretKey(), ctx = { ...ctxWith([]), session: { pubkey: getPublicKey(sk2), method: "nip07" } }
  const c = await draw(BookmarksScreen, { ctx })
  assert.doesNotMatch(c.text(), /No bookmarks yet/); assert.match(c.text(), /couldn't be asked/)
  c.unmount()
})

test("a file uploaded from Vault after leaving the page is in the list on coming back", async () => {
  const { addUploaded, keepMedia, keptMedia } = await import("../src/screens/BlossomGallery.jsx")
  const old = { sha256: "a", servers: [] }, neu = { sha256: "b", servers: [] }
  keepMedia(me, { servers: ["https://media.example"], found: { blobs: [old], status: {}, done: true }, at: Date.now() })
  addUploaded(me, [neu])
  assert.deepEqual(keptMedia(me).found.blobs.map(b => b.sha256), ["b", "a"])
  addUploaded(me, [neu])
  assert.equal(keptMedia(me).found.blobs.length, 2, "never twice")
})

test("an upload that fails after leaving Vault says so in a pill", async () => {
  const { BlossomUpload } = await import("../src/screens/BlossomUpload.jsx")
  const c = await draw(BlossomUpload, { ctx: ctxWith([]), servers: ["https://media.example"], onAdded() {} })
  let fail
  globalThis.fetch = () => new Promise((_, no) => { fail = () => no(new Error("connection lost")) })
  const input = c.root.all(n => n.localName === "input")[0]
  c.fire(input, "change", { currentTarget: { files: [new File([Buffer.from("R0lGODlhAQABAIAAAAAAAP///yH5BAEAAAAALAAAAAABAAEAAAIBRAA7", "base64")], "cat.gif", { type: "image/gif" })] } })
  for (let i = 0; i < 40 && !fail; i++) await settle(1)
  c.unmount()
  const end = setInterval(() => fail(), 50)
  for (let i = 0; i < 100 && !currentToasts().some(t => t.key === "vault-upload"); i++) await settle(1)
  clearInterval(end)
  assert.match(currentToasts().find(t => t.key === "vault-upload")?.message ?? "", /cat\.gif/)
})
