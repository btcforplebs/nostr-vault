// A remote signer that doesn't answer something you did is asked again for up to 5 minutes, with Cancel, and an event is
// never handed out, or sent, twice (iPhone SignerRetryTests.swift). Minutes pass in milliseconds here; throwaway keys,
// and nothing leaves this process.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent, getEventHash } from "nostr-tools/pure"
import { wrap } from "../src/signer/nip46.js"
import { PLAN, askAgain, cancelSignerRetries, mayAskAgain, nudgeSignerRetries, onSignerRetries, stillTrying } from "../src/signer/signer-retry.js"
import { stoppable } from "../src/screens/compose/stoppable-signer.js"

const sk = generateSecretKey(), me = getPublicKey(sk)
const wait = ms => new Promise(r => setTimeout(r, ms))
const FAST = { windowMs: 600, tryMs: 40, holdMs: 120, backoffMs: [10, 20, 40], maxWaiting: 2 }
const note = (more = {}) => ({ kind: 1, created_at: 1700000000, tags: [["t", "x"]], content: "hi", ...more })
const sign = t => finalizeEvent(structuredClone(t), sk)
/** A bunker whose nth request is answered by `answer(n, template)`; every request it saw is in `asked`. */
function bunker(answer) {
  const asked = []
  const b = { asked, signEvent: t => { asked.push(structuredClone(t)); return Promise.resolve(answer(asked.length, t)) }, logout: async () => {}, close: () => {} }
  return { asked, signer: wrap(Promise.resolve(b), { pubkey: me, plan: FAST, ms: 40 }) }
}
const never = () => new Promise(() => {})
const said = p => p.then(e => e.id ?? e, e => e)

test("the numbers and the kinds are the iPhone's", () => {
  const swift = f => readFileSync(new URL(`../../HavenApp/HavenApp/${f}`, import.meta.url), "utf8")
  const plan = swift("Models/SignerRetry.swift")
  assert.equal(PLAN.windowMs, 1000 * plan.match(/windowSeconds: Double = (\d+)/)[1])
  assert.deepEqual(PLAN.backoffMs, plan.match(/backoffSeconds: \[Double\] = \[([\d, ]+)\]/)[1].split(",").map(s => 1000 * s))
  assert.equal(PLAN.maxWaiting, +plan.match(/maxTriesInFlight = (\d)/)[1])
  assert.equal(PLAN.tryMs, 1000 * swift("Models/SignerAnswerDeadline.swift").match(/ userActionSeconds: Double = (\d+)/)[1])
  const kinds = swift("Services/NIP46/NIP46Service+Bridge.swift").match(/userActionKinds: Set<Int> = \[([\d, ]+)\]/)[1].split(",").map(Number)
  assert.deepEqual(Array.from({ length: 40000 }, (_, kind) => kind).filter(kind => mayAskAgain({ kind, created_at: 1 })), kinds)
  assert.ok(swift("Views/Components/Pills/PillLaneStack.swift").includes('"Still trying your signer…"'))
})

test("asleep for two tries, then awake: one signed event, every request the very same event", async () => {
  const b = bunker((n, t) => (n < 3 ? never() : sign(t)))
  const template = note(), p = b.signer.signEvent(template)
  template.content = "changed meanwhile"
  const ev = await p
  assert.equal(b.asked.length, 3)
  assert.equal(new Set(b.asked.map(t => getEventHash({ ...t, pubkey: me }))).size, 1)
  assert.equal(ev.content, "hi"); assert.equal(stillTrying(), false)
  await wait(150)
  assert.equal(b.asked.length, 3, "not asked again once answered")
})

test("an early try that answers late wins, and the answers after it are dropped", async () => {
  const answers = [], b = bunker((_n, t) => new Promise(r => answers.push(() => r(sign(t)))))
  let handed = 0
  const p = b.signer.signEvent(note()).then(e => { handed++; return e })
  while (answers.length < 2) await wait(5)
  answers[0](); const ev = await p
  answers[1](); await wait(100)
  assert.equal(handed, 1); assert.equal(b.asked.length, 2); assert.equal(ev.kind, 1)
  // Even one from a try that no longer counts as in front of the signer.
  const late = [], c = bunker((_n, t) => new Promise(r => late.push(() => r(sign(t)))))
  const q = c.signer.signEvent(note())
  while (late.length < 3) await wait(5)
  late[0](); assert.equal((await q).kind, 1)
})

test("a no from any try, an older one too, ends it at once", async () => {
  for (const which of [0, 1]) {
    const no = [], b = bunker(() => new Promise((_, reject) => no.push(reject)))
    const p = said(b.signer.signEvent(note()))
    while (no.length < 2) await wait(5)
    no[which]("no permission")
    assert.equal(await p, "no permission")
    await wait(120); assert.equal(b.asked.length, 2)
  }
})

test("never answered: it stops when the window ends and says so; never more than two in front of the signer", async () => {
  let front = 0, most = 0
  const p = said(askAgain(() => { most = Math.max(most, ++front); setTimeout(() => front--, 230); return never() }, { plan: { ...FAST, holdMs: 250 } }))
  const t0 = Date.now(), e = await p
  assert.ok(Date.now() - t0 <= FAST.windowMs + 100); assert.ok(most <= 2, String(most)); assert.equal(e.unreachable, true)
  const real = await said(askAgain(never, { plan: { ...FAST, windowMs: 60 } }))
  assert.match(real.message, /^Your signer didn't answer in \d+ minutes, so nothing was sent\. Check that your signer is on and reachable, then try again\.$/)
})

test("its relay couldn't be reached: asked again; back on the page: asked at once", async () => {
  const b = bunker((n, t) => (n === 1 ? Promise.reject(new AggregateError([], "none")) : sign(t)))
  assert.equal((await b.signer.signEvent(note())).kind, 1); assert.equal(b.asked.length, 2)
  const t0 = Date.now(), c = askAgain(async () => { if (Date.now() - t0 < 5 || !n++) throw Object.assign(new Error("x"), { unreachable: true }); return "ok" }, { plan: { ...FAST, windowMs: 60_000, backoffMs: [30_000] } })
  let n = 0
  await wait(20); assert.equal(stillTrying(), true); nudgeSignerRetries()
  await wait(5); nudgeSignerRetries()
  assert.equal(await c, "ok"); assert.ok(Date.now() - t0 < 1000)
})

test("Cancel: nothing is handed back however late the signer answers, and it isn't asked again", async () => {
  const answers = [], b = bunker((_n, t) => new Promise(r => answers.push(() => r(sign(t)))))
  const seen = [], off = onSignerRetries(() => seen.push(stillTrying()))
  const p = said(b.signer.signEvent(note()))
  assert.equal(stillTrying(), false, "not said while the first try may still be answered")
  while (!stillTrying()) await wait(5)
  cancelSignerRetries()
  answers.forEach(a => a())
  const e = await p, asked = b.asked.length
  assert.equal(e.message, "You stopped waiting for your signer, so nothing was sent."); assert.equal(e.cancelled, true)
  await wait(150); assert.equal(b.asked.length, asked); assert.equal(stillTrying(), false)
  off(); assert.deepEqual(seen.slice(-2), [true, false])
})

test("signing out, switching account, or Discard in the composer stops it too", async () => {
  for (const stop of [s => s.close(), s => s.revoke()]) {
    const b = bunker(never), p = said(b.signer.signEvent(note()))
    await wait(10); stop(b.signer)
    assert.equal((await p).cancelled, true); await wait(100); assert.equal(b.asked.length, 1)
    assert.equal((await said(b.signer.signEvent(note()))).cancelled, true); assert.equal(b.asked.length, 1, "a closed signer isn't asked")
  }
  const b = bunker(never), run = stoppable(b.signer), p = said(run.signEvent(note()))
  await wait(10); run.stop()
  assert.match((await p).message, /^Stopped: the note wasn't posted\./); await wait(100); assert.equal(b.asked.length, 1)
})

test("a login, an upload, a list, or an event with no date is asked once", async () => {
  for (const t of [note({ kind: 22242 }), note({ kind: 24242 }), note({ kind: 10003 }), note({ created_at: undefined })]) {
    const b = bunker(never), e = await said(b.signer.signEvent(t))
    assert.match(e.message, /didn't answer within/); assert.equal(e.unreachable, true); assert.equal(b.asked.length, 1)
  }
})

test("a post is sent once, though the signer signed it three times", async () => {
  const { publishAction } = await import("../src/net/actions.js"), { pool } = await import("../src/net/pool.js")
  const sent = [], was = pool.publish
  pool.publish = (urls, ev) => { sent.push(ev.id); return urls.map(() => Promise.resolve("")) }
  try {
    const answers = [], b = bunker((_n, t) => new Promise(r => answers.push(() => r(sign(t)))))
    const ctx = { session: { pubkey: me, method: "nip46" }, signer: b.signer, account: { relays: { read: [], write: ["wss://one.example"] } }, vault: { outbox: { event: async () => ({ ok: true }) }, feed: { query: async () => [] } } }
    const p = publishAction(ctx, { ...note(), tags: [] })
    while (answers.length < 3) await wait(5)
    answers.reverse().forEach(a => a())
    const { event, settled } = await p
    await settled; await wait(100)
    assert.deepEqual(sent.filter(id => id === event.id).length, 1); assert.equal(new Set(sent).size, 1)
  } finally { pool.publish = was }
})
