// Invoices, Cashu tokens, custom emoji and audio in a message (components/MessageInvoice.jsx, MessageAudio.jsx,
// MessageCashu.jsx, net/message-money.js, net/message-emoji.js): drawing them asks nobody, nothing is paid without the
// wallet's own confirm step, and nothing plays or loads before its button is tapped. Made-up invoices, tokens and keys.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { h, render } from "preact"
import { act } from "preact/test-utils"
import fs from "node:fs"
import * as nip19 from "nostr-tools/nip19"
import { invoiceWithHash } from "./support/paid-invoice.mjs"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { Node, asked, load, relays } from "./message-dom.mjs"

// Opening the saved wallet counts too: a drawn invoice never looks for one. So does any audio given an address.
globalThis.indexedDB = { open() { asked.push("indexedDB"); throw new Error("no storage in tests") } }
const stored = new Map()
globalThis.localStorage = { getItem: k => stored.get(k) ?? null, setItem: (k, v) => { stored.set(k, String(v)) }, removeItem: k => { stored.delete(k) }, get length() { return stored.size }, key: i => [...stored.keys()][i] ?? null }
class FakeAudio extends EventTarget {
  constructor() { super(); FakeAudio.last = this; this.paused = true; this.currentTime = 0; this.duration = NaN }
  set src(u) { this.at = u; asked.push(`audio ${u}`) }
  get src() { return this.at }
  removeAttribute() { this.at = "" }
  load() {}
  play() { this.paused = false; this.dispatchEvent(new Event("play")); return Promise.resolve() }
  pause() { if (this.paused) return; this.paused = true; this.dispatchEvent(new Event("pause")) }
}
globalThis.Audio = FakeAudio
globalThis.addEventListener ??= () => {}; globalThis.removeEventListener ??= () => {}

const { NoteText } = await load("/src/components/NoteText.jsx")
const { GroupMessageMedia } = await load("/src/components/GroupMessageMedia.jsx")
const { DmReplyQuote } = await load("/src/components/DmReply.jsx")
const { setQuoteSource } = await load("/src/net/quotes.js")
const { setActionContext } = await load("/src/net/actions.js")
const { copyText, messageLine } = await load("/src/net/message-line.js")
const { invoiceDetails } = await load("/src/net/message-money.js")
const { messageEmojiTags } = await load("/src/net/message-emoji.js")
const { ownEmoji, keepPicture } = await load("/src/net/custom-emoji.js")
const { encryptFile, fileLink } = await load("/src/net/dm-file.js")
const wallet = await load("/src/net/wallet.js")
const player = await load("/src/readers/player.js")
const refLoad = await load("/src/net/message-ref-load.js")
const { onPaidState, payOnce, paidState } = await load("/src/net/message-paid.js")
const { blobHolds } = await load("/src/readers/blob-hold.js")
await load("/src/components/MessagePaySheet.jsx")

const sk = generateSecretKey(), PK = getPublicKey(sk), now = () => Math.floor(Date.now() / 1000)
const B32 = "qpzry9x8gf2tvdw0s3jn54khce6mua7l"
const words = bytes => { const out = []; let acc = 0, bits = 0; for (const b of bytes) { acc = (acc << 8) | b; bits += 8; while (bits >= 5) { bits -= 5; out.push((acc >> bits) & 31) } acc &= 31 } if (bits) out.push((acc << (5 - bits)) & 31); return out }
const num = (n, len) => Array.from({ length: len }, (_, i) => Math.floor(n / 32 ** (len - 1 - i)) % 32)
const field = (type, data) => [B32.indexOf(type), data.length >> 5, data.length & 31, ...data]
/** A made-up invoice (its signature is nothing): enough for reading, no node would take it. */
const invoice = ({ amount = "10u", memo = "Coffee", at = now() - 60, expiry = 3600, hrp = "lnbc", extra = [] } = {}) =>
  `${hrp}${amount}1${[...num(at, 7), ...field("p", Array(52).fill(3)), ...(memo == null ? [] : field("d", words(new TextEncoder().encode(memo)))), ...(expiry == null ? [] : field("x", num(expiry, 4))), ...extra, ...Array(110).fill(5)].map(w => B32[w]).join("")}`
const TOKEN = `cashuA${"eyJ0b2tlbiI6W3sibWludCI6".repeat(4)}`, MP3 = "https://a.example/files/s.mp3?x=1"
const lockedAs = m => `https://files.example/${"f".repeat(64)}#nv-dm=${Buffer.from(JSON.stringify({ k: "1".repeat(64), n: "2".repeat(24), x: "f".repeat(64), m, s: 1000 })).toString("base64url")}`
const EMOJI = [["emoji", "cat", "https://emoji.example/cat.png"]]
const ev = (kind, content, tags) => finalizeEvent({ kind, content, tags, created_at: 1000 }, sk)
const song = ev(36787, "", [["d", "s"], ["title", "My song"], ["url", "https://music.example/s.mp3"], ["image", "https://img.example/cover.jpg"]])
const podcast = ev(30054, "", [["d", "e"], ["title", "Episode 1"], ["audio", "https://music.example/e.mp3", "audio/mpeg"], ["image", "https://img.example/pod.jpg"]])
const naddr = (kind, d) => nip19.naddrEncode({ kind, pubkey: PK, identifier: d, relays: ["wss://sender-picked.example"] })
let vault
const vaultWith = (...evs) => { const s = { query: async f => evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey)) && !Object.keys(f).some(k => k[0] === "#" && k !== "#d")), event: async () => ({ ok: true }) }; vault = { feed: s, outbox: { ...s, query: async () => [] } }; setQuoteSource({ me: PK, relays: [], vault }) }

const drawn = [], wait = (ms = 2) => act(() => new Promise(r => setTimeout(r, ms)))
const draw = async v => { const host = new Node(1, "div"); drawn.push(host); await act(() => render(v, host)); for (let i = 0; i < 5; i++) await wait(); return host }
const dm = (content, props = {}) => h(NoteText, { content, depth: 1, dm: true, images: true, pay: true, ...props })
const group = (text, open = true, tags) => h(GroupMessageMedia, { text, open, tags })
const quoted = content => h(DmReplyQuote, { parent: { id: "x", from: PK, content }, me: PK })
const views = (t, tags) => [dm(t, { tags }), dm(t, { tags, images: false, pay: false }), group(t, true, tags), group(t, false, tags), quoted(t)]
const buttons = (host, name) => host.all(n => n.localName === "button" && (!name || n.text === name || n.attributes["aria-label"] === name))
const click = async b => { await act(() => { b.on.click() }); await wait(10) }

const clear = () => act(() => drawn.splice(0).forEach(host => render(null, host)))
// A wallet or relay wait left running must not keep this process open for its whole minute and a half.
for (const name of ["setTimeout", "setInterval"]) {
  const start = globalThis[name]
  globalThis[name] = (fn, ms, ...rest) => { const t = start(fn, ms, ...rest); if (ms > 10000) t.unref(); return t }
}
after(clear)
beforeEach(async () => { await clear(); player.stop(); refLoad.forgetRefs(); stored.clear(); vaultWith(); setActionContext({ me: PK, session: { pubkey: PK }, vault, account: { relays: { read: ["wss://mine.example"], write: [] }, follows: [] } }); asked.length = 0 })

test("drawing an invoice, a token, audio, a locked audio file, a song, a podcast and custom emoji asks nobody", async () => {
  vaultWith(song, podcast)
  const each = [invoice(), `lightning:${invoice()}`, `LIGHTNING:${invoice().toUpperCase()}`, invoice({ at: 1000 }), invoice({ amount: "" }), TOKEN, `cashu:${TOKEN}`, MP3, ...["m4a", "ogg", "wav", "flac"].map(x => `https://a.example/s.${x}`), lockedAs("audio/mpeg"), `nostr:${naddr(36787, "s")}`, naddr(30054, "e"), "hello :cat:", ":cat: ".repeat(50)]
  for (const t of [each.join("\n"), ...each]) for (const v of views(t, EMOJI)) { await draw(v); assert.deepEqual(asked, [], t.slice(0, 40)) }
  assert.equal(player.current(), null)
  assert.equal(stored.size, 0)
})

test("an invoice's amount, note and expiry are read from it", () => {
  const at = 1_700_000_000
  assert.deepEqual(invoiceDetails(invoice({ at })), { amount: { sats: 1000 }, memo: "Coffee", expires: at + 3600, test: false })
  assert.deepEqual(invoiceDetails(invoice({ at, memo: "Café ☕", expiry: 600 })), { amount: { sats: 1000 }, memo: "Café ☕", expires: at + 600, test: false })
  assert.deepEqual(invoiceDetails(invoice({ at, memo: null, expiry: null, amount: "" })), { amount: { unspecified: true }, memo: "", expires: at + 3600, test: false }, "an hour when it names none")
  assert.equal(invoiceDetails(invoice({ at }).toUpperCase()).amount.sats, 1000)
  for (const hrp of ["lntb", "lntbs", "lnbcrt"]) { const d = invoiceDetails(invoice({ hrp })); assert.equal(d.amount.sats, 1000); assert.equal(d.test, true) }
  // Not readable: it stays text.
  for (const bad of ["", "lnbc10u1pxyz", invoice({ amount: "1p" }), invoice({ extra: [1, 31, 31] }), invoice().replace(/^lnbc10u1/, "lnbc10z1")]) assert.equal(invoiceDetails(bad), null, bad.slice(0, 20))
  assert.equal(invoiceDetails(invoice({ extra: Array.from({ length: 90 }, () => field("r", Array(90).fill(1))).flat() })), null, "far longer than any real one")
})

test("an invoice is a card under the words: amount, note, time left, Pay and Copy", async () => {
  const host = await draw(dm(`for lunch: lightning:${invoice()}. thanks`))
  const card = host.cls("msg-invoice")[0]
  assert.match(card.text, /1,000 sats/); assert.match(card.text, /Coffee/); assert.match(card.text, /Expires in 59 min/)
  assert.deepEqual(buttons(card).map(b => b.text), ["Pay", "Copy"])
  assert.doesNotMatch(host.text, /lnbc|lightning:/i)
  assert.match(host.text, /^for lunch: thanks/)
  assert.equal((await draw(dm(`${invoice({ at: 1000 })} lightning:${invoice({ at: 1000 })}`))).cls("msg-invoice").length, 1, "the same one twice is one card")
  assert.match((await draw(dm(invoice({ amount: "" })))).text, /Any amount/)
})

test("an expired invoice says so and has no Pay", async () => {
  const host = await draw(dm(invoice({ at: now() - 7200 })))
  assert.match(host.text, /Expired/)
  assert.deepEqual(buttons(host).map(b => b.text), ["Copy"])
})

test("a test network's invoice says so and has no Pay", async () => {
  for (const hrp of ["lntb", "lntbs", "lnbcrt"]) {
    const host = await draw(dm(invoice({ hrp })))
    assert.match(host.text, /Test invoice, not real sats/); assert.deepEqual(buttons(host).map(b => b.text), ["Copy"])
  }
})

test("in a request the invoice shows its amount and Copy only", async () => {
  for (const v of [dm(invoice(), { pay: false }), h(NoteText, { content: invoice(), depth: 1, dm: true, images: true })]) {
    const host = await draw(v)
    assert.equal(host.cls("msg-invoice")[0].text, "Lightning invoice1,000 satsCopy")
  }
  for (const open of [true, false]) assert.equal(buttons(await draw(group(invoice(), open)), "Pay").length, 1, "a group chat has no requests")
})

test("Pay never pays: the wallet's own Send opens with the invoice in it, and only its confirm step sends", async () => {
  wallet.ensureWallet(PK); await wait(10)
  const secret = "1".repeat(64), uri = `nostr+walletconnect://${"2".repeat(64)}?relay=${encodeURIComponent("wss://wallet.example")}&secret=${secret}`
  await wallet.loadWallet(PK, { get: async () => ({ sealed: await wallet.sealUri(uri) }), put: async () => {} })
  assert.equal(wallet.walletState().status, "ready")
  asked.length = 0
  const inv = invoice(), host = await draw(dm(inv)), page = () => document.body
  await click(buttons(host, "Pay")[0])
  for (let i = 0; i < 40 && !buttons(page(), "Pay invoice").length; i++) await wait(10)
  assert.match(page().text, /Paying 1,000 sats/)
  assert.equal(page().all(n => n.localName === "textarea")[0].value, inv)
  assert.deepEqual(asked, [], "opening it sends nothing")
  await click(buttons(page(), "Pay invoice")[0])
  assert.match(page().text, /This sends 1,000 sats from your wallet\. Lightning payments cannot be reversed\./)
  assert.deepEqual(asked, [], "nor does asking to pay")
  await click(buttons(page(), "Cancel")[0])
  assert.deepEqual(asked, [])
  const saw = [], off = onPaidState(() => saw.push(paidState(inv)))
  await click(buttons(page(), "Pay invoice")[0])
  await click(buttons(page(), "Pay")[0])
  off()
  assert.ok(asked.length && asked.every(a => a.startsWith("ws wss://wallet.example")), asked.join())
  assert.deepEqual(saw, ["paying", ""], "this one failed at once, and through the same guard")
})

test("while an invoice is being paid, or may have been, its card offers no Pay, in every message and after the sheet closes", async () => {
  const inv = invoice({ at: now() - 90 }), pays = async () => buttons(await draw(dm(inv)), "Pay").length
  let end, calls = 0
  const pay = () => { calls++; return new Promise((ok, no) => { end = { ok, no } }) }, host = await draw(dm(inv))
  const settle = async (p, how) => { how(); await act(() => p.catch(() => {})); await wait() }
  let p = payOnce(inv, pay); await wait()
  assert.match(host.text, /Paying…/); assert.equal(buttons(host, "Pay").length, 0); assert.equal(await pays(), 0)
  await assert.rejects(payOnce(inv, pay), /already being paid/); assert.equal(calls, 1)
  await settle(p, () => end.no(new Error("no route")))
  assert.equal(buttons(host, "Pay").length, 1, "it failed for certain: try again")
  p = payOnce(inv, pay); await settle(p, () => end.no(new wallet.WalletTimeout("slow")))
  assert.equal(paidState(inv), "unsure"); assert.match(host.text, /Check History/); assert.equal(await pays(), 0)
  await assert.rejects(payOnce(inv, pay), /may already be paid/); assert.equal(calls, 2)
  const other = invoice({ amount: "20u" })
  p = payOnce(other, pay); await settle(p, () => end.ok({}))
  assert.match((await draw(dm(other))).text, /Paid/); await assert.rejects(payOnce(other, pay), /already paid/); assert.equal(calls, 3)
})

test("an answer that doesn't rule a payment out counts as maybe paid; one that does, or an error before sending, brings Pay back", async () => {
  const no = code => new wallet.WalletError(code, "said no"), ends = [[no("OTHER"), "unsure"], [no("INTERNAL"), "unsure"], [no("SOMETHING_NEW"), "unsure"], [no(undefined), "unsure"], [new wallet.WalletPending("later"), "unsure"], [new Error("Couldn't reach your wallet's relay."), ""],
    ...["PAYMENT_FAILED", "INSUFFICIENT_BALANCE", "QUOTA_EXCEEDED", "RATE_LIMITED", "RESTRICTED", "UNAUTHORIZED", "NOT_IMPLEMENTED", "UNSUPPORTED_ENCRYPTION", "payment_failed"].map(c => [no(c), ""])]
  const from = now() - 200 // read once: a clock ticking over between two would make the same invoice twice
  for (const [i, [e, want]] of ends.entries()) {
    const inv = invoice({ at: from - i })
    await assert.rejects(payOnce(inv, async () => { throw e }), x => x === e)
    assert.equal(paidState(inv), want, e.code ?? e.message)
    assert.equal(buttons(await draw(dm(inv)), "Pay").length, want ? 0 : 1)
  }
})

test("Wallet > Send pays a pasted invoice once too, and an unclear answer empties its box", async () => {
  const { WalletSend } = await load("/src/screens/WalletSend.jsx"), box = host => host.all(n => n.localName === "textarea")[0].value
  const conn = { relay: "wss://wallet.example" }, pay = async (inv, props = {}) => { const host = await draw(h(WalletSend, { wallet: { conn }, initial: inv, ...props })); await click(buttons(host, "Pay invoice")[0]); await click(buttons(host, "Pay")[0]); return host }
  const first = invoice({ at: now() - 300 }), second = invoice({ at: now() - 301 }), third = invoice({ at: now() - 302 })
  let host = await pay(first, { payInvoiceText: async () => { throw new wallet.WalletError("OTHER", "Something broke") } })
  assert.match(host.text, /Something broke\. The payment may still go through, so check History/); assert.equal(box(host), "")
  host = await pay(second, { payInvoiceText: async () => { throw new wallet.WalletError("INSUFFICIENT_BALANCE", "Not enough sats") } })
  assert.match(host.text, /Not enough sats/); assert.equal(box(host), second, "nothing was paid: try again")
  asked.length = 0
  for (const how of [{ ok: "paid" }, { late: "unsure" }]) await payOnce(how.ok ? first : third, async () => { if (how.late) throw new wallet.WalletTimeout("late") }).catch(() => {})
  assert.match((await pay(first)).text, /already paid/); assert.match((await pay(third)).text, /may already be paid/)
  assert.deepEqual(asked, [], "the wallet wasn't asked")
})

test("after a reload mid-payment its card has no Pay and Wallet > Send refuses it, in capitals too; signed out elsewhere, Pay is back", async () => {
  const { WalletSend } = await load("/src/screens/WalletSend.jsx"), hash = "ab".repeat(32), key = `nv-invoice-paid:${hash}:${PK}`
  const inv = invoiceWithHash(hash, "lnbc10u", { at: now() - 60, lasts: 3600 })
  stored.set(key, JSON.stringify({ state: "paying", at: now() - 5, expires: now() + 3540 }))
  for (const t of [inv, `lightning:${inv.toUpperCase()}`]) { const host = await draw(dm(t)); assert.match(host.text, /May be paid\. Check History/); assert.deepEqual(buttons(host).map(b => b.text), ["Copy"]) }
  for (const t of [inv, inv.toUpperCase(), `lightning:${inv}`, `bitcoin:bc1qexample?amount=0.00001&lightning=${inv.toUpperCase()}`]) {
    const host = await draw(h(WalletSend, { wallet: { conn: { relay: "wss://wallet.example" } }, initial: t }))
    await click(buttons(host, "Pay invoice")[0]); await click(buttons(host, "Pay")[0])
    assert.match(host.text, /may already be paid/)
  }
  assert.deepEqual(asked, [], "the wallet wasn't asked")
  stored.delete(key)
  assert.equal(buttons(await draw(dm(inv)), "Pay").length, 1)
})

test("with no wallet, Pay says where to connect one", async () => {
  await wallet.loadWallet(PK, { get: async () => null, put: async () => {} })
  asked.length = 0
  const host = await draw(dm(invoice()))
  await click(buttons(host, "Pay")[0])
  for (let i = 0; i < 40 && !/Connect a wallet/.test(document.body.text); i++) await wait(10)
  assert.match(document.body.text, /Connect a wallet in the Wallet tab to pay invoices here\./)
  assert.deepEqual(asked, [])
})

test("a Cashu token is a chip that copies the token", async t => {
  const wrote = [], had = Object.getOwnPropertyDescriptor(globalThis, "navigator")
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { clipboard: { writeText: async s => { wrote.push(s) } } } })
  t.after(() => Object.defineProperty(globalThis, "navigator", had))
  const host = await draw(dm(`here: ${TOKEN}.`, { pay: false }))
  assert.equal(host.text, "here: Cashu tokenCopy.")
  await click(buttons(host)[0])
  assert.deepEqual(wrote, [TOKEN])
  assert.equal(host.text, "here: Cashu tokenCopied.")
  await click(buttons(await draw(dm(`lightning:${invoice({ at: 5 })}`)), "Copy")[0])
  assert.equal(wrote[1], invoice({ at: 5 }), "an invoice copies without its prefix")
  assert.deepEqual(asked, [])
  // Words that only start like one stay words, and never a link.
  for (const s of [TOKEN.toUpperCase(), `cashub${"asketball".repeat(9)}`]) { const h = await draw(dm(s)); assert.equal(h.text, s); assert.equal(h.all(n => n.localName === "a" || n.localName === "button").length, 0) }
  assert.equal((await draw(dm("cashubasketballtournamentresultsandschedules cashuA"))).cls("msg-token").length, 0)
})

test("an audio link is a row that loads when play is tapped, and a second tap pauses it", async () => {
  const host = await draw(dm(`listen ${MP3}`)), row = host.cls("msg-audio")[0]
  assert.match(row.text, /Audio/); assert.match(row.text, /a\.example/)
  await click(buttons(row)[0])
  assert.deepEqual(asked, [`audio ${MP3}`])
  assert.equal(buttons(row)[0].attributes["aria-pressed"], "true")
  assert.equal(FakeAudio.last.paused, false)
  await click(buttons(row)[0])
  assert.equal(FakeAudio.last.paused, true)
  assert.deepEqual(asked, [`audio ${MP3}`], "not loaded again")
  assert.equal(stored.size, 0, "nothing about it is kept")
  player.stop()
  assert.equal(player.current(), null)
})

test("only audio links get a row: a web page, YouTube, Wavlake and a .fips link stay as they were", async () => {
  for (const s of ["https://news.example/story", "https://www.youtube.com/watch?v=dQw4w9WgXcQ", "https://wavlake.com/track/abc", "https://news.example/?f=s.mp3", "http://box.fips/s.mp3", "https://a.example/s.mp3.html"]) assert.equal((await draw(dm(s))).cls("msg-audio").length, 0, s)
})

test("a locked audio file is fetched, checked and opened on play, in memory only, and let go when it stops", async t => {
  const plain = new Uint8Array(2000).fill(7), enc = await encryptFile(plain), url = `https://files.example/${enc.x}`
  const link = fileLink(url, { ...enc, mime: "audio/mpeg", size: enc.cipher.length }), had = globalThis.fetch
  t.after(() => { globalThis.fetch = had })
  let body = enc.cipher
  globalThis.fetch = async u => { asked.push(`fetch ${u}`); return new Response(body) }
  const host = await draw(dm(link)), row = () => host.cls("msg-audio")[0]
  assert.match(row().text, /Audio/); assert.deepEqual(asked, [])
  assert.doesNotMatch(host.text, /nv-dm/)
  await click(buttons(row())[0])
  for (let i = 0; i < 40 && asked.length < 2; i++) await wait(5)
  assert.equal(asked[0], `fetch ${url}`); assert.match(asked[1], /^audio blob:/)
  const blob = asked[1].slice(6)
  assert.equal(blobHolds(blob), 1)
  assert.equal(stored.size, 0)
  await act(() => player.stop())
  assert.equal(blobHolds(blob), 0, "the unlocked copy goes with the player")
  // Changed on the server: refused, nothing plays, and it can be tried again.
  body = new Uint8Array(enc.cipher); body[5] ^= 1; asked.length = 0
  await click(buttons(row())[0])
  for (let i = 0; i < 40 && !/couldn't/.test(row().text); i++) await wait(5)
  assert.match(row().text, /couldn't load/)
  assert.deepEqual(asked, [`fetch ${url}`]); assert.equal(player.current(), null)
  assert.equal(buttons(row()).length, 1)
})

test("a locked audio file still arriving never takes over from what was played since", async t => {
  const enc = await encryptFile(new Uint8Array(500)), had = globalThis.fetch
  t.after(() => { globalThis.fetch = had })
  let go
  globalThis.fetch = () => new Promise(r => { go = () => r(new Response(enc.cipher)) })
  const host = await draw(dm(`${fileLink(`https://files.example/${enc.x}`, { ...enc, mime: "audio/mpeg" })}\n${MP3}`)), [locked, open] = host.cls("msg-audio")
  await click(buttons(locked)[0]); await click(buttons(open)[0])
  await act(() => go()); await wait(30)
  assert.deepEqual(asked, [`audio ${MP3}`])
})

test("a song or podcast card plays on a tap, with a play button, and asks for nothing before it", async () => {
  vaultWith(song, podcast)
  for (const [link, title, audio] of [[`nostr:${naddr(36787, "s")}`, "My song", "https://music.example/s.mp3"], [`nostr:${naddr(30054, "e")}`, "Episode 1", "https://music.example/e.mp3"]]) {
    asked.length = 0
    const host = await draw(dm(link)), b = buttons(host)[0]
    assert.match(host.text, new RegExp(title)); assert.equal(host.cls("msg-play").length, 1); assert.deepEqual(asked, [])
    await click(b)
    assert.deepEqual(asked, [`audio ${audio}`])
    assert.equal(player.current().title, title)
    assert.equal(b.attributes["aria-pressed"], "true")
    assert.equal(stored.size, 0)
  }
})

test("an episode keeps its place, as from the Podcasts tab, and nothing else from a message does", async () => {
  vaultWith(song, podcast)
  for (const [t, kept] of [[`nostr:${naddr(36787, "s")}`, []], [MP3, []], [`nostr:${naddr(30054, "e")}`, ["nv-audio-resume"]]]) {
    const host = await draw(dm(t))
    await click(buttons(host)[0])
    await act(() => { FakeAudio.last.duration = 600; FakeAudio.last.currentTime = 90; FakeAudio.last.pause() })
    assert.deepEqual([...stored.keys()], kept, t.slice(0, 30))
  }
  assert.equal(Object.values(JSON.parse(stored.get("nv-audio-resume")))[0].seconds, 90)
  assert.deepEqual(Object.keys(JSON.parse(stored.get("nv-audio-resume"))), [`podcast:nostr:${podcast.id}`])
  await act(() => player.stop())
  await click(buttons(await draw(dm(`nostr:${naddr(30054, "e")}`)))[0])
  assert.equal(player.playerState().time, 90)
})

test("play on a song or podcast that isn't here loads it, then plays it: one tap", async () => {
  relays.set("wss://songs.example", [song, podcast])
  setActionContext({ me: PK, session: { pubkey: PK }, vault, account: { relays: { read: ["wss://songs.example"], write: [] }, follows: [] } })
  for (const [link, audio] of [[`nostr:${naddr(36787, "s")}`, "https://music.example/s.mp3"], [`nostr:${naddr(30054, "e")}`, "https://music.example/e.mp3"]]) {
    asked.length = 0
    const host = await draw(dm(link)), b = () => buttons(host)[0]
    assert.equal(host.cls("msg-play").length, 1); assert.match(host.text, /Tap to load/); assert.deepEqual(asked, [])
    await act(() => { b().on.click() })
    for (let i = 0; i < 100 && !player.current(); i++) await wait(10)
    assert.deepEqual(asked.filter(a => !a.startsWith("ws wss://songs.example")), [`audio ${audio}`])
    assert.equal(b().attributes["aria-pressed"], "true")
    await act(() => player.stop())
  }
  // Something else started while it loaded keeps playing.
  refLoad.forgetRefs(); asked.length = 0
  const host = await draw(dm(`nostr:${naddr(36787, "s")} ${MP3}`)), card = host.cls("msg-card")[0]
  await act(() => { buttons(card)[0].on.click(); buttons(host.cls("msg-audio")[0])[0].on.click() })
  for (let i = 0; i < 100 && !/My song/.test(card.text); i++) await wait(10)
  assert.match(card.text, /My song/)
  assert.deepEqual(asked.filter(a => a.startsWith("audio")), [`audio ${MP3}`])
})

test("play on a song the vault brings late, and no relay has, still plays it: one tap", async () => {
  relays.set("wss://empty.example", [])
  let answer // the vault answers when this is called
  const start = async () => {
    refLoad.forgetRefs(); asked.length = 0; vaultWith(song)
    const q = vault.feed.query, held = new Promise(r => { answer = r }); vault.feed.query = async f => { await held; return q(f) }
    setActionContext({ me: PK, session: { pubkey: PK }, vault, account: { relays: { read: ["wss://empty.example"], write: [] }, follows: [] } })
    const host = await draw(dm(`nostr:${naddr(36787, "s")} ${MP3}`)); assert.match(host.text, /Tap to load/); return host
  }
  const sounds = () => asked.filter(a => a.startsWith("audio")), tap = (host, ...more) => act(() => { buttons(host.cls("msg-card")[0])[0].on.click(); for (const f of more) f() })
  const until = async what => { for (let i = 0; i < 100 && !what(); i++) await wait(10); assert.ok(what()) }
  for (const late of [false, true]) { // while the relays are still being asked, and after they had nothing
    const host = await start()
    await tap(host); if (late) await until(() => /Not on your relays/.test(host.text))
    answer(); await until(() => player.current())
    assert.deepEqual(sounds(), ["audio https://music.example/s.mp3"], late ? "late" : "meanwhile")
    await act(() => player.stop())
  }
  // Not when something else was started, the chat was left, or its author is blocked.
  const { blocked } = (await load("/src/net/blocks.js")).getBlocks()
  for (const [name, want, meanwhile] of [["else", [`audio ${MP3}`], host => buttons(host.cls("msg-audio")[0])[0].on.click()], ["left", []], ["blocked", [], () => blocked.add(PK)]]) {
    const host = await start()
    await tap(host, ...(meanwhile ? [() => meanwhile(host)] : [])); await until(() => /Not on your relays/.test(host.text))
    if (name === "left") await clear()
    answer(); await wait(60)
    assert.deepEqual(sounds(), want, name); blocked.delete(PK); await act(() => player.stop())
  }
})

test("a custom emoji is a picture only when it is one of your own and this page already has it; else its name", async () => {
  const text = "hi :cat: :dog:", url = "https://emoji.example/cat.png", pics = h => h.cls("custom-emoji").length, tags = [...EMOJI, ["emoji", "dog", "https://emoji.example/dog.png"]]
  const all = async () => [pics(await draw(dm(text, { tags }))), pics(await draw(group(text, true, tags)))]
  assert.deepEqual(await all(), [0, 0])
  ownEmoji([{ title: "Mine", emoji: [{ code: "cat", url }] }])
  assert.deepEqual(await all(), [0, 0], "yours, but the picture isn't here yet")
  keepPicture("https://emoji.example/dog.png", { naturalWidth: 10, naturalHeight: 10 })
  assert.deepEqual(await all(), [0, 0], "here, but not one of yours")
  keepPicture(url, { naturalWidth: 32, naturalHeight: 32 })
  assert.deepEqual(await all(), [1, 1])
  const host = await draw(dm(text, { tags }))
  assert.equal(host.cls("custom-emoji")[0].localName, "canvas", "painted from the copy in memory, so there is no address to ask")
  assert.equal(host.text, "hi  :dog:")
  assert.equal(pics(await draw(dm(text, { tags: [["emoji", "cat", "https://other.example/cat.png"]] }))), 0, "someone else's picture under your emoji's name")
  assert.equal(pics(await draw(dm(text))), 0, "a message kept without its tags")
  assert.deepEqual(asked, [])
})

test("a name with a custom emoji in it asks for no picture, anywhere in Messages", async () => {
  const { putProfile } = await load("/src/net/profiles.js"), { PeerName, MissedNames } = await load("/src/components/DmPeer.jsx"), { GroupReplyQuote } = await load("/src/components/GroupReply.jsx")
  const url = "https://emoji.example/star.png", sk2 = generateSecretKey(), who = getPublicKey(sk2), mention = nip19.npubEncode(who)
  putProfile(finalizeEvent({ kind: 0, content: JSON.stringify({ name: "Ann :star:" }), tags: [["emoji", "star", url]], created_at: 1000 }, sk2))
  const names = () => [...views(`hi ${mention}`).slice(0, 4), h(PeerName, { id: who }), h(PeerName, { id: "room:" + [PK, who].sort().join(",") }), h(MissedNames, { missed: [who] }), h(DmReplyQuote, { parent: { id: "x", from: who, content: "hi" }, me: PK }), h(GroupReplyQuote, { parent: { id: "x", from: who, text: "hi" }, me: PK })]
  for (const v of names()) { const host = await draw(v); assert.match(host.text, /Ann :star:/); assert.equal(host.all(n => n.localName === "img").length, 0) }
  ownEmoji([{ title: "Mine", emoji: [{ code: "star", url }] }]); keepPicture(url, { naturalWidth: 9, naturalHeight: 9 })
  for (const v of names()) assert.equal((await draw(v)).cls("custom-emoji")[0]?.localName, "canvas")
  assert.deepEqual(asked, [])
  // The screens themselves: every name in Messages is MessageName, never the feed's AuthorName, which loads the picture.
  const dirs = ["components", "screens", "desktop/space"].map(d => new URL(`../src/${d}/`, import.meta.url))
  for (const d of dirs) for (const f of fs.readdirSync(d)) if (/^(Dm|Group|Message|Conversation|RoomMusic).*\.jsx$/.test(f)) assert.doesNotMatch(fs.readFileSync(new URL(f, d), "utf8"), /<AuthorName/, f)
})

test("the emoji tags a message is kept with: those its text uses, https only, and not without end", () => {
  const tags = [...EMOJI, ["emoji", "gone", "https://e.example/g.png"], ["emoji", "bad", "http://e.example/b.png"], ["p", PK]]
  assert.deepEqual(messageEmojiTags({ content: "a :cat: :bad:", tags }), EMOJI)
  assert.equal(messageEmojiTags({ content: "plain", tags }), null)
  assert.equal(messageEmojiTags({ content: ":cat:", tags: [["emoji", "cat", `https://e.example/${"a".repeat(3000)}`]] }), null)
  const many = Array.from({ length: 5000 }, (_, i) => ["emoji", `c${i}`, "https://e.example/x.png"])
  assert.ok(messageEmojiTags({ content: many.map(t => `:${t[1]}:`).join(""), tags: many }).length <= 50)
})

test("a list row, a quoted reply and a notification say what it is", async () => {
  for (const [t, want] of [[invoice(), "Lightning invoice"], [`lightning:${invoice()}`, "Lightning invoice"], [TOKEN, "Cashu token"], [`cashu:${TOKEN}`, "Cashu token"], [MP3, "Audio"], [lockedAs("audio/mpeg"), "Audio"], [`nostr:${naddr(36787, "s")}`, "Song"], [naddr(30054, "e"), "Podcast"], [`pay ${invoice()}, please`, "pay Lightning invoice, please"], [`cashuB${"o2Fteh".repeat(9000)}`, "Cashu token"]]) {
    assert.equal(messageLine(t), want)
    assert.ok((await draw(quoted(t))).text.endsWith(want))
  }
})

test("a file reads as the file whatever is typed around it: in the chat, in one line and copied", async () => {
  const { BubbleReactBar } = await load("/src/components/BubbleReact.jsx"), wrote = [], had = Object.getOwnPropertyDescriptor(globalThis, "navigator")
  Object.defineProperty(globalThis, "navigator", { configurable: true, value: { clipboard: { writeText: async s => { wrote.push(s) } } } })
  try {
    for (const [mime, word, cls] of [["image/jpeg", "Photo", "tap-image"], ["video/mp4", "Video", "tap-image"], ["audio/mpeg", "Audio", "msg-audio"], ["application/pdf", "File", "dm-photo-loading"]]) {
      const f = lockedAs(mime)
      for (const [a, b] of [["", ""], ["(", ")"], ["[", "]"], ["{", "}"], ["'", "'"], ["**", "**"], ["*", "*"], ["_", "_"], ["__", "__"], ["~~", "~~"], ["`", "`"], ["“", "”"], ["see\t", "\tthere"], ["", "."], ["", "]."], ["", "…"], ["", "|"], ["<", ">"], ["x", ""], ["", "/"], ["［", "］"], ["\u200b", "\u200b"], ["", "%"], ["", "&a=1"], ["", "="], ["", "#x"], ["nostr:", ""], ["@nostr:", ""], [`${TOKEN}`, ""], ["https://x.example/", ""], ["nostrvault://group?ref=", ""]]) {
        const t = `${a}${f}${b}`
        // Every form drawn for one kind of file, and as a stranger's; the brackets for the others.
        if (word === "Photo" || a === "[") for (const v of [dm(t, { images: false }), ...(a === "[" ? [dm(t), group(t), group(t, false)] : [])]) {
          const host = await draw(v)
          assert.equal(host.all(n => [cls, "dm-photo-loading", "dm-photo-failed"].some(c => String(n.attributes?.class ?? "").split(" ").includes(c))).length, 1, JSON.stringify([a, b, word]))
          assert.doesNotMatch(host.text, /nv-dm|eyJ/); assert.ok(host.all(n => n.localName === "a").every(n => [a, "#/feed?tag=x"].includes(n.attributes.href)), `no link holds it: ${JSON.stringify([a, b, host.all(n => n.localName === "a").map(n => n.attributes.href)])}`)
        }
        const line = s => s.replace(/\s+/g, " ").trim()
        assert.equal(messageLine(t), line(`${a === TOKEN ? "Cashu token" : a}${word}${b}`)); assert.equal(copyText(t), `${a}${word}${b}`)
      }
    }
    const t = `[${lockedAs("image/png")}] and ${MP3}`, host = await draw(h(BubbleReactBar, { chips: [], copyText: t, onClose() {} }))
    await click(buttons(host, "Copy")[0])
    assert.deepEqual(wrote, [`[Photo] and ${MP3}`], "the Copy button's own")
    // Never the file's own text, even in a form that can't be opened.
    for (const s of [lockedAs("image/png").replace("https", "http"), lockedAs("image/png").replace("https", "HTTPS")]) { assert.equal(messageLine(s), "Photo"); assert.equal((await draw(dm(s, { images: false }))).text, "Show photo from files.example") }
    for (const odd of [`http://f.example/a#nv-dm=${"e".repeat(60)}`, lockedAs("image/png").replace("https", "HTTPS"), `https://f.example/a#b#nv-dm=${"e".repeat(60)}`]) for (const s of [odd, `[${odd}]`]) {
      assert.doesNotMatch((await draw(dm(s))).text + messageLine(s) + copyText(s), /nv-dm|e{20}|eyJ/)
    }
  } finally { Object.defineProperty(globalThis, "navigator", had) }
})

test("the first 200 links in a message can be tapped; the rest are words, and no code or key shows", async () => {
  const tappable = host => host.all(n => n.localName === "a" || n.localName === "button").length
  for (const [one, word] of [[i => `https://x.example/${i}`, "x.example/399"], [i => `#tag${i}`, "#tag399"], [i => `${TOKEN}${i}`, "Cashu token"], [() => nip19.npubEncode(PK), "npub1"]]) {
    const host = await draw(dm(Array.from({ length: 400 }, (_, i) => one(i)).join(" ")))
    assert.equal(tappable(host), 200, word); assert.ok(host.text.includes(word), word)
  }
  const host = await draw(dm(`${"https://x.example/a ".repeat(200)}${lockedAs("application/pdf")} ${TOKEN}`))
  assert.doesNotMatch(host.text, /nv-dm|cashuA/)
  const cards = await draw(dm(`${Array.from({ length: 12 }, (_, i) => invoice({ at: 1000 + i })).join(" ")} ${Array.from({ length: 12 }, (_, i) => `https://a.example/${i}.mp3`).join(" ")}`))
  assert.equal(cards.cls("msg-invoice").length + cards.cls("msg-audio").length, 10)
  assert.equal(cards.all(n => n.localName === "a").length, 12, "an audio link past the cards is still a link")
  assert.doesNotMatch(cards.text, /lnbc/)
})

test("very long invoices, tokens and runs of emoji draw in time", async () => {
  const n = 32_000
  ownEmoji([{ title: "Mine", emoji: [{ code: "cat", url: EMOJI[0][2] }] }]); keepPicture(EMOJI[0][2], { naturalWidth: 32, naturalHeight: 32 })
  const long = {
    invoice: `lnbc10u1${"q".repeat(n)}`, digits: `lnbc${"1".repeat(n)}`, digits2: `lnbc${"12".repeat(n / 2)}`, starts: "lnbc1".repeat(n / 5), ln: "lntb1q".repeat(n / 6), prefix: "lightning:".repeat(n / 10),
    fields: `lnbc10u1${"q".repeat(n / 8)}${"dqq".repeat(n / 12)}`, invoices: Array.from({ length: 100 }, (_, i) => invoice({ at: 1000 + i })).join(" "),
    token: `cashuA${"e".repeat(n)}`, tokens: `${TOKEN} `.repeat(n / 104), cashu: "cashu:".repeat(n / 6), cashuA: "cashuA".repeat(n / 6),
    files: `[${lockedAs("application/pdf")}]`.repeat(100), mark: `https://a.example/x#nv-dm=${"_".repeat(n)}`, marks: "https://a#nv-dm=_".repeat(n / 16), https: "https://".repeat(n / 8),
    emoji: ":cat:".repeat(n / 5), colons: ":".repeat(n), codes: `:${"a".repeat(n)}`, unknown: ":dog:".repeat(n / 5), audio: `https://a.example/${"a".repeat(n)}.mp3`, dots: `https://a.example/${".mp3".repeat(n / 4)}?`, tags: "#a ".repeat(n / 3),
  }
  await draw(dm("warm up"))
  for (const [name, text] of Object.entries(long)) for (const v of views(text, EMOJI)) {
    let best = Infinity
    for (let i = 0; i < 3 && best >= 300; i++) { const t = performance.now(); await draw(v); best = Math.min(best, performance.now() - t) }
    assert.ok(best < 300, `${name}: ${Math.round(best)} ms`)
  }
  assert.ok((await draw(dm(long.emoji, { tags: EMOJI }))).cls("custom-emoji").length === 100)
  assert.deepEqual(asked, [])
})

// Last: the real screen looks its people's names up as it opens, which would count in a test after it.
test("a conversation offers Pay once it isn't a request: someone in your web, or anyone you wrote to", async () => {
  const { ConversationScreen } = await load("/src/screens/ConversationScreen.jsx"), dms = await load("/src/net/dms.js")
  // What the real screen measures and listens to.
  Object.assign(document, { documentElement: { clientHeight: 800 }, querySelector: () => null, querySelectorAll: () => [] })
  Object.assign(Node.prototype, { querySelector: () => null, querySelectorAll: () => [], getBoundingClientRect: () => ({ top: 0, height: 0 }), scrollIntoView() {}, focus() {} })
  globalThis.getComputedStyle ??= () => ({})
  const mine = generateSecretKey(), me = getPublicKey(mine), them = "b".repeat(64), text = invoice()
  // Kind 4 messages, "encrypted" as plain text: no signer is needed to open one here.
  const msg = (from, to, content, at) => ({ id: at.toString(16).padStart(64, "0"), kind: 4, pubkey: from, content, created_at: at, tags: [["p", to]] })
  const crypto = { decrypt04: async (_, c) => c, encrypt: async (_, c) => c, decrypt: async (_, c) => c }
  const pays = async (follows, msgs) => {
    const ctx = { me, session: { pubkey: me, method: "local" }, signer: {}, vault, account: { relays: { read: [], write: [] }, follows, mutes: [] } }
    dms.resetMessages(me)
    await dms.loadMessages(ctx, [], { crypto, chat: { query: async () => msgs, event: async () => ({ ok: true }) }, cache: false })
    const host = await draw(h(ConversationScreen, { ctx, peer: them }))
    assert.equal(host.cls("msg-invoice").length, 1)
    return buttons(host, "Pay").length
  }
  assert.equal(await pays([], [msg(them, me, text, 1000)]), 0, "a request")
  assert.equal(await pays([], [msg(them, me, text, 1000), msg(me, them, "hello", 1001)]), 1, "you answered")
  assert.equal(await pays([them], [msg(them, me, text, 1000)]), 1, "someone you follow")
})
