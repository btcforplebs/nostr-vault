// Settings › Recover a List › Follows, the one page for old follow lists: every copy already saved in this browser is
// listed and can be restored whole; opening it still saves the newest list; a restore is signed by the account whose
// page is open, saves the list it replaces first, says when that one is newer, and stops when a newer one turns up;
// Re-follow shows in the app (ctx.reloadAccount). Every relay is a fake WebSocket in this file: nothing leaves it.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { h, render } from "preact"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})

class Node {
  constructor(nodeType, localName) { Object.assign(this, { nodeType, localName, childNodes: [], parentNode: null, style: {}, attributes: {}, on: {} }) }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(type, fn) { this.on[type.toLowerCase()] = { type, fn } }
  removeEventListener(type) { delete this.on[type.toLowerCase()] }
  get textContent() { return this.nodeType === 3 ? this.data : this.childNodes.map(c => c.textContent).join("") }
  all(pred) { return [...(pred(this) ? [this] : []), ...this.childNodes.flatMap(c => c.all?.(pred) ?? [])] }
}
globalThis.document = {
  body: new Node(1, "body"), addEventListener() {}, removeEventListener() {},
  createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n), createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }),
}
globalThis.location = { hash: "#/settings/following-backup", hostname: "nostrvault.app" }

// An in-memory IndexedDB: what snapshotStore asks of it.
const dbs = new Map()
globalThis.indexedDB = {
  open: name => {
    const req = {}
    setTimeout(() => {
      const data = dbs.get(name) ?? new Map(); dbs.set(name, data)
      req.result = { close() {}, transaction: () => {
        const tx = { objectStore: () => ({
          getAll: () => ({ result: [...data.values()] }), get: k => ({ result: data.get(k) }),
          put: v => { data.set(v.id, structuredClone(v)); return {} }, delete: k => { data.delete(k); return {} },
        }) }
        setTimeout(() => tx.oncomplete?.())
        return tx
      } }
      req.onsuccess?.()
    })
    return req
  },
}

// Every relay: answers a REQ from `net.events`, takes any EVENT into it.
const net = { events: [], published: [], down: new Set() }
class FakeSocket {
  static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  readyState = 0
  constructor(url) { this.url = url; setTimeout(() => {
    if (net.down.has(new URL(url).hostname)) { this.readyState = 3; this.onerror?.({}); this.onclose?.({}); return }
    this.readyState = 1; this.onopen?.()
  }) }
  reply(m) { setTimeout(() => this.readyState === 1 && this.onmessage?.({ data: JSON.stringify(m) })) }
  send(raw) {
    const [type, a, ...filters] = JSON.parse(raw)
    if (type === "REQ") {
      for (const ev of net.events) if (filters.some(f => (!f.kinds || f.kinds.includes(ev.kind)) && (!f.authors || f.authors.includes(ev.pubkey)) && (!f.ids || f.ids.includes(ev.id)))) this.reply(["EVENT", a, ev])
      this.reply(["EOSE", a])
    }
    if (type === "EVENT") { net.published.push({ url: this.url, ev: a }); if (!net.events.some(e => e.id === a.id)) net.events.push(a); this.reply(["OK", a.id, true, ""]) }
  }
  close() { this.readyState = 3; this.onclose?.({}) }
}
globalThis.WebSocket = FakeSocket
const { RecoverListPage, kindFromHash } = await import("../src/screens/RecoverListPage.jsx")
const { SettingsScreen } = await import("../src/screens/SettingsScreen.jsx")
const { backupDbName } = await import("../src/net/follow-backup.js")
const { listOverview } = await import("../src/net/list-versions.js")
const { pool } = await import("../src/net/pool.js")
test.after(() => { pool.destroy?.() })

const now = () => Math.floor(Date.now() / 1000)
const P = n => n.toString(16).padStart(64, "0")
const listBy = sk => (pks, created_at) => finalizeEvent({ kind: 3, created_at, content: "", tags: pks.map(p => ["p", P(p)]) }, sk)
const until = async (what, ok) => { for (let i = 0; i < 200; i++) { if (ok()) return; await new Promise(r => setTimeout(r, 25)) } assert.fail(`waited for ${what}`) }

/** The page open for `sk`'s account, with `saved` already in this browser and `current` on every relay. */
async function open({ sk = generateSecretKey(), saved = [], current, readOnly = false, dead = [], Page = RecoverListPage, props = {} }) {
  const me = getPublicKey(sk), signed = [], stored = [current].filter(Boolean)
  let reloads = 0
  net.events = [current].filter(Boolean); net.published = []; net.down = new Set(dead)
  dbs.set(backupDbName(me), new Map(saved.map(s => [s.id, { ...s, savedAt: 1 }])))
  const own = ["wss://one.example", "wss://two.example", ...dead.map(h => `wss://${h}`)]
  const ctx = {
    session: { pubkey: me, method: "nip07" }, signer: { readOnly, signEvent: async t => { const e = finalizeEvent(t, sk); signed.push(e); return e } },
    account: { relays: { read: own, write: own, listed: own }, contacts: current },
    vault: { outbox: { query: async f => stored.filter(e => f.kinds.includes(e.kind)), event: async e => { stored.push(e); return { ok: true, message: "" } } }, feed: { query: async () => [], event: async () => ({ ok: true }) } },
    reloadAccount: async () => { reloads++ },
  }
  const root = new Node(1, "div")
  render(h(Page, { ctx, ...props }), root)
  const buttons = text => root.all(n => n.localName === "button" && n.textContent === text)
  const press = async text => {
    await until(`"${text}"`, () => buttons(text)[0] && !buttons(text)[0].disabled && buttons(text)[0].attributes.disabled === undefined)
    const b = buttons(text)[0], { type, fn } = b.on.click; fn.call(b, { type, target: b, currentTarget: b, preventDefault() {}, stopPropagation() {} })
  }
  await until("the versions", () => /Merge old versions/.test(root.textContent))
  return { me, ctx, root, signed, press, buttons, text: () => root.textContent, reloads: () => reloads, kept: () => [...dbs.get(backupDbName(me)).values()], unmount: () => render(null, root) }
}
const row = (p, ev) => p.root.all(n => n.localName === "label" && n.textContent.includes(new Date(ev.created_at * 1000).toLocaleString(undefined, { year: "numeric", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" })))[0]

// What a follow saved here carries (client-tag.js CLIENT_NAME). Written out: importing client-tag.js at the top loads
// its modules before the fake page below is set up, and every page test here then timed out.
const CLIENT_NAME = "Nostr Vault on Web"

test("every copy saved before this page existed is listed with Restore, one dated ahead too; the newest list is saved on opening", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const saved = [list([1, 2, 3], now() - 9 * 86400), list([1, 2], now() - 5 * 86400), list([1, 2, 3, 4], now() + 40 * 86400)]
  const current = list([1], now() - 3600)
  const p = await open({ sk, saved, current })
  for (const s of saved) assert.ok(row(p, s)?.all(n => n.localName === "button" && n.textContent === "Restore").length, "listed with Restore")
  assert.equal(p.buttons("Restore").length, 3, "not on the list now")
  assert.ok(p.kept().some(s => s.id === current.id), "the newest list is saved when the page finds it")
  assert.equal(p.kept().length, 4)
  assert.deepEqual([p.signed, net.published], [[], []])
  assert.equal((await listOverview(p.ctx)).find(o => o.kind === 3).versions, 4, "and the first view counts them")
  p.unmount()
})

test("the copy dated ahead restores too", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const ahead = list([1, 2, 3], now() + 40 * 86400), current = list([1], now() - 3600)
  const p = await open({ sk, saved: [ahead], current })
  await p.press("Restore"); await p.press("Restore This List")
  await until("the restore", () => /Restored: 3 follows/.test(p.text()))
  assert.deepEqual(p.signed[0].tags, ahead.tags)
  assert.ok(p.signed[0].created_at <= now() + 1)
  p.unmount()
})

test("Restore: says it replaces a newer list, saves that one, signs as the page's account and the app reads it back", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const old = list([1, 2, 3], now() - 9 * 86400), current = list([1, 9], now() - 3600)
  const p = await open({ sk, saved: [old], current })
  dbs.get(backupDbName(p.me)).delete(current.id) // as if the save on opening had failed: Restore must keep it itself
  await p.press("Restore")
  await until("the check", () => /Restore replaces your newer follow list from .*: 2 follows\. That one is saved in this browser first\./.test(p.text()))
  assert.match(p.text(), /Will follow again \(2\)/); assert.match(p.text(), /Will unfollow \(1\)/)
  assert.deepEqual(p.signed, [], "nothing yet")
  await p.press("Restore This List")
  await until("the restore", () => /Restored: 3 follows, sent to 2 of 2 relays/.test(p.text()))
  assert.equal(p.signed.length, 1)
  assert.equal(p.signed[0].pubkey, p.me)
  assert.deepEqual(p.signed[0].tags, old.tags)
  assert.deepEqual([...new Set(net.published.map(x => x.ev.id))], [p.signed[0].id])
  assert.ok(p.kept().some(s => s.id === current.id), "the list it replaced can be restored again")
  assert.equal(p.reloads(), 1)
  p.unmount()
})

test("a newer list turns up before the tap: nothing is sent, it says so, and the change is shown against the new one", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const old = list([1, 2], now() - 9 * 86400), current = list([1], now() - 3600), newer = list([1, 7, 8], now() - 60)
  const p = await open({ sk, saved: [old], current })
  await p.press("Restore")
  await until("the check", () => /: 1 follow\. That one/.test(p.text()))
  net.events.push(newer) // another app saved it
  await p.press("Restore This List")
  await until("the refusal", () => /changed since you looked, so nothing was changed/.test(p.text()) && /: 3 follows\. That one/.test(p.text()))
  assert.deepEqual([p.signed, net.published], [[], []])
  assert.match(p.text(), /Will unfollow \(2\)/)
  p.unmount()
})

test("Re-follow: one person is followed, the row stays with a tick, and the app reads its account back (web hunt #48)", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const old = list([1, 2, 3], now() - 9 * 86400), current = list([1, 9], now() - 3600)
  const p = await open({ sk, saved: [old], current })
  await p.press("Restore"); await p.press("Re-follow")
  await until("the tick", () => p.root.all(n => n.localName === "span" && n.textContent === "✓").length === 1 && p.reloads() === 1)
  assert.deepEqual(p.signed[0].tags, [["p", P(1)], ["p", P(9)], ["p", P(2)], ["client", CLIENT_NAME]])
  assert.match(p.text(), /Will follow again \(2\)/)
  await p.press("Restore This List") // against the list the re-follow made
  await until("the restore", () => /Restored: 3 follows/.test(p.text()))
  p.unmount()
})

test("another app's newer list, found by a Re-follow: everyone Restore would unfollow is listed", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const old = list([1, 2, 3], now() - 9 * 86400), current = list([1, 9], now() - 3600)
  const p = await open({ sk, saved: [old], current })
  await p.press("Restore")
  await until("the check", () => /: 2 follows\. That one/.test(p.text()) && /Will unfollow \(1\)/.test(p.text()))
  net.events.push(list([1, 9, 7, 8], now() - 60)) // another app followed two more
  await p.press("Re-follow")
  await until("the new list", () => /: 5 follows\./.test(p.text()))
  assert.match(p.text(), /Will unfollow \(3\)/)
  assert.match(p.text(), /Will follow again \(2\)/, "the followed row stays")
  await p.press("Restore This List")
  await until("the restore", () => /Restored: 3 follows/.test(p.text()))
  assert.equal(p.signed[0].tags.filter(t => t[0] === "p" && !p.signed[1].tags.some(x => x[1] === t[1])).length, 3, "as many as it said")
  p.unmount()
})

test("with 2 live and 2 dead relays Restore stays blocked, Re-follow works, and Back shows the new list", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const old = list([1, 2, 3], now() - 9 * 86400), current = list([1, 9], now() - 3600)
  const p = await open({ sk, saved: [old], current, dead: ["three.example", "four.example"] })
  await p.press("Restore")
  await until("the refusal", () => /Not enough of your relays answered/.test(p.text()))
  await p.press("Re-follow")
  await until("the tick", () => p.root.all(n => n.localName === "span" && n.textContent === "✓").length === 1)
  assert.deepEqual(p.signed[0].tags, [["p", P(1)], ["p", P(9)], ["p", P(2)], ["client", CLIENT_NAME]])
  assert.equal(p.buttons("Restore This List").length, 0, "the follow didn't open Restore")
  await p.press("Check again") // clears the ticks; Back must still look again
  await until("the refusal again", () => /Not enough of your relays answered/.test(p.text()) && p.buttons("Check again").length)
  await p.press("‹ Follows versions")
  await until("the new list as Now", () => /Now[^R]*3 follows/.test(p.text()))
  p.unmount()
})

test("the list now is empty: Restore doesn't say it was saved", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const p = await open({ sk, saved: [list([1, 2], now() - 9 * 86400)], current: list([], now() - 3600) })
  await p.press("Restore")
  await until("the check", () => /follow list from .*: 0 follows\./.test(p.text()))
  assert.doesNotMatch(p.text(), /saved in this browser first/)
  await p.press("Restore This List")
  await until("the restore", () => /Restored: 2 follows/.test(p.text()))
  assert.doesNotMatch(p.text(), /The list you had is saved here/)
  p.unmount()
})

test("a read-only sign-in can look, not restore", async () => {
  const sk = generateSecretKey(), list = listBy(sk)
  const p = await open({ sk, saved: [list([1, 2], now() - 9 * 86400)], current: list([1], now() - 3600), readOnly: true })
  await p.press("View")
  await until("the check", () => /Your follow list now is from/.test(p.text()))
  assert.equal(p.buttons("Restore This List").length + p.buttons("Re-follow").length, 0)
  p.unmount()
})

test("Following Backup's old address opens the follow list here", async () => {
  assert.equal(kindFromHash("#/settings/following-backup"), 3)
  assert.equal(kindFromHash("#/settings/recover-list?kind=3"), 3)
  assert.equal(kindFromHash("#/settings/recover-list"), null)
  const sk = generateSecretKey()
  const p = await open({ sk, current: listBy(sk)([1], now() - 60), Page: SettingsScreen, props: { page: "following-backup" } })
  assert.match(p.text(), /Recover a List.*Follows.*Merge old versions/)
  p.unmount()
})
