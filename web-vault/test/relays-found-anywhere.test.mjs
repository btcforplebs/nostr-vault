// Settings › Relays, round 2 (Logen 2026-12-16, 98fe1822): a relay list or DM inbox found on any relay is known (edit
// and publish it, newest created_at wins, no wait for silent indexers); found nowhere, with a relay answering, Save
// asks once, then publishes; the empty-list fix leads to that same confirm. Nothing answering still holds.
// Throwaway keys and stubbed relay answers: nothing is published, no relay is contacted.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { latestList, publishList, ListNotSaved } from "../src/net/list-edit.js"
import { RELAYS_WORDS, firstListOf } from "../src/screens/settings/relays-draft.js"

const SK = generateSecretKey(), ME = getPublicKey(SK)
const ev = (kind, created_at, tags) => finalizeEvent({ kind, content: "", tags, created_at }, SK)
const own = ["wss://a.example", "wss://b.example", "wss://c.example"]
const ctxWith = (outbox = []) => ({
  session: { pubkey: ME },
  account: { relays: { read: own, write: own, listed: own } },
  signer: { signEvent: async t => finalizeEvent(t, SK) },
  vault: { outbox: { query: async () => outbox, event: async () => ({ ok: true }) } },
})
const says = events => ({ events, answered: true, connected: true })
const silent = ms => new Promise(r => setTimeout(() => r({ events: [], answered: false, connected: true }), ms))
const dead = { events: [], answered: false, connected: false }

for (const [kind, tag] of [[10002, "r"], [10050, "relay"]]) {
  test(`${kind}: found only on user.kindpag.es, every other relay silent: known after the grace, not the 10 s wait`, async () => {
    const theirs = ev(kind, 100, [[tag, "wss://x.example"]])
    const t0 = Date.now()
    const r = await latestList(ctxWith(), kind, { online: true, graceMs: 30, ask: async relay => relay === "wss://user.kindpag.es" ? says([theirs]) : silent(2000) })
    assert.ok(Date.now() - t0 < 1000, `took ${Date.now() - t0} ms`)
    assert.deepEqual([r.event?.id, r.checked, r.noneFound], [theirs.id, true, false])
  })

  test(`${kind}: the newest created_at wins among copies sent within the grace`, async () => {
    const older = ev(kind, 100, [[tag, "wss://old.example"]]), newer = ev(kind, 200, [[tag, "wss://new.example"]])
    const r = await latestList(ctxWith(), kind, { online: true, graceMs: 100, ask: async relay =>
      relay === "wss://purplepag.es" ? says([older]) : relay === "wss://relay.primal.net" ? silent(20).then(() => says([newer])) : silent(2000) })
    assert.deepEqual([r.event?.id, r.checked], [newer.id, true])
  })

  test(`${kind}: nothing answering holds, and is never "found nowhere"`, async () => {
    const r = await latestList(ctxWith(), kind, { online: true, ask: async () => dead })
    assert.deepEqual([r.event, r.checked, r.noneFound], [undefined, false, false])
    assert.equal(firstListOf(r), false)
  })

  test(`${kind}: found nowhere with one relay answering: one confirm, then published`, async () => {
    const asked = []
    const r = await latestList(ctxWith(), kind, { online: true, ask: async relay => { asked.push(relay); return relay === "wss://user.kindpag.es" ? says([]) : silent(5) } })
    assert.deepEqual([r.event, r.checked, r.noneFound], [undefined, false, true])
    assert.equal(firstListOf(r), true)
    for (const url of ["wss://relay.primal.net", "wss://user.kindpag.es", "wss://purplepag.es"]) assert.ok(asked.includes(url), `asks ${url}`)
    const tags = [[tag, "wss://a.example"]]
    await assert.rejects(publishList(ctxWith(), kind, tags, { latest: async () => r }), e => e instanceof ListNotSaved)
    const realPublish = pool.publish
    pool.publish = urls => urls.map(() => Promise.resolve("ok"))
    try {
      const { event } = await publishList(ctxWith(), kind, tags, { latest: async () => r, confirmedNoList: true, graceMs: 0 })
      assert.deepEqual([event.kind, event.tags], [kind, tags])
    } finally { pool.publish = realPublish }
  })
}

test("the page: the DM inbox gets its own found-nowhere confirm, and the empty-list fix leads to it", () => {
  assert.equal(RELAYS_WORDS.noInboxTitle, "No DM inbox list found anywhere. Publish this one?")
  const page = readFileSync(new URL("../src/screens/RelaysPage.jsx", import.meta.url), "utf8")
  assert.match(page, /firstInbox = inbox\.dirty && firstListOf\(inbox\.loaded\)/)
  assert.match(page, /inbox\.save\(\{ urls: nextUrls, also, confirmedNoList \}\)/)
  assert.match(page, /if \(!checked && firstList\) \{[^}]*return setAsking\(\{ publish: true, firstList: true \}\) \}/)
  assert.match(page, /fixLocked=\{locked \|\| !canSave\}/)
  const hook = readFileSync(new URL("../src/screens/RelayUrlList.jsx", import.meta.url), "utf8")
  assert.match(hook, /publishList\(ctx, kind, urlTags\(next, loaded\.event\), \{ previous: loaded\.event, also, confirmedNoList \}\)/)
})
