// The per-relay status store the Relays page reads (W-O8, RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §4): state,
// connected-since, last error, connect speed, sign-in state and a 100-line log, fed from the pool, DM sign-ins and
// list saves.
import test from "node:test"
import assert from "node:assert/strict"
import { LivePool } from "../src/net/pool.js"
import { sendList } from "../src/net/list-edit.js"
import { authedSubscribe } from "../src/net/dm-read-auth.js"
import {
  getRelayStatus, getRelayStatuses, subscribe, resetRelayStatus, LOG_MAX, LOG_FOLD, TEXT_MAX, addLogLine,
  relayConnecting, relayConnected, relayClosed, relayFailed, relayNotice, relayClosedReq, relaySignIn, relaySkipped,
} from "../src/net/relay-status.js"

const tick = () => new Promise(r => setTimeout(r, 0))
const A = "wss://a.example", B = "wss://b.example"
const texts = url => getRelayStatus(url).log.map(l => l.text)

// An in-memory relay. `script(url)` says what it does: { fail } refuses the socket, { notice } sends a NOTICE on open,
// { closed } answers every REQ with CLOSED and that reason, { auth } sends that AUTH challenge on open.
let script = () => ({})
class FakeSocket {
  static CONNECTING = 0; static OPEN = 1; static CLOSING = 2; static CLOSED = 3
  constructor(url) {
    this.url = url.replace(/\/$/, ""); this.readyState = 0
    const s = script(this.url)
    setTimeout(() => {
      if (s.fail) { this.readyState = 3; this.onerror?.({}); return }
      this.readyState = 1; this.onopen?.()
      if (s.notice) this.onmessage?.({ data: JSON.stringify(["NOTICE", s.notice]) })
      if (s.auth) this.onmessage?.({ data: JSON.stringify(["AUTH", s.auth]) })
    })
  }
  send(raw) {
    const [type, id, ev] = JSON.parse(raw)
    const s = script(this.url)
    if (type === "REQ") setTimeout(() => this.onmessage?.({ data: JSON.stringify(s.closed ? ["CLOSED", id, s.closed] : ["EOSE", id]) }))
    if (type === "AUTH") setTimeout(() => this.onmessage?.({ data: JSON.stringify(["OK", id.id, !s.refuseAuth, s.refuseAuth ? "restricted: no" : ""]) }))
    void ev
  }
  close() { this.readyState = 3; this.onclose?.({}) }
}
const newPool = () => new LivePool({ websocketImplementation: FakeSocket })

test("a relay's state moves connecting -> online with its connect time, then offline on close", async () => {
  resetRelayStatus()
  const pool = newPool()
  try {
    const p = pool.ensureRelay(A)
    assert.equal(getRelayStatus(A).state, "connecting")
    await p
    const s = getRelayStatus(A)
    assert.equal(s.state, "online")
    assert.ok(Number.isInteger(s.speedMs) && s.speedMs >= 0)
    assert.ok(s.since <= Date.now())
    pool.close([A])
    assert.equal(getRelayStatus(A).state, "offline")
    assert.equal(getRelayStatus(A).since, null)
    assert.match(texts(A).at(-1), /^Closed: closed by the app/)
  } finally { pool.destroy() }
})

test("a failed connect is the last error and a cool-down, and the next open is logged as skipped", async () => {
  resetRelayStatus()
  script = url => url === B ? { fail: true } : {}
  const pool = newPool()
  try {
    await assert.rejects(pool.ensureRelay(B))
    await tick()
    const s = getRelayStatus(B)
    assert.equal(s.state, "cooling")
    assert.ok(s.lastError)
    assert.ok(s.coolUntil > Date.now())
    await assert.rejects(pool.ensureRelay(B))
    assert.ok(texts(B).some(t => t.startsWith("Skipped: its last connect failed")))
  } finally { pool.destroy(); script = () => ({}) }
})

test("a NOTICE and a relay's CLOSED reason reach the log; our own close of a REQ does not", async () => {
  resetRelayStatus()
  script = url => url === A ? { notice: "slow down", closed: "rate-limited: too many" } : {}
  const pool = newPool()
  try {
    const relay = await pool.ensureRelay(A)
    await tick()
    assert.ok(texts(A).includes("Notice: slow down"))
    await new Promise(resolve => relay.subscribe([{ kinds: [1] }], { onclose: resolve }))
    assert.ok(texts(A).includes("Request closed: rate-limited: too many"))
    script = () => ({})
    const before = texts(A).length
    const sub = relay.subscribe([{ kinds: [1] }], {})
    sub.close("found")
    sub.close("again")
    assert.equal(texts(A).length, before)
  } finally { pool.destroy(); script = () => ({}) }
})

test("auth-required marks the relay as asking to sign in; a DM sign-in moves it to signed in", async () => {
  resetRelayStatus()
  let authedOnce = false
  script = url => url === A ? { auth: "chal", closed: authedOnce ? null : "auth-required: who are you" } : {}
  const pool = newPool()
  try {
    await new Promise(resolve => {
      const sub = authedSubscribe(pool, [A], { kinds: [1059] }, {
        sign: async (_url, t) => { authedOnce = true; return { ...t, id: "a".repeat(64), pubkey: "b".repeat(64), sig: "c".repeat(128) } },
        oneose: () => { sub.close(); resolve() },
      })
    })
    const s = getRelayStatus(A)
    assert.equal(s.signIn, "signed-in")
    assert.ok(texts(A).includes("Asked to sign in: messages"))
    assert.ok(texts(A).includes("Signed in"))
  } finally { pool.destroy(); script = () => ({}) }
})

test("a sign-in the relay refuses, or the signer won't sign, is said so", async () => {
  resetRelayStatus()
  script = url => ({ auth: "chal", closed: "auth-required: x", refuseAuth: url === A })
  const pool = newPool()
  try {
    const run = (url, sign) => new Promise(resolve => {
      authedSubscribe(pool, [url], { kinds: [1059] }, { sign, onclose: resolve })
    })
    await run(A, async (_u, t) => ({ ...t, id: "a".repeat(64), pubkey: "b".repeat(64), sig: "c".repeat(128) }))
    assert.equal(getRelayStatus(A).signIn, "refused")
    assert.ok(getRelayStatus(A).lastError)
    await run(B, async () => { throw new Error("no") })
    assert.equal(getRelayStatus(B).signIn, "declined")
  } finally { pool.destroy(); script = () => ({}) }
})

test("a list save a relay refused (OK false) is that relay's last error", async () => {
  resetRelayStatus()
  await sendList([A, B], [Promise.resolve(""), Promise.reject(new Error("blocked: not on the whitelist"))], { graceMs: 0 })
  assert.equal(getRelayStatus(B).lastError, "blocked: not on the whitelist")
  assert.ok(texts(B).includes("Didn't take list save: blocked: not on the whitelist"))
  assert.equal(getRelayStatus(A).lastError, null)
})

test("the log keeps the last LOG_MAX lines, counts a repeated line once, and clips long relay text", () => {
  resetRelayStatus()
  const word = i => i.toString(26).replace(/\d/g, d => "qrstuvwxyz"[d]) // no digits, so no two lines fold
  for (let i = 0; i < LOG_MAX + 20; i++) relayNotice(A, word(i))
  const log = getRelayStatus(A).log
  assert.equal(log.length, LOG_MAX)
  assert.equal(log[0].text, `Notice: ${word(20)}`)
  relayNotice(A, "same"); relayNotice(A, "same"); relayNotice(A, "same")
  assert.equal(getRelayStatus(A).log.at(-1).n, 3)
  assert.equal(getRelayStatus(A).log.length, LOG_MAX)
  relayClosedReq(A, "x".repeat(TEXT_MAX * 3))
  assert.ok(getRelayStatus(A).log.at(-1).text.length < TEXT_MAX + 30)
})

test("a relay going round the same few lines keeps one line each, counted, newest last", () => {
  resetRelayStatus()
  for (let i = 0; i < 40; i++) {
    relayConnecting(A)
    relayFailed(A, new Error("timed out"), Date.now() + (i + 1) * 1000) // "(skipped for N s)" changes every time
    relaySkipped(A, "its last connect failed")
  }
  const log = getRelayStatus(A).log
  assert.deepEqual(log.map(l => l.n), [40, 40, 40])
  assert.deepEqual(log.map(l => l.text.split(":")[0]), ["Connecting", "Connect failed", "Skipped"])
  assert.match(log[1].text, /skipped for 40 s/) // the newest numbers
})

test("addLogLine folds only within the last LOG_FOLD lines, and only lines alike but for numbers", () => {
  let log = []
  for (const t of ["A", "B", "C", "D", "E", "F"]) log = addLogLine(log, t, 1)
  assert.equal(addLogLine(log, "A", 2).length, 7) // A is LOG_FOLD + 1 back: a new line
  assert.equal(LOG_FOLD, 5)
  const b = addLogLine(log, "B", 2)
  assert.equal(b.length, 6)
  assert.deepEqual(b.at(-1), { at: 2, text: "B", n: 2 })
  assert.deepEqual(b.map(l => l.text), ["A", "C", "D", "E", "F", "B"])
  assert.equal(addLogLine([{ at: 1, text: "Connected in 80 ms", n: 1 }], "Connected in 95 ms").at(-1).n, 2)
  assert.equal(addLogLine([{ at: 1, text: "Closed: x", n: 1 }], "Closed: y").length, 2)
})

test("subscribe: one call per tick however many changes, a new object per changed relay, and unsubscribe", async () => {
  resetRelayStatus()
  let calls = 0
  const off = subscribe(() => calls++)
  relayConnected(A, 12)
  const a1 = getRelayStatus(A), b0 = getRelayStatus(B)
  relayNotice(B, "x"); relayFailed(A, new Error("boom"), Date.now() + 1000)
  assert.equal(calls, 0)
  await tick()
  assert.equal(calls, 1)
  assert.notEqual(getRelayStatus(A), a1)
  assert.notEqual(getRelayStatus(B), b0)
  assert.equal(getRelayStatuses().length, 2)
  off()
  relayNotice(A, "y")
  await tick()
  assert.equal(calls, 1)
})

test("a new connection drops the old sign-in", () => {
  resetRelayStatus()
  relaySignIn(A, "signed-in")
  relayClosed(A, "relay connection closed")
  assert.equal(getRelayStatus(A).signIn, "none")
  relaySignIn(B, "declined")
  relayClosed(B, "relay connection closed")
  assert.equal(getRelayStatus(B).signIn, "declined")
})
