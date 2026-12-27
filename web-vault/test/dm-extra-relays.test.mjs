// Extra relays for messages (net/dm-extra-relays.js, rule: PLANS/NV_EXTRA_RELAYS_RULE_2026_12_27.md): which are asked,
// what stops them, what is kept, when. Played relays and throwaway keys only.
import "./support/no-network.mjs"
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"

const hex = c => c.repeat(64), ME = hex("c"), OTHER = hex("d")
class Store { m = new Map(); get length() { return this.m.size } key(i) { return [...this.m.keys()][i] ?? null } getItem(k) { return this.m.get(k) ?? null } setItem(k, v) { this.m.set(k, String(v)) } removeItem(k) { this.m.delete(k) } }
globalThis.localStorage = new Store()
const { pool, DEFAULT_RELAYS } = await import("../src/net/pool.js")
const { pickExtra, checkExtraRelays, forgetRest, neverHosts, keepMessages, neverStored, whoToKeep, listedRelays, PER_ACCOUNT } = await import("../src/net/dm-extra-relays.js")
const { WELL_KNOWN, setWellKnown, wellKnownOn, onWellKnown } = await import("../src/net/dm-extra-switch.js")
const { extraState, SKIP_DEAD, SKIP_SIGN_IN } = await import("../src/net/dm-extra-state.js")
const { overStrangers, STRANGERS, UNSURE } = await import("../src/net/dm-extra-kept.js")
const { accountKeys, storeNames } = await import("../src/haven/vault.js")
const { startExtraChecks } = await import("../src/net/dm-extra-loop.js")
after(() => pool.destroy())
const tick = (ms = 5) => new Promise(r => setTimeout(r, ms))

const NOW = 1_800_000_000, sess = pubkey => ({ method: "nip07", pubkey })
beforeEach(() => {
  localStorage.m.clear(); setWellKnown(false); forgetRest(); pool.setNeverConnect([])
  localStorage.setItem("nv-session", JSON.stringify(sess(ME))); localStorage.setItem("nv-accounts", JSON.stringify([sess(ME)]))
})
const list = (kind, tags, pubkey = ME) => ({ id: hex("1"), kind, pubkey, created_at: 5, tags, content: "" })
const OWN = [list(10002, [["r", "wss://read.example", "read"], ["r", "wss://w1.example", "write"], ["r", "wss://nos.lol", "write"]]), list(10006, [])]
/** One check. `reads`: what each relay does, by url. -> the reads asked for. */
async function check({ own = OWN, reads = {}, accounts = [ME], at = NOW, stores = {}, asked = [], signal, inbox = [...DEFAULT_RELAYS, "wss://read.example"], ask, wait } = {}) {
  const ctx = { session: sess(ME), signer: {}, vault: { outbox: { query: async () => own } } }
  const calls = []
  const res = await checkExtraRelays(ctx, {
    signal, clock: () => at * 1000, accounts, storeOf: pk => ({ query: async () => stores[pk] ?? [] }), inbox: async () => inbox, chat: { query: async () => [] }, kept: {}, here: "", locks: null,
    ask: ask ?? (async (url, f) => { asked.push([url, f]); return [] }),
    read: async (url, me, o) => {
      calls.push({ url, me, o })
      const stopped = () => Object.assign(new Error("left"), { why: "stopped" })
      if (o.signal?.aborted || !o.mayAsk()) throw stopped()
      if (wait) await Promise.race([wait, new Promise((_, no) => o.signal?.addEventListener("abort", () => no(stopped())))])
      if (reads[url]) throw Object.assign(new Error("no"), { why: reads[url] })
      for (const kind of [1059, 4]) if (reads[url + kind] !== "not done") o.setMark(kind, { through: at, at, top: 0, until: 0 })
    },
  })
  return { calls, urls: calls.map(c => c.url), res, asked }
}

test("the switch: off unless a 1 was saved, and off at once even when it can't be", () => {
  assert.equal(wellKnownOn(), false)
  for (const v of ["0", "true", "", "{"]) { localStorage.setItem("nv-well-known-relays", v); assert.equal(wellKnownOn(), false) }
  assert.equal(wellKnownOn({ getItem() { throw new Error("no") } }), false)
  assert.equal(setWellKnown(true, { setItem() { throw new Error("full") }, getItem: () => null }), false)
  assert.equal(setWellKnown(true), true); assert.equal(wellKnownOn(), true)
  const heard = []; const off = onWellKnown(on => heard.push(on))
  assert.equal(setWellKnown(false, { removeItem() { throw new Error("no") }, getItem: () => "1" }), false)
  assert.equal(wellKnownOn(), false); assert.deepEqual(heard, [false]); off()
})

test("own lists first: 10050, 10002 read, 10002 write, less what the inbox reads", () => {
  const own = listedRelays(list(10050, [["relay", "wss://dm.example"]]), list(10002, [["r", "wss://w.example", "write"], ["r", "wss://both.example"], ["r", "wss://in.example/", "read"]]))
  assert.deepEqual(own, ["wss://dm.example", "wss://both.example", "wss://in.example/", "wss://w.example"])
  const got = pickExtra({ own, wellKnown: WELL_KNOWN, reading: ["wss://IN.example"] })
  assert.deepEqual(got.map(p => p.url), ["wss://dm.example", "wss://both.example", "wss://w.example", ...WELL_KNOWN.slice(0, 3)])
  assert.equal(got.length, PER_ACCOUNT)
  assert.deepEqual(got.map(p => p.own), [true, true, true, false, false, false])
})

test("never one that isn't public, is this site, is on Never Connect, left out or on hold", () => {
  const bad = ["ws://plain.example", "wss://localhost", "wss://192.168.1.4", "wss://nas.local", "wss://x.onion", "wss://npub1.fips", "wss://10.0.0.1:4848", "wss://me.example", "wss://never.example/path", "wss://skip.example", "wss://hold.example", "nonsense"]
  assert.deepEqual(pickExtra({ own: [...bad, "wss://ok.example"], never: new Set(["never.example"]), here: "me.example", skipped: u => u.includes("skip"), onHold: u => u.includes("hold") }).map(p => p.url), ["wss://ok.example"])
})

test("switch off: only the person's own relays, a dead or well-known one on their list included", async () => {
  const { urls } = await check()
  assert.deepEqual(urls, ["wss://w1.example", "wss://nos.lol"])
})

test("switch on: the well-known fill it up, after the own ones", async () => {
  setWellKnown(true)
  const { urls } = await check()
  assert.deepEqual(urls, ["wss://w1.example", "wss://nos.lol", "wss://relay.nos.social", "wss://relay.ditto.pub", "wss://nostr.bitcoiner.social", "wss://nostr.mom"])
})

test("switched off mid-check: the well-known stop at once, the own ones go on", async () => {
  setWellKnown(true)
  let done
  const running = check({ wait: new Promise(r => { done = r }) })
  await tick(); setWellKnown(false); await tick(); done()
  const { calls } = await running
  const st = extraState(ME)
  for (const { url, o } of calls) {
    const own = ["wss://w1.example", "wss://nos.lol"].includes(url)
    assert.equal(!!o.signal?.aborted, !own, url); assert.equal(o.mayAsk(), own, url); assert.equal(st.read(url, 1059).at, own ? NOW : 0, url); assert.equal(st.skipped(url, NOW), false)
  }
})

test("read to the end: not asked again for an hour, reload or not; then asked again", async () => {
  await check()
  assert.deepEqual((await check({ at: NOW + 3000 })).urls, [])
  forgetRest() // a reload
  assert.deepEqual((await check({ at: NOW + 3000 })).urls, [])
  assert.equal((await check({ at: NOW + 3601 })).urls.length, 2) // counted from the read, not from the look at +3000
  setWellKnown(true)
  assert.equal((await check({ at: NOW + 3700 })).urls.length, 4) // switched on: those are due at once
})

test("a relay counts as read only once both kinds were read to the end", async () => {
  const one = "wss://w1.example", all = (await check()).urls; forgetRest(); localStorage.removeItem(`nv-extra-relays:${ME}`)
  await check({ reads: { [`${one}4`]: "not done" } })
  forgetRest(); assert.deepEqual((await check({ at: NOW + 60 })).urls, [one]); assert.ok(all.length > 1)
  forgetRest(); assert.deepEqual((await check({ at: NOW + 120 })).urls, [])
})
test("left out: a sign-in wish a week, dead a day; not when all failed, nor when it was this browser", async () => {
  const st = () => extraState(ME)
  await check({ reads: { "wss://w1.example": "sign-in" } })
  assert.ok(st().skipped("wss://w1.example", NOW + SKIP_SIGN_IN - 1)); assert.ok(!st().skipped("wss://w1.example", NOW + SKIP_SIGN_IN))
  localStorage.removeItem(`nv-extra-relays:${ME}`); forgetRest()
  await check({ reads: { "wss://w1.example": "relay" } })
  assert.ok(st().skipped("wss://w1.example", NOW + SKIP_DEAD - 1)); assert.ok(!st().skipped("wss://w1.example", NOW + SKIP_DEAD))
  localStorage.removeItem(`nv-extra-relays:${ME}`); forgetRest()
  await check({ reads: { "wss://w1.example": "relay", "wss://nos.lol": "relay" } })
  assert.ok(!st().skipped("wss://w1.example", NOW))
  await check({ reads: { "wss://w1.example": "store" } })
  assert.ok(!st().skipped("wss://w1.example", NOW))
})

test("Never Connect on any account counts for all of them, from its own store or the copy kept here", async () => {
  const accounts = [ME, OTHER]
  assert.deepEqual((await check({ accounts, stores: { [OTHER]: [list(10006, [["relay", "wss://nos.lol/x"]], OTHER)] } })).urls, ["wss://w1.example"])
  forgetRest(); localStorage.removeItem(`nv-extra-relays:${ME}`)
  localStorage.setItem(`nv-never-connect:${OTHER}`, JSON.stringify(["wss://w1.example"]))
  assert.deepEqual((await check({ accounts, stores: { [OTHER]: [list(10006, [], OTHER)] } })).urls, ["wss://nos.lol"])
})

test("no list to be found: each account is asked about on its own; nobody answered: nobody is asked for messages", async () => {
  const r = await check({ accounts: [ME, OTHER] })
  assert.equal(r.urls.length, 2)
  assert.ok(r.asked.length && r.asked.every(([, f]) => f.authors.length === 1 && f.authors[0] === OTHER))
  forgetRest(); localStorage.m.delete(`nv-extra-relays:${ME}`)
  localStorage.setItem("nv-accounts", JSON.stringify([sess(ME), sess(OTHER)]))
  assert.deepEqual((await check({ accounts: [ME, OTHER], ask: async () => { throw new Error("down") } })).urls, [])
  // Every seed relay said there is none: believed for a day.
  await check({ accounts: [ME, OTHER] }); forgetRest()
  assert.equal((await check({ accounts: [ME, OTHER], at: NOW + 4000 })).asked.length, 0)
  forgetRest()
  assert.ok((await check({ accounts: [ME, OTHER], at: NOW + 90_000 })).asked.length > 0)
})

test("a relay put on Never Connect while it is read gets no further ask", async () => {
  let done
  const running = check({ wait: new Promise(r => { done = r }) }); await tick()
  pool.setNeverConnect(["wss://w1.example"]); done()
  const { calls } = await running
  assert.equal(calls.find(c => c.url === "wss://w1.example").o.mayAsk(), false)
})

test("off the screen: nothing is asked, nothing left out", async () => {
  const gone = new AbortController(); gone.abort()
  assert.deepEqual((await check({ signal: gone.signal })).urls, [])
})

test("a signed-out account's marks are not written again, and go with its keys", async () => {
  await check()
  assert.ok(accountKeys(ME, localStorage).includes(`nv-extra-relays:${ME}`))
  localStorage.setItem("nv-session", JSON.stringify(sess(OTHER))); localStorage.removeItem(`nv-extra-relays:${ME}`)
  extraState(ME).setRead("wss://a.example", 1059, { through: 1, at: 1, top: 0, until: 0 })
  assert.equal(localStorage.getItem(`nv-extra-relays:${ME}`), null)
  assert.ok((await storeNames(ME, {})).includes(`haven:${ME}:extradms`))
})

test("what counts as kept", async () => {
  const sk = generateSecretKey(), ev = (kind, o = {}) => finalizeEvent({ kind, created_at: NOW, tags: [["p", ME]], content: "x", ...o }, sk)
  const wrap = ev(1059), old = ev(4), shown = []
  const run = (evs, answer, kept = { add: async () => {} }) => { shown.length = 0; const sent = []; return keepMessages(evs, { chat: { event: async e => { sent.push(e.id); return answer(e) } }, kept, trusted: () => true, now: NOW, show: e => shown.push(...e.map(x => x.id)) }).then(all => ({ all, sent })) }
  assert.equal((await run([wrap, old], () => ({ ok: true }))).all, true); assert.deepEqual(shown, [wrap.id, old.id])
  for (const message of ["blocked: this event has been deleted", "duplicate: have it"]) assert.equal((await run([wrap], () => ({ ok: false, message }))).all, true, message)
  for (const message of ["error: disk full", "rate-limited: slow", "auth-required: x", ""]) assert.equal((await run([wrap], () => ({ ok: false, message }))).all, false, message)
  assert.equal((await run([old], () => ({ ok: true }), { add: async () => { throw new Error("quota") } })).all, false); assert.deepEqual(shown, [])
  // One that failed doesn't stop the rest.
  const two = ev(1059, { content: "y" }), r = await run([wrap, two], e => (e === wrap ? null : { ok: true }))
  assert.equal(r.all, false); assert.equal(r.sent.length, 2); assert.deepEqual(shown, [two.id])
  // What the stores can never take blocks nothing.
  const never = [ev(1059, { content: "é".repeat(33_000) }), ev(4, { tags: [["p", ME], ["x", "z".repeat(65_536)]] }), ev(1059, { tags: [["p", ME], Array(256).fill("a")] }), ev(1059, { created_at: NOW + 700 })]
  assert.ok(never.every(e => neverStored(e, NOW)) && !neverStored(ev(1059, { content: "z".repeat(65_535), created_at: NOW + 500 }), NOW))
  const none = await run(never, () => ({ ok: false, message: "error: too long" })); assert.equal(none.all, true); assert.equal(none.sent.length, 0)
})

test("strangers' old-style messages have a limit; nobody you trust is ever dropped", () => {
  const row = (i, o = {}) => ({ id: `${i}`, from: "s", at: i, saved: NOW, size: 10, ...o })
  const friend = pk => pk === "f"
  const rows = [...Array.from({ length: STRANGERS.messages + 3 }, (_, i) => row(i)), ...Array.from({ length: 900 }, (_, i) => row(`f${i}`, { from: "f", saved: 1 }))]
  assert.deepEqual(overStrangers(rows, friend, NOW).sort(), ["0", "1", "2"])
  assert.deepEqual(overStrangers([row(1, { size: STRANGERS.bytes }), row(2)], friend, NOW), ["1"])
  assert.deepEqual(overStrangers([row(1, { saved: NOW - STRANGERS.seconds - 1 })], friend, NOW), ["1"])
})

test("when: at open, back on screen, switched on; hidden stops it", async () => {
  const doc = Object.assign(new EventTarget(), { visibilityState: "visible" }), runs = []
  const show = v => { doc.visibilityState = v; doc.dispatchEvent(new Event("visibilitychange")) }
  const stop = startExtraChecks(({ signal }) => new Promise(r => { runs.push(signal); signal.addEventListener("abort", r) }), { doc, startMs: 10 })
  await tick(2); assert.equal(runs.length, 0)
  await tick(20); assert.equal(runs.length, 1)
  show("hidden"); await tick(20); assert.ok(runs[0].aborted); assert.equal(runs.length, 1)
  setWellKnown(true); await tick(20); assert.equal(runs.length, 1) // off screen: at the next return
  show("visible"); await tick(20); assert.equal(runs.length, 2)
  stop(); assert.ok(runs[1].aborted); setWellKnown(true); show("visible"); await tick(20); assert.equal(runs.length, 2)
})

test("people the account wrote to are no strangers; until every message is open, only a flood is cut", async () => {
  const msg = (from, peer) => [from + peer, { from, peer }], blocked = new Set(["blocked"]), trusted = new Set(["friend", "blocked"]), written = new Set(["by kind 4"])
  const messages = { pubkey: ME, loaded: true, more: 0, trouble: "", messages: new Map([msg(ME, "answered"), msg("stranger", "stranger"), msg(ME, "blocked")]) }
  const who = o => whoToKeep(ME, { trusted, blocked, written, messages: { ...messages, ...o } })
  assert.deepEqual([ME, "friend", "answered", "by kind 4", "stranger", "blocked"].map(who().trusted), [true, true, true, true, false, false])
  assert.equal(who().sure, true)
  assert.equal(whoToKeep(ME, { trusted, blocked, written, messages, opening: true }).sure, false, "a load still runs")
  for (const o of [{ loaded: false }, { more: 3 }, { trouble: "x" }, { pubkey: "other" }]) assert.equal(who(o).sure, false)
  assert.equal(who({ pubkey: "other" }).trusted("answered"), false, "another account's messages say nothing")
  const rows = Array.from({ length: UNSURE.messages + 2 }, (_, i) => ({ id: `${i}`, from: "s", at: i, saved: NOW - 91 * 86400, size: 10 }))
  assert.deepEqual(overStrangers(rows, () => false, NOW, UNSURE).sort(), ["0", "1"])
  // The check hands both on with every page.
  const adds = [], sk = generateSecretKey(), old = finalizeEvent({ kind: 4, created_at: NOW, tags: [["p", ME]], content: "x" }, sk)
  await keepMessages([old], { chat: {}, kept: { add: async (evs, o) => { adds.push(o) } }, ...who({ more: 1 }), now: NOW, show() {} })
  assert.equal(adds[0].sure, false); assert.equal(adds[0].trusted("answered"), true)
})
