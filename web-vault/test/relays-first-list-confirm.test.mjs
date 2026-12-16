// Settings › Relays, no relay list anywhere (Logen 2026-12-16): user.kindpag.es takes ~7.4 s to say "none" for an
// account with no 10002, so the lookup never settled and a first relay list could never be published. The lookup now
// asks the list indexers with a longer wait, and a list found nowhere can be published after one confirm.
// Throwaway keys and stubbed relay answers: nothing is published, no relay is contacted.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { latestList, publishList, ListNotSaved, LIST_ASK_MS } from "../src/net/list-edit.js"
import { RELAYS_WORDS } from "../src/screens/settings/relays-draft.js"

const SK = generateSecretKey(), ME = getPublicKey(SK)
const list = (created_at, tags) => finalizeEvent({ kind: 10002, content: "", tags, created_at }, SK)
const ctxWith = (relays, outbox = []) => ({
  session: { pubkey: ME },
  account: { relays },
  signer: { signEvent: async t => finalizeEvent(t, SK) },
  vault: { outbox: { query: async () => outbox, event: async () => ({ ok: true }) } },
})
const says = events => ({ events, answered: true, connected: true })
const silent = { events: [], answered: false, connected: true } // open, no EOSE in time
const defaults = ["wss://a.example", "wss://b.example"]
const tags = [["r", "wss://a.example"]]

test("the list lookup asks user.kindpag.es and gives each relay ~10 s", async () => {
  const asked = []
  await latestList(ctxWith({ read: defaults, write: defaults }), 10002, { online: true, ask: async relay => { asked.push(relay); return says([]) } })
  assert.ok(asked.includes("wss://user.kindpag.es"), asked.join(" "))
  assert.ok(asked.includes("wss://purplepag.es"))
  assert.ok(LIST_ASK_MS >= 10_000)
})

test("a copy only user.kindpag.es holds is found", async () => {
  const mine = list(100, tags)
  const r = await latestList(ctxWith({ read: defaults, write: defaults }), 10002, { online: true,
    ask: async relay => relay === "wss://user.kindpag.es" ? says([mine]) : says([]) })
  assert.equal(r.event?.id, mine.id)
  assert.equal(r.noneFound, false)
})

test("noneFound: no copy from any relay and none in Haven; a local copy is not none", async () => {
  const ctx = ctxWith({ read: defaults, write: defaults })
  const r = await latestList(ctx, 10002, { online: true, ask: async relay => relay === "wss://a.example" ? silent : says([]) })
  assert.deepEqual([r.event, r.checked, r.noneFound], [undefined, false, true])
  const local = await latestList(ctxWith({ read: defaults, write: defaults }, [list(50, tags)]), 10002, { online: true, ask: async () => silent })
  assert.equal(local.noneFound, false)
  const offline = await latestList(ctx, 10002, { online: false })
  assert.ok(!offline.noneFound, "offline never counts as none found")
})

test("Save without the confirm still refuses an unchecked none, as before", async () => {
  const fresh = { event: undefined, checked: false, noneFound: true, noRelayList: false }
  await assert.rejects(publishList(ctxWith({ read: defaults, write: defaults }), 10002, tags, { latest: async () => fresh }),
    e => e instanceof ListNotSaved && /didn't answer/.test(e.message))
})

test("confirmed: a first list found nowhere is published", async () => {
  const fresh = { event: undefined, checked: false, noneFound: true, noRelayList: false }
  const realPublish = pool.publish
  pool.publish = urls => urls.map(() => Promise.resolve("ok"))
  try {
    const { event } = await publishList(ctxWith({ read: defaults, write: defaults }), 10002, tags, { latest: async () => fresh, confirmedNoList: true, graceMs: 0 })
    assert.equal(event.kind, 10002)
    assert.deepEqual(event.tags, tags)
  } finally { pool.publish = realPublish }
})

test("confirmed, but Save's own read finds a copy: refused with that copy, nothing signed over it", async () => {
  const theirs = list(100, [["r", "wss://theirs.example"]])
  let signed = 0
  const ctx = ctxWith({ read: defaults, write: defaults })
  ctx.signer = { signEvent: async t => { signed++; return finalizeEvent(t, SK) } }
  for (const fresh of [{ event: theirs, checked: false, noneFound: false }, { event: theirs, checked: true, noneFound: false }]) {
    await assert.rejects(publishList(ctx, 10002, tags, { latest: async () => fresh, confirmedNoList: true }),
      e => e instanceof ListNotSaved && e.latest?.id === theirs.id)
  }
  // The page had a copy: the confirm never applies, the old guard stands.
  await assert.rejects(publishList(ctx, 10002, tags, { previous: theirs, latest: async () => ({ event: undefined, checked: false, noneFound: true }), confirmedNoList: true }),
    e => e instanceof ListNotSaved && !e.checked)
  assert.equal(signed, 0)
})

test("the page: Save opens the first-list confirm only when no list was found anywhere", () => {
  assert.equal(RELAYS_WORDS.noListTitle, "No relay list found anywhere. Publish this one?")
  const page = readFileSync(new URL("../src/screens/RelaysPage.jsx", import.meta.url), "utf8")
  assert.match(page, /const firstList = !!loaded && !loaded\.pending && !loaded\.checked && !!loaded\.noneFound && !loaded\.event/)
  assert.match(page, /confirmedNoList: !!asking\.firstList/)
  assert.match(page, /publishTitle: W\.noListTitle/)
})
