// Settings › Blocked as drawn and tapped: Public and Private are one closed row each, with nobody drawn and no picture
// loaded until it is opened (Logen 2026-12-30). Throwaway keys, no network.
import test from "node:test"
import assert from "node:assert/strict"
import { h, render } from "preact"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { asked, load, Node } from "./message-dom.mjs"

const { SettingsScreen } = await load("/src/screens/SettingsScreen.jsx")
const { loadBlocks, resetBlocks, showBlockList } = await load("/src/net/blocks.js")
const { putProfile } = await load("/src/net/profiles.js")

const sk = generateSecretKey(), me = getPublicKey(sk)
const [ann, bob, cat, dan] = ["Ann", "Bob", "Cat", "Dan"].map(name => {
  const k = generateSecretKey()
  putProfile(finalizeEvent({ kind: 0, created_at: 100, tags: [], content: JSON.stringify({ name, picture: `https://pics.example/${name}.png` }) }, k))
  return getPublicKey(k)
})
let at = 100
const list = (pub, content = "") => finalizeEvent({ kind: 10000, created_at: at++, tags: pub.map(p => ["p", p]), content }, sk)
const sealed = people => JSON.stringify(people.map(p => ["p", p])) // the pretend signer below "opens" it as it is
const crypto = { nip44Decrypt: async (_, c) => c, nip04Decrypt: async (_, c) => c }
const wait = (ms = 60) => new Promise(r => setTimeout(r, ms))

async function page(ev, opener = { decrypt: async c => c }) {
  resetBlocks()
  const none = { query: async () => [], event: async () => ({ ok: true }) }
  const ctx = { session: { pubkey: me, method: "nip07" }, signer: { crypto }, account: { relays: { read: [], write: [] }, follows: [] },
    vault: { outbox: { ...none, query: async f => (ev && f.kinds.includes(10000) ? [ev] : []) }, inbox: none, feed: none, lists: none } }
  await loadBlocks(ctx, [], { opener })
  const root = new Node(1, "main")
  const draw = async () => { render(h(SettingsScreen, { ctx, page: "blocked" }), root); await wait() }
  await draw()
  const folds = () => root.cls("blocked-fold").map(n => n.all(b => b.localName === "button")[0])
  return { ctx, root, folds, draw, leave: () => render(null, root), rows: () => root.cls("blocked-row") }
}
const pictures = () => asked.filter(a => a.includes("pics.example"))

test("both lists start closed: a count each, nobody drawn, no picture loaded; the notes stay", async () => {
  const p = await page(list([ann, bob], sealed([cat])))
  assert.deepEqual(p.folds().map(b => b.text), ["Public · 2", "Private · 1"])
  assert.deepEqual(p.folds().map(b => b.attributes["aria-expanded"]), ["false", "false"])
  assert.equal(p.rows().length, 0)
  assert.doesNotMatch(p.root.text, /Ann|Bob|Cat/)
  assert.deepEqual(pictures(), [])
  assert.match(p.root.text, /Anyone can see these in your block list\./)
  assert.match(p.root.text, /Only you can see these\./)
  p.leave()
})

test("a tap opens one list and says so, another closes it, and coming back finds it closed", async () => {
  const p = await page(list([ann, bob], sealed([cat])))
  p.folds()[0].on.click(); await wait()
  assert.deepEqual(p.folds().map(b => b.attributes["aria-expanded"]), ["true", "false"])
  assert.equal(p.root.all(n => (n.attributes?.id ?? n.id) === p.folds()[0].attributes["aria-controls"]).length, 1, "the button names the list it opened")
  assert.equal(p.rows().length, 2)
  assert.match(p.root.text, /Ann[\s\S]*Bob/); assert.doesNotMatch(p.root.text, /Cat/)
  p.folds()[0].on.click(); await wait()
  assert.equal(p.rows().length, 0)
  p.folds()[1].on.click(); await wait()
  assert.equal(p.rows().length, 1)
  p.leave(); await p.draw()
  assert.deepEqual(p.folds().map(b => b.attributes["aria-expanded"]), ["false", "false"])
  assert.equal(p.rows().length, 0)
  p.leave()
})

test("blocking someone raises the count and leaves the list closed, the first block too", async () => {
  const p = await page(list([ann]))
  await showBlockList(p.ctx, list([ann, dan])); await wait()
  assert.deepEqual(p.folds().map(b => [b.text, b.attributes["aria-expanded"]]), [["Public · 2", "false"]])
  await showBlockList(p.ctx, list([])); await wait()
  assert.match(p.root.text, /No public blocks\./)
  await showBlockList(p.ctx, list([bob])); await wait()
  assert.deepEqual(p.folds().map(b => [b.text, b.attributes["aria-expanded"]]), [["Public · 1", "false"]])
  assert.equal(p.rows().length, 0)
  p.leave()
})

test("an empty list says so, and private blocks that can't be opened say why, with nothing to tap", async () => {
  const p = await page(null)
  assert.equal(p.folds().length, 0)
  assert.match(p.root.text, /No public blocks\.[\s\S]*No private blocks\./)
  p.leave()
  const q = await page(list([ann], "locked"), { reason: "your signer is locked" })
  assert.deepEqual(q.folds().map(b => b.text), ["Public · 1"])
  assert.match(q.root.text, /Private blocks aren't shown: /)
  q.leave()
})
