// Adding your ranking from a file (net/rank-copy-import.js) and keeping it (net/rank-copy-store.js). Made-up keys and
// files only.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { checkRankText, checkRankFile, RANK_ERRORS, MAX_FILE_BYTES, MAX_AHEAD_S, HANDOFF_FLOOR } from "../src/net/rank-copy-import.js"
import { rankCopyFor, onRankCopy, keepRankCopy, removeRankCopy, useRankDisk, rankDisk, rankDbName } from "../src/net/rank-copy-store.js"
import { parse } from "../src/net/trust-rank-copy.js"
import { makeOuter, unlocks } from "../src/net/trust-map-outer.js"
import { rankFixture, fakeKey } from "../tools/rank-fixture.mjs"
import { storeNames, forgetThisBrowser } from "../src/haven/vault.js"
import { saveSession } from "../src/session.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { spendRanking, opened, RANK_HREF } = await import("../src/components/RankFileRow.jsx")
await import("../src/screens/WotTopBar.jsx")

const ME = "a".repeat(64), OTHER = "b".repeat(64), NOW = 1795700000
const follows = Array.from({ length: 40 }, (_, i) => fakeKey("me-follows", i))
const TWOS = Array.from({ length: 40 }, (_, i) => fakeKey("h2", i)) // rankFixture's hop-2 people
const list = ps => ({ tags: ps.map(pk => ["p", pk]) })
const lists = new Map(follows.map((pk, i) => [pk, list([TWOS[i], TWOS[(i + 1) % 40]])]))
const known = { account: ME, follows, lists, now: NOW }
const file = (change = () => {}) => { const f = rankFixture({ account: ME, follows }); change(f); return JSON.stringify(f) }
const why = (text, more) => checkRankText(text, { ...known, ...more }).why ?? "ok"
const stranger = i => fakeKey("stranger", i)

test("a good file is taken, and opens Hops 3 to 5", () => {
  const { data, error } = checkRankText(file(), known)
  assert.equal(error, undefined)
  const outer = makeOuter(parse(data, ME), false)
  assert.deepEqual([3, 4, 5].map(h => unlocks(outer, h)), [true, true, true])
  assert.equal(outer.rings[0].haze.length, 700)
})

test("a file too big is refused before it is read", async () => {
  let read = false
  const big = { size: MAX_FILE_BYTES + 1, text: async () => { read = true; return file() } }
  assert.equal((await checkRankFile(big, known)).error, RANK_ERRORS.tooBig)
  assert.equal(read, false)
  assert.ok((await checkRankFile({ size: MAX_FILE_BYTES, text: async () => file() }, async () => known)).data)
  assert.equal((await checkRankFile({ size: 5, text: async () => { throw new Error("gone") } }, known)).why, "unreadable")
})

test("another account's, another version's, a damaged and a wrong file are refused, each with its reason", () => {
  assert.equal(why("nope"), "notRanking")
  assert.equal(why("[1]"), "notRanking")
  assert.equal(why("null"), "notRanking")
  assert.equal(why(`{"photos":[]}`), "notRanking")
  assert.equal(why(file(f => { f.account = OTHER })), "account")
  assert.equal(why(file(f => { f.version = 3 })), "version")
  assert.equal(why(file(f => { f.people[0][1] = 101 })), "damaged")
  assert.equal(why(file(f => { f.globe[0][3] = "x" })), "damaged")
  assert.equal(why(file(f => { f.people.push(null) })), "damaged")
  assert.equal(new Set(Object.values(RANK_ERRORS)).size, Object.keys(RANK_ERRORS).length)
})

test("a date ahead of now is refused past five minutes", () => {
  assert.equal(why(file(f => { f.builtAt = NOW + MAX_AHEAD_S })), "ok")
  assert.equal(why(file(f => { f.builtAt = NOW + MAX_AHEAD_S + 1 })), "future")
})

test("ring 1 is cut to who you follow, and refused only when almost nobody matches", () => {
  const swap = n => file(f => { for (let i = 0; i < n; i++) f.people[i][0] = stranger(i) })
  assert.equal(why(swap(39)), "follows")
  assert.equal(why(swap(38)), "ok")
  const { data } = checkRankText(swap(20), known)
  assert.equal(data.people.filter(r => r[2] === 1).length, 20)
  assert.ok(!data.people.some(r => r[0] === stranger(0)))
  assert.equal(why(file(f => { f.people = f.people.filter(r => r[2] !== 1) })), "follows", "no ring 1")
  const more = Array.from({ length: 400 }, (_, i) => fakeKey("new", i))
  assert.equal(why(file(), { follows: [...follows, ...more] }), "ok", "many new follows")
  assert.equal(why(file(), { follows: follows.slice(0, 2) }), "ok", "most unfollowed since")
  assert.equal(why(file(), { follows: [fakeKey("x", 1)] }), "follows", "a small account still needs a match")
})

test("ring 2 is cut to people your follows follow, in people and in the globe list", () => {
  const lie = (n, part) => file(f => { let left = n; for (const r of f[part]) if (r[2] === 2 && left-- > 0) r[0] = stranger(left) })
  for (const part of ["people", "globe"]) {
    const { data } = checkRankText(lie(30, part), known)
    assert.equal(data[part].filter(r => r[2] === 2).length, JSON.parse(file())[part].filter(r => r[2] === 2).length - 30, part)
    assert.ok(!data[part].some(r => r[2] === 2 && !TWOS.includes(r[0])), part)
  }
  const crowd = n => file(f => { for (let i = 0; i < n; i++) f.people.push([stranger(i), 100, 2]) })
  assert.equal(why(crowd(700)), "ok")
  assert.equal(why(crowd(900)), "circle", "under 5% of ring 2 matches")
  assert.equal(why(file(f => { for (const k of ["people", "globe"]) f[k] = f[k].filter(r => r[2] !== 2) })), "circle", "far rings with no ring 2")
})

test("it isn't taken when there is nothing to check it against", () => {
  assert.equal(why(file(), { loaded: false }), "loading")
  assert.equal(why(file(), { follows: [] }), "noFollows")
  assert.equal(why(file(), { lists: new Map() }), "noLists")
  for (const n of [1, 4, 19, 30]) assert.equal(why(file(), { lists: new Map([...lists].slice(0, n)) }), "ok", `${n} of 40 lists here`)
})

test("a Mac's whole file is cut to what a phone gets: 45 and up, and every follow", () => {
  const { data } = checkRankText(file(f => {
    delete f.floor
    f.people[0][1] = 0
    f.people.push([stranger(1), 44.9, 3], [stranger(2), 45, 3])
  }), known)
  assert.equal(data.floor, HANDOFF_FLOOR)
  assert.ok(data.people.some(r => r[0] === follows[0]))
  assert.ok(!data.people.some(r => r[0] === stranger(1)))
  assert.ok(data.people.some(r => r[0] === stranger(2)))
  const go = readFileSync(new URL("../../haven-go/pkg/trustrank/handoff.go", import.meta.url), "utf8")
  assert.match(go, new RegExp(`const HandoffFloor = ${HANDOFF_FLOOR}\\.0`))
})

const memDisk = () => { const m = new Map(); return { m, read: async a => m.get(a) ?? null, write: async (a, t) => { t === null ? m.delete(a) : m.set(a, t) } } }
const tick = () => new Promise(r => setTimeout(r))

test("the ranking comes back after a reload, for its own account only, and goes on Remove", async () => {
  const disk = memDisk()
  useRankDisk(disk)
  const { data } = checkRankText(file(), known)
  assert.deepEqual(await keepRankCopy(ME, data), { shown: true, kept: true })
  useRankDisk(disk) // a new page
  const heard = [], off = onRankCopy(a => heard.push(a))
  assert.equal(rankCopyFor(ME), null)
  assert.equal(rankCopyFor(OTHER), null)
  await tick()
  assert.equal(rankCopyFor(ME).builtAt, data.builtAt)
  assert.equal(rankCopyFor(OTHER), null)
  assert.deepEqual(heard, [ME])
  await removeRankCopy(ME)
  assert.equal(rankCopyFor(ME), null)
  useRankDisk(disk)
  rankCopyFor(ME); await tick()
  assert.equal(rankCopyFor(ME), null)
  off()
})

test("a kept copy that is damaged, or another account's, isn't shown", async () => {
  const disk = memDisk()
  disk.m.set(ME, file(f => { f.account = OTHER }))
  useRankDisk(disk)
  rankCopyFor(ME); await tick()
  assert.equal(rankCopyFor(ME), null)
})

test("a slow read never undoes a ranking added meanwhile", async () => {
  let answer
  useRankDisk({ read: () => new Promise(r => { answer = r }), write: async () => {} })
  rankCopyFor(ME)
  const { data } = checkRankText(file(f => { f.builtAt += 5 }), known)
  await keepRankCopy(ME, data)
  answer(file()); await tick()
  assert.equal(rankCopyFor(ME).builtAt, data.builtAt)
})

test("a browser that won't save says so, and a Remove that fails keeps the ranking showing", async () => {
  useRankDisk({ read: async () => null, write: async () => { throw new Error("full") } })
  const { data } = checkRankText(file(), known)
  assert.deepEqual(await keepRankCopy(ME, data), { shown: true, kept: false, older: false })
  await assert.rejects(removeRankCopy(ME))
  assert.ok(rankCopyFor(ME))
  useRankDisk({ read: async () => file(), write: async () => { throw new Error("full") } })
  assert.deepEqual(await keepRankCopy(ME, data), { shown: true, kept: false, older: true }, "an earlier one is still stored")
  useRankDisk(memDisk())
})

/** One IndexedDB, as far as rankDisk uses it; `at(step)` runs as each step is reached. */
const fakeIdb = (at = () => {}) => {
  const dbs = new Map(), soon = f => setTimeout(f)
  return { dbs,
    open(name) {
      const req = {}
      soon(() => {
        const fresh = !dbs.has(name)
        if (fresh) dbs.set(name, new Map())
        const m = dbs.get(name)
        req.result = { createObjectStore() {}, close() {}, transaction() {
          const t = { objectStore: () => ({ get: k => ({ result: m.get(k) }), put: (v, k) => { m.set(k, v); return {} }, delete: k => { m.delete(k); return {} } }) }
          soon(() => { at("written"); t.oncomplete() })
          return t
        } }
        if (fresh) req.onupgradeneeded()
        at("open"); req.onsuccess()
      })
      return req
    },
    deleteDatabase(name) { const req = {}; soon(() => { dbs.delete(name); req.onsuccess() }); return req },
  }
}

test("another tab signing out while a ranking is being added leaves none behind; switching accounts keeps it", async () => {
  const { data } = checkRankText(file(), known)
  for (const when of ["open", "written"]) {
    let here = true
    const idb = fakeIdb(step => { if (step === when) here = false })
    useRankDisk(rankDisk(idb, () => ME, () => here))
    assert.deepEqual(await keepRankCopy(ME, data), { shown: false, kept: false }, when)
    assert.equal(idb.dbs.size, 0, when)
    assert.equal(rankCopyFor(ME), null, when)
  }
  let active = ME
  const idb = fakeIdb(step => { if (step === "open") active = OTHER })
  useRankDisk(rankDisk(idb, () => active, () => true))
  assert.deepEqual(await keepRankCopy(ME, data), { shown: true, kept: true })
  assert.ok(idb.dbs.get(rankDbName(ME)).get("file"))
  useRankDisk(memDisk())
})

test("nothing opens the store for an account that isn't signed in", async () => {
  let opens = 0
  const d = rankDisk({ open: () => { opens++; return {} } }, () => OTHER)
  await assert.rejects(d.read(ME))
  await assert.rejects(d.write(ME, "x"))
  assert.equal(opens, 0)
})

test("sign-out deletes the ranking on browsers without indexedDB.databases() too", async () => {
  const m = new Map(), deleted = []
  const storage = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k), key: i => [...m.keys()][i], get length() { return m.size } }
  saveSession({ method: "nip07", pubkey: ME }, storage)
  const idb = { deleteDatabase: name => { const req = {}; setTimeout(() => { deleted.push(name); req.onsuccess?.() }); return req } }
  assert.equal(idb.databases, undefined)
  assert.ok((await storeNames(ME, idb)).includes(rankDbName(ME)))
  await forgetThisBrowser({ vault: null, pubkey: ME, storage, idb })
  assert.ok(deleted.includes(rankDbName(ME)))
  assert.ok(!deleted.includes(rankDbName(OTHER)))
})

test("Settings' link opens the sheet once, and the sheet says which hops a ranking opened", () => {
  const moved = [], hist = { state: null, replaceState: (_, __, to) => moved.push(to) }
  assert.equal(spendRanking({ hash: RANK_HREF }, hist), true)
  assert.deepEqual(moved, ["#/wot"])
  for (const hash of ["#/wot", "#/wot?find=1", `#/wot/${ME}?ranking=1`, "#/feed?ranking=1"]) assert.equal(spendRanking({ hash }, hist), false, hash)
  const to = max => makeOuter(parse(file(f => { f.globe = f.globe.filter(r => r[2] <= max) }), ME), false)
  assert.equal(opened(to(5)), "Hops 3 to 5 are open.")
  assert.match(opened(to(4)), /nobody at Hop 5, so it stays closed/)
  assert.match(opened(to(2)), /nobody past Hop 2/)
})

test("the sheet says where the apps' button is, and promises none on a box", () => {
  const src = readFileSync(new URL("../src/components/RankFileRow.jsx", import.meta.url), "utf8")
  assert.doesNotMatch(src, /can't save it as a file yet/)
  assert.match(src, /newest version and look for “Save ranking for the web”/)
  assert.match(src, /iPhone, iPad and Android: WoT tab › My Web › Desktop Vault\. Mac: beside your feed, Your space › Trust ranking\./)
  assert.match(src, /A box has no button of its own/)
  assert.match(src, /If people at Hop 2 are missing, let your web finish loading, then add the file again\./)
})
