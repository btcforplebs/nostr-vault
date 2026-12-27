// Messages search past the newest 500 (search audit 2026-12-25, finding 5): older messages are read while someone
// searches, from where each relay stopped, and the page says when some aren't loaded. Throwaway keys, fake relays.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { getMessages, loadMessages, resetMessages, OPEN_LIMIT } from "../src/net/dms.js"
import { AUTO_PAGES, forgetOlder, loadOlder, movedOn, olderState, relayPage } from "../src/net/dm-older.js"
import { searchChats } from "../src/net/dm-search.js"

const A = generateSecretKey(), B = generateSecretKey(), ME = getPublicKey(A), PEER = getPublicKey(B)
// Legacy messages: one signer call each, and their text is the ciphertext, so 1,400 are cheap to make.
const msg = (i, at) => ({ id: i.toString(16).padStart(64, "0"), kind: 4, pubkey: PEER, created_at: at, content: `message ${i}`, tags: [["p", ME]], sig: "" })
const crypto = { decrypt: async (p, c) => c, decrypt04: async (p, c) => c, encrypt: async (p, c) => c }
const ctx = (method = "nip07") => ({ session: { pubkey: ME, method }, signer: {}, vault: {}, account: { relays: { read: [], write: [] } } })
const chat = () => ({ async query() { return [] }, async event() { return { ok: true } } })
const answer = (evs, f) => evs.filter(e => f.kinds.includes(e.kind) && (!f.authors || f.authors.includes(e.pubkey)) && (!f["#p"] || e.tags.some(t => f["#p"].includes(t[1]))) && (f.until == null || e.created_at <= f.until) && (f.since == null || e.created_at >= f.since))
  .sort((a, b) => b.created_at - a.created_at).slice(0, f.limit)
const URL1 = "wss://one.example", URL2 = "wss://two.example"

async function first(evs, method, urls = [URL1]) {
  resetMessages(ME); forgetOlder()
  await loadMessages(ctx(method), urls, { crypto, chat: chat(), cache: false, query: async (u, f) => answer(evs, f) })
}

test("a message far past the first load is found while searching, read on from where the relay stopped", async () => {
  const evs = Array.from({ length: 1400 }, (_, i) => msg(i + 1, 100_000 + i))
  await first(evs)
  assert.equal(getMessages().messages.size, 200)
  const words = "message 7", hits = () => [...getMessages().messages.values()].filter(m => m.content === words).length
  assert.equal(hits(), 0)
  const asks = []
  await loadOlder(ctx(), [URL1], { crypto, chat: chat(), page: async (url, f) => { asks.push(f); return { evs: answer(evs, f), ok: true } } })
  assert.equal(getMessages().messages.size, 1400)
  assert.equal(hits(), 1)
  assert.equal(searchChats([{ peer: PEER }], getMessages().messages, words, () => "").length, 1)
  assert.deepEqual(olderState(ME), { busy: false, done: true, failed: [] })
  assert.equal(asks[0].until, 101_220, "from the end of what the first load had, less the overlap (dm-page-end.js), not from the top again")
  assert.equal(JSON.stringify(asks).includes(words), false)
  const n = asks.length
  await loadOlder(ctx(), [URL1], { crypto, chat: chat(), page: async (url, f) => { asks.push(f); return { evs: [], ok: true } } })
  assert.equal(asks.length, n, "all read: another search asks nothing")
})

test("clearing the search stops it, and the next search goes on from there", async () => {
  const evs = Array.from({ length: 1400 }, (_, i) => msg(i + 1, 100_000 + i))
  await first(evs)
  let want = true
  const page = async (url, f) => { want = false; return { evs: answer(evs, f), ok: true } }
  await loadOlder(ctx(), [URL1], { crypto, chat: chat(), page, wanted: () => want })
  const had = getMessages().messages.size
  assert.ok(had > 200 && had < 1400, `${had}`)
  assert.equal(olderState(ME).done, false)
  want = true
  await loadOlder(ctx(), [URL1], { crypto, chat: chat(), page: async (url, f) => ({ evs: answer(evs, f), ok: true }) })
  assert.equal(getMessages().messages.size, 1400)
})

test("a relay that doesn't answer is named, holds nothing up, and is asked again on Try again only", async () => {
  const evs = Array.from({ length: 300 }, (_, i) => msg(i + 1, 100_000 + i))
  await first(evs, "nip07", [URL1, URL2])
  let down = true, asked2 = 0
  const page = async (url, f) => { if (url !== URL2) return { evs: answer(evs, f), ok: true }; asked2++; return down ? { evs: [], ok: false } : { evs: [], ok: true } }
  const go = o => loadOlder(ctx(), [URL1, URL2], { crypto, chat: chat(), page, ...o })
  await go()
  assert.equal(getMessages().messages.size, 300)
  assert.deepEqual(olderState(ME), { busy: false, done: true, failed: [URL2] })
  const n = asked2
  await go(); assert.equal(asked2, n)
  down = false
  await go({ retry: true })
  assert.deepEqual(olderState(ME), { busy: false, done: true, failed: [] })
})

test("a bunker opens one lot per tap", async () => {
  const evs = Array.from({ length: 400 }, (_, i) => msg(i + 1, 100_000 + i))
  await first(evs, "nip46")
  const lot = OPEN_LIMIT.nip46
  assert.equal(getMessages().messages.size, lot)
  let asked = 0
  const slow = { ...crypto, decrypt04: async (p, c) => { asked++; return c } }
  const go = () => loadOlder(ctx("nip46"), [URL1], { crypto: slow, chat: chat(), page: async (url, f) => ({ evs: answer(evs, f), ok: true }) })
  await go(); assert.equal(asked, lot)
  await go(); assert.equal(asked, lot * 2)
})

test("this browser's own copies come first, and work with no relay at all", async () => {
  resetMessages(ME); forgetOlder()
  await loadMessages(ctx(), [], { crypto, chat: chat(), cache: false })
  const kept = []
  const store = { async query(f) { kept.push(f); return [] }, async event() { return { ok: true } } }
  await loadOlder(ctx(), [], { crypto, chat: store, page: async () => assert.fail("no relay to ask") })
  assert.deepEqual([kept[0].kinds, kept[0].limit], [[1059], 1000])
  assert.equal(olderState(ME).done, true)
})

test("a page moves an ask on: past its oldest, past a full second, or to its end", () => {
  const ask = { filter: { limit: 2 }, until: 50, done: false }, at = (...t) => t.map(created_at => ({ created_at }))
  assert.equal(movedOn(ask, at(50, 40)).until, 40)
  assert.equal(movedOn(ask, at(50, 50)).until, 49)
  assert.equal(movedOn(ask, at(50)).done, true)
  assert.equal(movedOn(ask, []).done, true)
  assert.ok(AUTO_PAGES >= 10)
})

/** A relay as dm-read-auth.js drives one: `run(sub)` plays its answer. */
const fakeNet = run => ({ relays: null, close() {}, ensureRelay: async url => ({ url, connectionPromise: {}, subscribe: (fs, o) => { const sub = { close() {} }; setTimeout(() => run(o), 0); return sub } }) })
test("only a relay's own end counts as answered: a lost connection, a time-out and most refusals don't", async () => {
  const f = { kinds: [4], limit: 2 }, sign = async () => { throw new Error("no") }, e = finalizeEvent({ kind: 4, content: "x", tags: [], created_at: 5 }, B)
  const ask = (run, o) => relayPage(fakeNet(run), URL1, f, { sign, maxWait: 200, ...o })
  const good = await ask(o => { o.onevent(e); o.oneose() })
  assert.deepEqual([good.ok, good.evs.length], [true, 1])
  assert.equal((await ask(o => o.oneose())).ok, true, "nothing more is an answer")
  assert.equal((await ask(o => o.onclose("blocked: no"))).ok, true, "it has no legacy messages to give")
  assert.equal((await ask(o => { o.onevent(e); o.onclose("blocked: no") })).ok, false, "stopped halfway")
  assert.equal((await ask(o => o.onclose("error: busy"))).ok, false)
  for (const other of [{ kinds: [1059], limit: 2 }, { ...f, until: 9 }]) assert.equal((await relayPage(fakeNet(o => o.onclose("blocked: no")), URL1, other, { sign, maxWait: 200 })).ok, false, "the wraps, or a later page")
  assert.equal((await ask(o => setTimeout(() => o.oneose(), 220))).ok, false)
  assert.equal((await relayPage({ ensureRelay: async () => { throw new Error("down") } }, URL1, f, { sign, maxWait: 200 })).ok, false)
})

test("what the page says about it", async () => {
  const { olderWords } = await import("../src/screens/MessagesOlder.jsx")
  const s = { busy: false, done: false, failed: [] }
  assert.match(olderWords({ ...s, busy: true }).text, /^Loading older messages/)
  assert.deepEqual(olderWords(s), { text: "Some older messages aren't loaded yet.", button: "Load older messages" })
  assert.match(olderWords({ ...s, done: true, failed: [URL2] }).text, /two\.example didn't answer/)
  assert.match(olderWords(s, { online: false }).text, /offline/)
  assert.equal(olderWords({ ...s, done: true }), null)
  const older = readFileSync(new URL("../src/net/dm-older.js", import.meta.url), "utf8").replace(/\/\/.*$|\/\*[\s\S]*?\*\//gm, "")
  assert.doesNotMatch(older, /query:|search|words/, "what is typed never reaches the code that asks relays")
  assert.match(readFileSync(new URL("../src/screens/MessagesScreen.jsx", import.meta.url), "utf8"), /useOlderMessages\(ctx, searching && !!query\.trim\(\) && !groupsTab, loaded && !syncing\)/, "it is told that something is typed, not what")
})
