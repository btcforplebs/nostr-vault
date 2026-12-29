// Private messages that never showed (RESEARCH/NV_MESSAGES_MISSING_2026_12_27): a wrap is dated up to two days before it
// was sent, so a REQ asked again after a drop or a hidden tab goes back that far; an inbox read reaches what this browser
// had; and Messages says when a relay wants a sign-in. In memory: no network, throwaway keys.
import "./support/no-network.mjs"
import { draw } from "./support/screen.mjs"
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { LivePool, pool } from "../src/net/pool.js"
import { WRAP_WINDOW, reachBack } from "../src/net/wrap-window.js"
import { BACK_PAGES, readBack } from "../src/net/dm-read-back.js"
import { OVERLAP } from "../src/net/dm-page-end.js"
import { WATCH_SINCE } from "../src/net/dms.js"
import { AUTH_WAIT, authedSubscribe, forgetDeclinedAuth } from "../src/net/dm-read-auth.js"
const { AuthTrouble } = await import("../src/screens/MessagesScreen.jsx")
const { olderWords } = await import("../src/screens/MessagesOlder.jsx")
after(() => pool.destroy())

const now = () => Math.floor(Date.now() / 1000), tick = (ms = 30) => new Promise(r => setTimeout(r, ms))
const net = { open: new Set(), sent: [], stored: [] }
class FakeSocket {
  static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  constructor(url) { this.url = url; this.readyState = 0; setTimeout(() => { this.readyState = 1; net.open.add(this); this.onopen?.() }) }
  send(raw) {
    const [t, id, f] = JSON.parse(raw)
    if (t !== "REQ") return
    net.sent.push(f)
    setTimeout(() => { for (const e of net.stored) if (f.kinds.includes(e.kind) && e.created_at >= (f.since ?? 0)) this.onmessage?.({ data: JSON.stringify(["EVENT", id, e]) }); this.onmessage?.({ data: JSON.stringify(["EOSE", id]) }) })
  }
  close() { if (this.readyState >= 2) return; this.readyState = 3; net.open.delete(this); setTimeout(() => this.onclose?.({})) }
}
const ev = (kind, created_at, n) => ({ id: String(n).padStart(64, "0"), pubkey: "a".repeat(64), kind, created_at, tags: [["p", "c".repeat(64)]], content: "", sig: "b".repeat(128) })
const newPool = () => {
  net.open.clear(); net.sent = []; net.stored = []
  const p = new LivePool({ websocketImplementation: FakeSocket, verifyEvent: () => true, enableReconnect: true })
  let hidden = false
  p.isHidden = () => hidden; p.hiddenParkMs = 40; p.parkAgainMs = 40
  p.setHidden = h => { hidden = h; p.visibilityChanged() }
  return p
}

test("after a hidden tab or a drop, wraps dated up to two days back are still asked for and shown, each once", async () => {
  const p = newPool()
  try {
    const got = [], since = now() - WATCH_SINCE
    net.stored = [ev(1059, now() - 60, 1)]
    const sub = authedSubscribe(p, ["wss://r.example"], { kinds: [1059, 4], "#p": ["c".repeat(64)], since }, { onevent: e => got.push(Number(e.id)), authWait: AUTH_WAIT.other })
    await tick(60)
    p.setHidden(true); await tick(150)
    assert.equal(net.open.size, 0)
    net.stored.push(ev(1059, now() - 47 * 3600, 2)) // sent just now, dated 47 h back
    p.setHidden(false); await tick(80)
    assert.deepEqual(got, [1, 2])
    assert.ok(net.sent.at(-1).since <= now() - 2 * 86400)
    // The connection drops by itself: the same path.
    p.relays.get("wss://r.example/").reconnectAttempts = 1
    net.stored.push(ev(1059, now() - 30 * 3600, 3))
    p.setHidden(true); await tick(150); p.setHidden(false); await tick(80)
    assert.deepEqual(got, [1, 2, 3])
    sub.close()
  } finally { p.destroy() }
})

test("only REQs for wraps go back; a wrap dated ahead of us doesn't move it forward", () => {
  const f = [{ kinds: [1] }], plain = { lastEmitted: 5 }
  assert.equal(reachBack(plain, f), plain); assert.equal(plain.lastEmitted, 5)
  const s = reachBack({ lastEmitted: undefined }, [{ kinds: [1059, 4] }], () => 1_000_000)
  assert.equal(s.lastEmitted, undefined, "nothing came yet: the REQ's own since stays")
  s.lastEmitted = 900_000; s.lastEmitted = 800_000
  assert.equal(s.lastEmitted, 900_000 - WRAP_WINDOW)
  s.lastEmitted = 9_000_000
  assert.equal(s.lastEmitted, 1_000_000 - WRAP_WINDOW)
})

test("away for more messages than a relay sends at once: read back until what was already here", async () => {
  const all = Array.from({ length: 1300 }, (_, i) => ({ id: `e${i}`, created_at: 10_000 + i })), asks = []
  const relay = cap => async f => { asks.push(f); return all.filter(e => e.created_at <= (f.until ?? Infinity)).toReversed().slice(0, Math.min(cap, f.limit)) }
  const got = await readBack({ limit: 500 }, 10_200, relay(300))
  assert.ok(Math.min(...got.map(e => e.created_at)) <= 10_200)
  assert.equal(new Set(got.map(e => e.id)).size, got.length)
  asks.length = 0
  assert.equal((await readBack({ limit: 500 }, null, relay(300))).length, 300); assert.equal(asks.length, 1, "nothing held here: one ask, the rest as you scroll")
  asks.length = 0
  await readBack({ limit: 500 }, 11_250, relay(300)); assert.equal(asks.length, 1, "it reached what was here")
  // A relay that sends the same page whatever it is asked: it ends.
  let n = 0; const stuck = Array.from({ length: 80 }, (_, i) => ({ id: `s${i}`, created_at: 7 }))
  await readBack({ limit: 80 }, 1, async () => { n++; return stuck }); assert.ok(n <= 3)
  // More than a page in one second is stepped past: what is older still comes.
  const flood = [...Array.from({ length: 60 }, (_, i) => ({ id: `f${i}`, created_at: 5000 })), ...Array.from({ length: 20 }, (_, i) => ({ id: `o${i}`, created_at: 4900 - i }))]
  const cap50 = async f => flood.filter(e => e.created_at <= (f.until ?? Infinity)).slice(0, 50)
  assert.equal((await readBack({}, 1, cap50)).filter(e => e.id[0] === "o").length, 20)
  // A page that didn't come, or was cut, says so, and from where to go on.
  for (const bad of [() => Promise.reject(new Error("down")), async () => Object.assign([], { short: true })]) {
    let asked = 0
    const cut = await readBack({ limit: 500 }, 10_200, f => (asked++ ? bad() : relay(300)(f)))
    assert.equal(cut.short, true); assert.equal(cut.until, Math.min(...cut.map(e => e.created_at)) + 300 * OVERLAP)
  }
  assert.equal((await readBack({ limit: 500 }, 10_200, relay(300))).short, undefined)
  await assert.rejects(readBack({ limit: 5 }, 1, async () => { throw new Error("down") }))
})

test("Messages says which relay wants a sign-in, with Sign in now for a bunker account; older ones there aren't 'no answer'", async () => {
  forgetDeclinedAuth()
  const relay = { url: "wss://inbox.example/", connectionPromise: Promise.resolve(), subscribe(_, p) { const s = { close() {} }; setTimeout(() => p.onclose("auth-required: sign in")); return s } }
  const sub = authedSubscribe({ ensureRelay: async () => relay }, ["wss://inbox.example"], { kinds: [1059] }, { button: true, who: "me", sign: () => { throw new Error("never") } })
  await tick()
  const c = await draw(AuthTrouble, { refresh() {} })
  assert.match(c.text(), /inbox\.example asks you to sign in before it shows your messages/)
  assert.ok(c.button("Sign in now"))
  c.unmount(); sub.close(); forgetDeclinedAuth()
  const at = { busy: false, done: true, failed: ["wss://inbox.example/"] }
  assert.match(olderWords(at, { signIn: ["inbox.example"] }).text, /load once you sign in there/)
  assert.match(olderWords(at).text, /didn't answer/)
})
