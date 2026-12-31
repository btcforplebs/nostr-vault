// The Dashboard's lightning pill: what counts each way, one zap once, "Couldn't check" apart from 0, where the bolt
// sits, the sent log, and what a zap writes to it. Throwaway keys, fake relays and a fake wallet: nothing is paid.
import test from "node:test"
import assert from "node:assert/strict"
import "./support/no-network.mjs"
import { invoiceWithHash } from "./support/paid-invoice.mjs"
import { draw } from "./support/screen.mjs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { fetchReceipts, pillPlace, receivedZaps, sentZaps, sumSats, walletSent } from "../src/net/dashboard-zaps.js"
import { fetchDashboard } from "../src/net/feed-dashboard.js"
import { logSentZap, readSentZaps } from "../src/net/zaps-sent.js"
import { WalletError, WalletTimeout } from "../src/net/wallet.js"
import { zap } from "../src/net/zaps.js"
import { saveSession } from "../src/session.js"
import { accountKeys, forgetAccountKeys, forgetThisBrowser } from "../src/haven/vault.js"
const { ZapsCard } = await import("../src/components/ZapsPill.jsx")
const { agoText, zapWords } = await import("../src/components/DashboardZaps.jsx")

const key = () => { const sk = generateSecretKey(); return { sk, pk: getPublicKey(sk) } }
const [me, bob, other, service] = Array.from({ length: 4 }, key)
const now = Math.floor(Date.now() / 1000), since = now - 86400
const hash = n => n.toString(16).padStart(64, "0")
const inv = (n, sats) => invoiceWithHash(hash(n), `lnbc${sats * 10}n`)
const receipt = ({ n, sats = 21, from = me, to = bob, at = now - 60, tags = [], comment = "" }) => finalizeEvent({ kind: 9735, created_at: at, content: "", tags: [
  ["p", to.pk], ["bolt11", inv(n, sats)], ["description", JSON.stringify(finalizeEvent({ kind: 9734, created_at: at, content: comment, tags: [["p", to.pk], ...tags] }, from.sk))]] }, service.sk)
function storage() {
  const m = new Map()
  return { m, get length() { return m.size }, key: i => [...m.keys()][i] ?? null, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) }
}
const signedIn = () => { const s = storage(); saveSession({ method: "nip07", pubkey: me.pk }, s); return s }
const all = async evs => evs

test("one zap counts once across the log, receipts and the wallet, by payment hash", () => {
  const log = [{ at: now - 50, sats: 21, hash: hash(1) }, { at: now - 40, sats: 5, hash: hash(2) }]
  const r1 = receipt({ n: 1 }), r3 = receipt({ n: 3, sats: 100 })
  const again = finalizeEvent({ kind: 9735, created_at: now - 55, content: "", tags: r1.tags }, service.sk) // the same payment, a second receipt
  const wallet = [{ key: hash(3), at: now - 60, sats: 100 }, { key: hash(4), at: now - 30, sats: 7 }]
  const rows = sentZaps({ log, receipts: [r1, again, r3], wallet }, { owner: me.pk, since })
  assert.deepEqual(rows.map(r => [r.key, r.sats]), [[hash(4), 7], [hash(2), 5], [hash(1), 21], [hash(3), 100]])
  assert.equal(rows[2].to, bob.pk, "the receipt says who the logged zap went to")
  assert.equal(sumSats(receivedZaps([receipt({ n: 9, from: bob, to: me, sats: 50 }), receipt({ n: 9, from: bob, to: me, sats: 50 })], { owner: me.pk, since })), 50)
})

test("only the last 24 hours, and only receipts whose request you signed", () => {
  const rows = sentZaps({ log: [{ at: since - 1, sats: 9, hash: hash(1) }], receipts: [receipt({ n: 2, from: other }), receipt({ n: 3, at: since - 5 })], wallet: null }, { owner: me.pk, since })
  assert.deepEqual(rows, [])
})

test("0 only when something answered: a relay, the wallet or the log", () => {
  const o = { owner: me.pk, since }
  assert.equal(sentZaps({ receipts: null, wallet: null }, o), null)
  assert.deepEqual(sentZaps({ receipts: [], wallet: null }, o), [])
  assert.deepEqual(sentZaps({ receipts: null, wallet: [] }, o), [])
  assert.equal(sumSats(sentZaps({ log: [{ at: now, sats: 21, hash: hash(1) }], receipts: null, wallet: null }, o)), 21)
  assert.equal(sumSats(null), null)
})

test("fetchReceipts: null when no relay answered; one answer is enough; events before a failure count", async () => {
  const r = receipt({ n: 1 }), down = async () => { throw Object.assign(new Error("no"), { events: [] }) }
  assert.equal(await fetchReceipts(["a", "b"], {}, { trust: all, ask: down }), null)
  assert.equal(await fetchReceipts([], {}, { trust: all, ask: down }), null)
  assert.equal((await fetchReceipts(["a", "b"], {}, { trust: all, ask: async u => (u === "a" ? [] : down()) })).length, 0)
  assert.equal((await fetchReceipts(["a"], {}, { trust: all, ask: async () => { throw Object.assign(new Error("slow"), { events: [r] }) } })).length, 1)
  assert.equal(await fetchReceipts(["a"], {}, { trust: async () => { throw new Error("x") }, ask: async () => [r] }), null, "found but never checked")
})

test("the dashboard: no relay answering is null, never 0; receipts nobody could check are null too", async () => {
  const base = { follows: [bob.pk], owner: me.pk, readRelays: ["wss://r.example"], blocked: new Set(), now }
  assert.equal((await fetchDashboard({ ...base, query: async () => { throw new Error("down") }, trust: all })).zapsIn, null)
  assert.deepEqual((await fetchDashboard({ ...base, query: async () => [], trust: all })).zapsIn, [])
  // Your profile has a lightning address whose service doesn't answer (nothing is dialled: .invalid, and fetch is stubbed).
  const was = globalThis.fetch
  globalThis.fetch = async () => { throw new Error("no network") }
  try {
    const profile = finalizeEvent({ kind: 0, created_at: now, tags: [], content: JSON.stringify({ lud16: "me@zaps.invalid" }) }, me.sk)
    const ctx = { vault: { feed: { query: async () => [profile] } }, account: { relays: { read: [], write: [] } } }
    const query = async (r, f) => (f.kinds?.includes(9735) ? [receipt({ n: 5, from: bob, to: me })] : [])
    assert.equal((await fetchDashboard({ ...base, ctx, query })).zapsIn, null)
  } finally { globalThis.fetch = was }
})

test("wallet history: your own settled zaps only, never an anonymous one; a wallet that won't say is null", async () => {
  const t = (n, o = {}) => ({ id: hash(n), direction: "outgoing", state: "settled", sats: n, created_at: now - 10, settled_at: now - 5, zap: { sender: me.pk, recipient: bob.pk, noteId: null, comment: null, anonymous: false }, ...o })
  const page = [t(1), t(2, { zap: { sender: other.pk, recipient: bob.pk, anonymous: false } }), t(3, { zap: { sender: me.pk, recipient: bob.pk, anonymous: true } }),
    t(4, { zap: null }), t(5, { direction: "incoming" }), t(6, { state: "failed" }), t(7, { settled_at: since - 1 }), t(8, { id: "outgoing-1-8" })]
  assert.deepEqual((await walletSent({}, { owner: me.pk, since, list: async () => page })).map(r => r.sats), [1])
  assert.equal(await walletSent({}, { owner: me.pk, since, list: async () => { throw new WalletError("no", "NOT_IMPLEMENTED") } }), null)
})

test("the bolt: the smaller side keeps 32 px and the rim; empty and couldn't-check stay in the middle", () => {
  assert.deepEqual(pillPlace(0, 0), { state: "empty", bolt: "50%" })
  assert.deepEqual([pillPlace(null, 5), pillPlace(5, null), pillPlace(null, null)].map(p => [p.state, p.bolt]), Array(3).fill(["missing", "50%"]))
  assert.equal(pillPlace(5, 0).state, "in"); assert.equal(pillPlace(0, 5).state, "out")
  assert.match(pillPlace(300, 100).bolt, /^clamp\(37px, .*\* 0\.7500\), calc\(100% - 37px\)\)$/)
})

test("the log: time, sats and hash, once each, 48 hours, per account; gone with the account and not written back", async () => {
  const s = signedIn()
  logSentZap(me.pk, 21, inv(1, 21), { storage: s, now }); logSentZap(me.pk, 21, inv(1, 21), { storage: s, now })
  assert.deepEqual(JSON.parse(s.getItem(`nv-zaps-sent:${me.pk}`)), [{ at: now, sats: 21, hash: hash(1) }])
  assert.deepEqual(readSentZaps(bob.pk, { storage: s, now }), [])
  logSentZap(me.pk, 5, inv(2, 5), { storage: s, now: now + 48 * 3600 + 1 })
  assert.deepEqual(JSON.parse(s.getItem(`nv-zaps-sent:${me.pk}`)).map(e => e.sats), [5], "the old one is dropped from storage")
  logSentZap(me.pk, 5, "lnbc50n1qqqqfake", { storage: s, now })
  assert.ok(accountKeys(me.pk, s).includes(`nv-zaps-sent:${me.pk}`))
  forgetAccountKeys(me.pk, { storage: s, session: storage() })
  assert.equal(s.getItem(`nv-zaps-sent:${me.pk}`), null)
  logSentZap(me.pk, 21, inv(1, 21), { storage: s, now })
  const idb = { deleteDatabase() { const q = {}; setTimeout(() => q.onsuccess?.()); return q } }
  await forgetThisBrowser({ vault: null, pubkey: me.pk, storage: s, idb, session: storage(), sw: null })
  logSentZap(me.pk, 21, inv(3, 21), { storage: s, now }) // a late receipt, after signing out
  assert.deepEqual([...s.m.keys()].filter(k => k.includes("zaps-sent")), [])
  s.setItem(`nv-zaps-sent:${me.pk}`, "{broken"); assert.deepEqual(readSentZaps(me.pk, { storage: s }), [])
})

test("zap(): logged once paid; a refused one never; an unclear one only when its receipt turns up", async () => {
  const s = globalThis.localStorage = signedIn()
  const ctx = { session: { pubkey: me.pk }, signer: { signEvent: async t => finalizeEvent(t, me.sk) }, account: { relays: { read: ["wss://r.example"], write: [] } }, vault: { feed: { query: async () => [] } } }
  const wallet = { status: "ready", conn: { walletPubkey: "f".repeat(64), relay: "wss://w.example", secret: "1".repeat(64) } }
  let n = 100
  const fetchImpl = async u => ({ ok: true, url: String(u), json: async () => (String(u).includes("/cb") ? { pr: inv(++n, 21) } : { tag: "payRequest", callback: "https://zaps.example/cb", minSendable: 1000, maxSendable: 1e8, allowsNostr: true, nostrPubkey: service.pk }) })
  const send = pay => zap(ctx, { recipient: bob.pk, sats: 21 }, { fetchImpl, pay, wallet, lnOf: async () => ({ lud16: "bob@zaps.example" }) })
  await send(async () => "ab".repeat(32))
  assert.deepEqual(readSentZaps(me.pk).map(e => [e.sats, e.hash]), [[21, hash(101)]])
  await assert.rejects(send(async () => { throw new WalletError("no money", "INSUFFICIENT_BALANCE") }))
  assert.equal(readSentZaps(me.pk).length, 1)
  const e = await send(async () => { throw new WalletTimeout("slow") }).catch(x => x)
  assert.equal(readSentZaps(me.pk).length, 1, "unclear: not yet")
  e.zap.found()
  assert.deepEqual(readSentZaps(me.pk).map(x => x.hash), [hash(101), hash(103)])
  assert.ok(![...s.m.values()].some(v => /lnbc/.test(v)), "no invoice is kept")
})

test("the card says the two numbers, 0 and couldn't check apart, and which side a tap opens", async () => {
  const card = async p => { const opened = []; const d = await draw(ZapsCard, { moved: { current: true }, onOpen: x => opened.push(x), onRetry: () => opened.push("retry"), ...p }); return { ...d, opened, buttons: d.root.all(n => n.localName === "button") } }
  const rows = sats => [{ key: "k", at: now, sats }]
  const a = await card({ toYou: rows(21410), youSent: rows(8230) })
  assert.deepEqual(a.buttons.map(b => b.attributes["aria-label"]), ["21,410 sats zapped to you, last 24 hours", "8,230 sats you zapped, last 24 hours"])
  await a.fire(a.buttons[1], "click")
  await a.fire(a.root.all(n => n.localName === "i")[0], "click")
  assert.deepEqual(a.opened, ["out", "in"], "the number, then the gold")
  assert.match((await card({ toYou: [], youSent: [] })).text(), /No zaps in the last 24 hours/)
  const c = await card({ toYou: rows(5), youSent: null })
  assert.equal(c.buttons[1].attributes["aria-label"], "Couldn’t check zaps you sent. Try again")
  assert.doesNotMatch(c.text(), /No zaps/)
  await c.fire(c.buttons[1], "click"); assert.deepEqual(c.opened, ["retry"])
  assert.match((await card({ toYou: rows(5), youSent: undefined })).text(), /…/)
})

test("a row's words: blocked people, words from outside your web and muted words stay out", () => {
  const row = o => ({ key: "k", at: now, sats: 1, from: bob.pk, to: me.pk, noteId: null, address: null, comment: "nice one", ...o })
  const o = { me: me.pk, blocked: new Set(), inWeb: pk => pk === bob.pk }
  assert.equal(zapWords(row(), "in", o).what, "“nice one”")
  assert.equal(zapWords(row({ from: other.pk }), "in", o).what, "on your profile")
  assert.deepEqual(zapWords(row(), "in", { ...o, blocked: new Set([bob.pk]) }), { name: "Someone you blocked", what: "", href: null })
  assert.equal(zapWords(row(), "in", { ...o, blocked: Object.assign(new Set(), { words: ["nice"] }) }).what, "on your profile")
  assert.equal(zapWords(row({ from: null }), "in", o).name, "Anonymous zap")
  assert.equal(zapWords(row({ comment: "", noteId: hash(7) }), "in", { ...o, posts: new Map([[hash(7), { kind: 1, pubkey: me.pk, content: "gm all", tags: [] }]]) }).what, "on: gm all")
  assert.deepEqual(zapWords({ key: "k", at: now, sats: 1 }, "out", o), { who: undefined, name: "A zap you sent", what: "", href: null })
  assert.deepEqual([30, 90, 3600, 7300].map(s => agoText(now - s, now)), ["just now", "1 min ago", "1 hour ago", "2 hours ago"])
})

test("a Vault link can name its filter", async () => {
  globalThis.location ??= { hash: "" }
  const { linkFilter } = await import("../src/screens/VaultScreen.jsx")
  assert.deepEqual(["#/vault/zaps/given", "#/vault/zaps/received", "#/vault/zaps", "#/vault/zaps/junk"].map(x => linkFilter("zaps", x)), ["given", "received", "received", "received"])
})
