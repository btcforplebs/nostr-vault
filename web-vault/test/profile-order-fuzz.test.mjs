// Profiles stay in date order whatever the relays do (net/person-pages.js): pages refused, cut short, late or never
// sent, relays that cap their pages, lists opened again in the middle. Fake relays, seeded, throwaway keys.
import test from "node:test"
import assert from "node:assert/strict"
import { forgetLists, olderTagged, openOwnNotes, openTagged, ownOlder } from "../src/net/person.js"
import { MISSES, RUN_GAP_S, frontier, noteAnswer, olderPages, openPages, pageRelays, pageState, relayCursors, run, settle, wholeMark } from "../src/net/person-pages.js"

const NOW = Math.floor(Date.now() / 1000) - 600, H = 3600, D = 86_400
const ev = (id, at) => ({ id: String(id), created_at: at })
const ids = l => new Set(l.map(e => e.id))
const miss = { events: [], ended: "missed" }, unsent = { events: [], ended: "unsent" }

// A list over fake relays: `ask(name, filter)` answers for one; what comes is held in memory with `held`.
function list(names, ask, { held = [], limit = 50 } = {}) {
  const book = relayCursors(), mem = new Map(held.map(e => [e.id, e]))
  const o = {
    limit,
    read: async (n, until) => [...mem.values()].filter(e => until == null || e.created_at <= until).sort((a, b) => b.created_at - a.created_at || (a.id < b.id ? 1 : -1)).slice(0, n),
    page: (relays, { onNotes, ...rest }) => pageRelays(book, relays, { limit }, async ([r], f) => {
      const a = await ask(r, f)
      for (const e of a.events) mem.set(e.id, e)
      return a
    }, rest),
  }
  return { book, mem, open: () => openPages(book, { ...o, first: names, retry: () => o.page(names, {}) }), older: () => olderPages(book, o) }
}
const answer = (evs, f, cap = Infinity) => evs.filter(e => (f.until == null || e.created_at <= f.until) && (f.since == null || e.created_at >= f.since)).slice(0, Math.min(f.limit, cap))
const whole = events => ({ events, ended: "answered" })
const daily = (n, from = 0) => Array.from({ length: n }, (_, i) => ev(`d${from + i}`, NOW - (from + i) * D))

test("a refused page is not the end: what is below it waits, and Try again goes on from there", async () => {
  const all = daily(400), old = daily(20, 380)
  let refuse = false
  const l = list(["wss://a"], (r, f) => (refuse ? miss : whole(answer(all, f))), { held: [] })
  const first = await l.open()
  refuse = true
  assert.deepEqual(await l.older(), first)
  assert.deepEqual([l.book.silent, l.book.more], [true, true], "nobody answered, and there is more")
  assert.deepEqual(await l.older(), first)
  assert.equal(l.book.get("wss://a/").state, "open", "alone, it is never set aside")
  refuse = false
  assert.equal((await l.older()).length, 99)
  assert.equal(l.book.silent, false)
  const kept = list(["wss://a"], (r, f) => (f.until ? miss : whole(answer(all, f))), { held: old })
  assert.equal((await kept.open()).at(-1).id, "d49", "old notes held from before stay under the gap")
})

test("offline, all that is held without a gap comes by scrolling; Try again shows only at its end", async () => {
  const held = daily(180), l = list(["wss://a"], () => unsent, { held })
  l.book.kept = wholeMark(held)
  const seen = [[(await l.open()).length, l.book.silent]]
  for (let i = 0; i < 4; i++) seen.push([(await l.older()).length, l.book.silent])
  assert.deepEqual(seen, [[50, true], [100, false], [150, false], [180, false], [180, true]])
})

test("a dead relay is set aside after two pages others answered; never because of pages that weren't sent", async () => {
  const good = daily(400)
  for (const [bad, state] of [[miss, "aside"], [unsent, "new"]]) {
    const l = list(["wss://good", "wss://bad"], (r, f) => (r === "wss://bad" ? bad : whole(answer(good, f))))
    await l.open()
    assert.equal(l.book.get("wss://bad/").state, "new", "one page says nothing")
    assert.equal(pageState(l.book, []).wait, true, "the next automatic page waits")
    await l.older(); await l.older()
    assert.equal(l.book.get("wss://bad/").state, state)
  }
  assert.equal(MISSES, 2)
})

test("a dead relay left alone with a finished one is set aside too: the finished one tells it isn't us", async () => {
  const good = daily(10), asks = []
  let tries = 0
  const l = list(["wss://good", "wss://bad"], (r, f) => { asks.push([r, f.limit]); return r === "wss://bad" ? (tries++ < 2 ? unsent : miss) : whole(answer(good, f)) })
  await l.open()
  for (let i = 0; i < 4 && l.book.more; i++) await l.older()
  assert.equal(l.book.more, false, "the list ends")
  assert.ok(asks.some(([r, n]) => r === "wss://good" && n === 1), "asked only whether it answers")
})

test("a relay asked once per page is not dialled again in the same page", async () => {
  const good = daily(300), old = daily(20, 200)
  let n = 0
  const l = list(["wss://good", "wss://bad"], (r, f) => (r === "wss://bad" ? (n++, miss) : whole(answer(good, f))), { held: old })
  await l.open(); assert.equal(n, 1)
  await l.older(); assert.equal(n, 2)
  // Nor when the others answered with nothing and are asked once more.
  let m = 0, k = 0
  const none = list(["wss://good", "wss://bad"], r => (r === "wss://bad" ? (m++, miss) : (k++, whole([]))))
  await none.open(); assert.deepEqual([k, m], [2, 1])
})

test("opened again, a relay set aside doesn't hold the list where it was read to last time", async () => {
  const good = daily(120), half = daily(200)
  let down = false
  const l = list(["wss://good", "wss://bad"], (r, f) => (r === "wss://bad" ? (down ? miss : whole(answer(half, f))) : whole(answer(good, f))))
  await l.open()
  down = true
  await l.open(); await l.older()
  assert.equal(l.book.get("wss://bad/").state, "aside")
  for (let i = 0; i < 8 && l.book.more; i++) await l.older()
  assert.ok((await l.older()).length >= 120)
})

test("while a relay hasn't answered, only the unbroken run at the top shows", () => {
  const a = [ev(1, NOW), ev(2, NOW - D), ev(3, NOW - 90 * D), ev(4, NOW - 91 * D)]
  assert.deepEqual(run(a).map(e => e.id), ["1", "2"])
  assert.equal(run(a, new Set(["2", "3"])).length, 4, "a pause that was there when the list had no gap")
  assert.equal(run([ev(0, NOW + 9e8), ...a]).length, 3, "a note dated ahead is no pause")
  const b = relayCursors()
  noteAnswer(b, "wss://a", a.slice(0, 2)); b.set("wss://b/", { url: "wss://b", state: "new", misses: 0 })
  assert.equal(frontier(b), Infinity)
})

test("a page all in one second is stepped past; a relay that doesn't heed until is a miss", () => {
  const b = relayCursors()
  noteAnswer(b, "wss://a", [ev(1, 100), ev(2, 90)])
  noteAnswer(b, "wss://a", [ev(2, 90), ev(3, 90)], { until: 90 })
  assert.equal(frontier(b), 89)
  settle(b)
  noteAnswer(b, "wss://a", [ev(1, 100)], { until: 89 })
  assert.equal(b.get("wss://a/").ended, "missed")
  settle(b)
  assert.equal(b.silent, true)
})

test("Tagged pages each relay from its own point; their own notes tagging themselves don't end it", async () => {
  forgetLists()
  const pk = "a".repeat(64), tag = [["p", pk]]
  const m = (i, by = "b") => ({ id: `${by}${i}`, kind: 1, pubkey: by.repeat(64), created_at: NOW - i * D, tags: tag })
  const busy = Array.from({ length: 300 }, (_, i) => m(i, i >= 50 && i < 100 ? "a" : "b")), sparse = [m(900, "c"), m(901, "c")]
  const query = async ([r], f) => (r.includes("busy") ? answer(busy, f) : r.includes("sparse") ? answer(sparse, f) : [])
  let l = await openTagged(pk, ["wss://busy", "wss://sparse"], { query })
  assert.equal(l.length, 50)
  assert.ok(!l.some(e => e.id === "c900"), "the old mention waits")
  for (let i = 0; i < 12; i++) l = await olderTagged(pk, { query })
  assert.equal(l.length, 252)
  // Opened again: only what came since.
  const asks = []
  await openTagged(pk, ["wss://busy", "wss://sparse"], { query: async (r, f) => { asks.push(f); return query(r, f) } })
  assert.ok(asks.length && asks.every(f => f.since >= NOW), "each asked from its last read on")
})

test("your own profile: old notes in the vault wait under the gap, and a page that wasn't saved is a miss", async () => {
  const pk = "e".repeat(64), n = i => ({ id: `o${i}`, kind: i % 5 ? 1 : 6, pubkey: pk, created_at: NOW - i * D, tags: [] })
  const all = Array.from({ length: 900 }, (_, i) => n(i)), kept = new Map(all.slice(800, 840).map(e => [e.id, e]))
  let full = false
  const vault = { outbox: {
    async event(e) { if (full === "error") return { ok: false, message: "error: quota" }; if (full) throw new Error("no answer to EVENT"); if (e.id === "o450") return { ok: false, message: "blocked: deleted" }; kept.set(e.id, e); return { ok: true } },
    async query(f) { return [...kept.values()].filter(e => f.until == null || e.created_at <= f.until).sort((a, b) => b.created_at - a.created_at).slice(0, f.limit) },
  } }
  const query = async (r, f) => answer(all, f, 100) // it sends at most 100 a page
  let l = await openOwnNotes(vault, pk, ["wss://w"], { query })
  const noHole = () => { const n = all.findIndex(e => e.id === l.at(-1).id) + 1; assert.equal(l.length, n > 450 ? n - 1 : n) }
  noHole()
  full = true
  const before = l.length
  for (let i = 0; i < 6; i++) l = await ownOlder(vault, pk, { query })
  noHole(); assert.ok(l.length < 500, `${before} -> ${l.length}`)
  full = "error"
  const n2 = l.length
  for (let i = 0; i < 3; i++) l = await ownOlder(vault, pk, { query })
  noHole(); assert.equal(l.length, n2)
  full = false
  for (let i = 0; i < 30; i++) { l = await ownOlder(vault, pk, { query }); noHole() }
  assert.equal(l.length, 899, "all but the one the vault refused for good")
})

// 300 random lives of a list. Nothing any relay still in the book holds may be missing above the list's end once every
// relay has been heard; until then no pause longer than RUN_GAP_S that isn't really there shows.
test("random relays, failures and reopenings never open a gap, and every list ends whole", async t => {
  const realNow = Date.now
  let now = realNow()
  Date.now = () => now
  t.after(() => { Date.now = realNow })
  let reloads = 0
  for (let seed = 1; seed <= 300; seed++) {
    now = realNow()
    let x = seed * 7919
    const rnd = () => ((x = (x * 1103515245 + 12345) % 2147483648) / 2147483648), pick = n => Math.floor(rnd() * n)
    const all = []
    for (let i = 0, t = NOW - pick(5) * H, n = 50 + pick(500); i < n; i++) { all.push(ev(`${seed}-${i}`, t)); t -= rnd() < 0.05 ? pick(60) * D : pick(30) * H }
    const names = Array.from({ length: 1 + pick(4) }, (_, i) => `wss://r${i}`)
    const has = Object.fromEntries(names.map(r => { const share = rnd() < 0.3 ? 0.05 : 0.4 + rnd() * 0.6, from = rnd() < 0.3 ? pick(all.length) : 0; return [r, all.slice(from).filter(() => rnd() < share)] }))
    const cap = Object.fromEntries(names.map(r => [r, rnd() < 0.3 ? 10 + pick(30) : Infinity]))
    let bad = 0.35 * rnd(), reloaded = false
    const held = all.filter(() => rnd() < 0.1)
    const l = list(names, (r, f) => {
      const page = answer(has[r], f, cap[r]), p = rnd()
      if (p < bad * 0.4) return miss
      if (p < bad * 0.6) return unsent
      if (p < bad) return { events: page.slice(0, pick(page.length + 1)), ended: "missed" }
      return whole(page)
    }, { held })
    let shown = [], mark = null, vouched = []
    l.book.keep = got => { mark = wholeMark(got, { ids: true }); vouched = got.map(e => e.id) }
    const check = (got, what) => {
      const low = got.at(-1)?.created_at, on = ids(got)
      const settled = [...l.book.values()].every(c => c.state !== "new")
      if (settled) {
        const lost = names.filter(r => l.book.get(`${r}/`)?.state !== "aside").flatMap(r => has[r]).filter(e => e.created_at > low && !on.has(e.id))
        assert.equal(lost.length, 0, `seed ${seed}, ${what}: ${lost.length} missing, e.g. ${lost[0]?.id}`)
      } else for (let i = 1; i < got.length; i++) if (got[i - 1].created_at - got[i].created_at > RUN_GAP_S)
        assert.ok(l.book.trusted.has(got[i].id) && l.book.trusted.has(got[i - 1].id), `seed ${seed}, ${what}: a pause nobody vouched for`)
      if (!settled && reloaded) for (let i = 1; i < got.length; i++) if (got[i - 1].created_at - got[i].created_at > RUN_GAP_S)
        assert.equal(vouched.indexOf(got[i].id), vouched.indexOf(got[i - 1].id) + 1, `seed ${seed}, ${what}: notes gone between two of the last visit`)
      shown = got
    }
    check(await l.open(), "opening")
    for (let p = 0; p < 200 && l.book.more; p++) {
      if (p === 60) bad = 0
      if (p < 60 && rnd() < 0.08) {
        // The page is loaded again: the newest 50 notes and some older ones are saved, and how far there was no gap.
        const saved = [...l.mem.values()].sort((a, b) => b.created_at - a.created_at)
        saved.forEach((e, i) => { if (i >= 50 ? rnd() < 0.8 : rnd() < 0.01) l.mem.delete(e.id) })
        l.book.forget()
        l.book.kept = mark; reloaded = true; reloads++
        check(await l.open(), `loaded again at ${p}`)
        reloaded = false
      }
      else if (rnd() < 0.05) {
        // Days later: up to 200 newer notes, each on some of the relays.
        for (let i = 0, n = pick(3) * pick(100); i < n; i++) {
          now += (120 + pick(20 * H)) * 1000
          const e = ev(`${seed}-${p}-${i}`, Math.floor(now / 1000) - 30)
          all.unshift(e)
          for (const r of names) if (rnd() < 0.5) has[r].unshift(e)
        }
        now += 60_000
        check(await l.open(), `opened again at ${p}`)
      }
      else check(await l.older(), `page ${p}`)
    }
    if (!l.book.more) {
      const on = ids(shown), left = names.filter(r => l.book.get(`${r}/`)?.state !== "aside").flatMap(r => has[r]).filter(e => !on.has(e.id))
      assert.equal(left.length, 0, `seed ${seed}: ends ${left.length} short`)
    } else assert.fail(`seed ${seed}: no end after 200 pages, ${shown.length} of ${all.length}`)
  }
  assert.ok(reloads > 300, `${reloads} reloads`)
})
