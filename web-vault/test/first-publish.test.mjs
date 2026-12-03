// A new account's first events are never dropped (RESEARCH/NV_FIRST_RUN_WEB_2026_12_03.md Break A, Logen go ee12548d):
// a longer connect, one backup relay, kept in the browser and sent again until a relay takes each one.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { keepSending, resumeFirstPublish, loadPending, publishTargets, sendRound, stillPending, onFirstPublishChange,
  BACKUP_RELAY, FIRST_CONNECT_MS, _reset } from "../src/net/first-publish.js"
import { NEW_ACCOUNT_RELAYS } from "../src/net/new-account.js"

const memStore = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), m } }
const ev = (kind, id = `id${kind}`) => ({ id, kind, pubkey: "a".repeat(64), tags: [], content: "", created_at: 1, sig: "s" })
const EVENTS = [ev(10002), ev(10050), ev(3)]
const PK = "b".repeat(64)

test("the backup relay is one relay others read, never nos.lol or damus, and the connect is longer than 3 s", () => {
  assert.deepEqual(publishTargets(NEW_ACCOUNT_RELAYS), [...NEW_ACCOUNT_RELAYS, BACKUP_RELAY])
  assert.ok(!/nos\.lol|damus/.test(BACKUP_RELAY))
  assert.ok(FIRST_CONNECT_MS >= 8000)
  assert.deepEqual(publishTargets(["wss://relay.snort.social/"]), ["wss://relay.snort.social"], "the backup once, however it's spelled")
})

test("every relay down at the tap: the events are kept and sent again until a relay takes them", async () => {
  _reset()
  const storage = memStore()
  let up = false, rounds = 0
  const waits = []
  const publish = urls => { rounds++; return urls.map(() => up ? Promise.resolve("ok") : Promise.reject(new Error("connection failure"))) }
  const sleep = async ms => { waits.push(ms); if (waits.length === 3) up = true }
  const run = keepSending(PK, EVENTS, { relays: NEW_ACCOUNT_RELAYS, publish, sleep, storage, retryMs: [1, 2] })
  assert.ok(loadPending(PK, storage)?.events.length === 3, "saved before the first send")
  const first = await run.first
  assert.deepEqual(first.map(e => e.kind), [10002, 10050, 3], "nothing taken in the first round")
  await run.done
  assert.deepEqual(waits, [1, 2, 2], "backs off, the last wait repeats")
  assert.equal(loadPending(PK, storage), null, "forgotten only once a relay took every one")
  assert.deepEqual(stillPending(), [])
  assert.equal(rounds, 4 * 3)
})

test("what one relay took is not sent again; the rest keep going", async () => {
  _reset()
  const storage = memStore()
  const sends = []
  let round = 0
  const publish = (urls, e) => { sends.push(e.kind); return urls.map(() => (e.kind === 3 && round < 2) ? Promise.reject(new Error("x")) : Promise.resolve("ok")) }
  const run = keepSending(PK, EVENTS, { relays: NEW_ACCOUNT_RELAYS, publish, sleep: async () => { round++ }, storage })
  assert.deepEqual((await run.first).map(e => e.kind), [3])
  await run.done
  assert.deepEqual(sends, [10002, 10050, 3, 3, 3])
})

test("a closed tab resumes on the next sign-in; a pending list is shown", async () => {
  _reset()
  const storage = memStore()
  const seen = []
  const off = onFirstPublishChange(p => seen.push(p.length))
  // Tab 1: never gets through, then closes (its loop is simply gone).
  keepSending(PK, EVENTS, { relays: NEW_ACCOUNT_RELAYS, publish: urls => urls.map(() => Promise.reject(new Error("x"))), sleep: () => new Promise(() => {}), storage })
  await new Promise(r => setTimeout(r, 0))
  assert.ok(seen.includes(1), "the pending state is published")
  _reset()
  // Tab 2: signs in, sends what was left.
  const sent = []
  const run = resumeFirstPublish(PK, { publish: (urls, e) => { sent.push([urls, e.kind]); return urls.map(() => Promise.resolve("ok")) }, storage })
  await run.done
  assert.deepEqual(sent.map(([, k]) => k), [10002, 10050, 3])
  assert.ok(sent.every(([urls]) => urls.includes(BACKUP_RELAY)))
  assert.equal(resumeFirstPublish(PK, { storage }), null, "nothing left")
  off()
})

test("one round counts an event as sent at the first OK", async () => {
  const left = await sendRound(EVENTS, { relays: NEW_ACCOUNT_RELAYS, publish: urls => urls.map((_, i) => i === urls.length - 1 ? Promise.resolve("ok") : new Promise(() => {})) })
  assert.deepEqual(left, [])
})

test("Start Exploring sends through the queue, and sign-in resumes it", () => {
  const ca = readFileSync(new URL("../src/screens/CreateAccount.jsx", import.meta.url), "utf8")
  assert.match(ca, /keepSending\(session\.pubkey, events, \{ relays \}\)\.first/)
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /resumeFirstPublish\(session\.pubkey\)/)
})
