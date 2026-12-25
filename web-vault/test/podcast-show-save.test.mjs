// Saving a podcast show changes only what the person changed: an edit made elsewhere while the page was open stays, and
// so does everything the form doesn't know, in the show and in the list of shows. Throwaway keys, no relay.
import "./support/no-network.mjs"
import { draw, settle } from "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { findOwnShow, publishShow, showFormFrom } from "../src/screens/podcasts/podcast-publish.js"
import { forgetForm } from "../src/screens/podcasts/kept-form.js"
const { PodcastShowScreen } = await import("../src/screens/podcasts/PodcastShowScreen.jsx")

const sk = generateSecretKey(), me = getPublicKey(sk), co = "c".repeat(64), guest = "b".repeat(64), other = "d".repeat(64)
const signed = (kind, tags, created_at = 1_700_000_000, content = "") => finalizeEvent({ kind, tags, created_at, content }, sk)
const TAGS = [["title", "Sand Talk"], ["image", "https://i.example/a.jpg", "1400x1400"], ["description", "Weekly"], ["website", "https://one.example"], ["website", "https://two.example"],
  ["p", me, "host"], ["p", guest, "guest", "wss://hint.example"], ["i", "podcast:guid:g-1", "https://feed.example"], ["k", "podcast:guid"], ["i", "isbn:123"], ["k", "isbn"], ["t", "Sports"], ["t", "music"], ["language", "en"],
  ["medium", "podcast"], ["alt", "Podcast: Sand Talk"]]
const base = signed(10154, TAGS, undefined, "about us")
const edited = (f, at = 1_700_000_100, content = "about us") => signed(10154, f(TAGS.map(t => [...t])), at, content)
/** Saves `changes` typed over `base` while the relays now hold `now`. -> the three templates signed */
async function save(changes, now = base, { list = null, lists = [], from = base } = {}) {
  const sent = []
  await publishShow({ session: { pubkey: me } }, { ...showFormFrom(from), ...changes }, { show: from, list: null, slot: "taken" },
    { publish: async (_c, t) => { sent.push(t); return { event: t } }, find: async () => ({ show: now, list, lists, slot: "taken", listKnown: true }) })
  return sent
}
const values = (ev, name) => ev.tags.filter(t => t[0] === name).map(t => t[1])

test("saving with nothing changed gives back the same show, tag for tag", async () => {
  const [show] = await save({})
  assert.deepEqual(show.tags, TAGS); assert.equal(show.content, "about us")
})

test("a change made elsewhere while the page was open stays; the person's own change is in too", async () => {
  const now = edited(t => [...t.filter(x => x[0] !== "description"), ["description", "Now daily"], ["p", co, "cohost"], ["license", "CC0"]], undefined, "new words")
  const [show] = await save({ title: "Sand Talk Live" }, now)
  assert.deepEqual(values(show, "title"), ["Sand Talk Live"]); assert.deepEqual(values(show, "alt"), ["Podcast: Sand Talk Live"])
  assert.deepEqual(values(show, "description"), ["Now daily"]); assert.equal(show.content, "new words")
  assert.ok(show.tags.some(t => t[1] === co && t[2] === "cohost")); assert.ok(show.tags.some(t => t[0] === "license"))
  for (const t of TAGS.filter(t => !["title", "alt", "description"].includes(t[0]))) assert.ok(show.tags.some(x => JSON.stringify(x) === JSON.stringify(t)), t.join(" "))
})

test("the same field changed in both places: the person's own edit wins, cleared ones too", async () => {
  const now = edited(t => t.map(x => (x[0] === "description" ? ["description", "Theirs"] : x[0] === "website" && x[1].includes("one") ? ["website", "https://theirs.example"] : x)))
  const [show] = await save({ description: "Mine", website: "https://mine.example" }, now)
  assert.deepEqual(values(show, "description"), ["Mine"]); assert.deepEqual(values(show, "website"), ["https://mine.example", "https://two.example"])
  const [cleared] = await save({ description: "", website: "" }, now)
  assert.deepEqual(values(cleared, "description"), []); assert.deepEqual(values(cleared, "website"), ["https://two.example"])
})

test("a website or category put first elsewhere isn't the one the person's edit replaces", async () => {
  const now = edited(t => { t.splice(3, 0, ["website", "https://new.example"]); t.splice(t.findIndex(x => x[0] === "t"), 0, ["t", "travel"]); return t })
  const [show] = await save({ website: "https://mine.example", category: "Music" }, now)
  assert.deepEqual(values(show, "website"), ["https://mine.example", "https://new.example", "https://two.example"])
  assert.deepEqual(values(show, "t"), ["music", "travel"], "once each")
})

test("a website removed elsewhere: the person's edit of it doesn't take another one with it", async () => {
  const now = edited(t => t.filter(x => x[1] !== "https://one.example"))
  assert.deepEqual(values((await save({ website: "https://mine.example" }, now))[0], "website"), ["https://mine.example", "https://two.example"])
  assert.deepEqual(values((await save({ website: "" }, now))[0], "website"), ["https://two.example"])
})

test("a new picture drops the old one's size; the old picture keeps it", async () => {
  assert.deepEqual((await save({ image: "https://i.example/b.jpg" }))[0].tags.find(t => t[0] === "image"), ["image", "https://i.example/b.jpg"])
  assert.deepEqual((await save({ language: "de" }))[0].tags.find(t => t[0] === "image"), TAGS[1])
})

test("a show from another app with no guid and no host tag gets both, and loses nothing", async () => {
  const bare = signed(10154, [["title", "Bare"], ["i", "isbn:9"], ["k", "isbn"]])
  const [show] = await save({ description: "x" }, bare, { from: bare })
  assert.match(values(show, "i").find(v => v.startsWith("podcast:guid:")), /[0-9a-f-]{36}$/); assert.ok(values(show, "k").includes("podcast:guid"))
  assert.ok(values(show, "i").includes("isbn:9")); assert.ok(show.tags.some(t => t[0] === "p" && t[1] === me && t[2] === "host"))
})

test("a copy older than the one the page opened doesn't bring old words back; the save is newer than what it replaces", async () => {
  const soon = Math.floor(Date.now() / 1000) + 30
  const from = edited(t => [...t, ["p", co, "cohost"]], soon)
  const [show] = await save({ title: "T" }, base, { from })
  assert.ok(show.tags.some(t => t[1] === co)); assert.equal(show.created_at, soon + 1)
})

test("the list of shows keeps its content, its hints and every other tag, for each of its two kinds", async () => {
  const older = signed(10064, [["p", other], ["client", "Old App"]], 1_700_000_000, "old words")
  const newest = signed(10164, [["title", "My shows"], ["p", other, "wss://hint.example", "Beach"], ["e", "f".repeat(64)]], 1_700_000_050, "words")
  const [, b, a] = await save({ title: "T" }, base, { list: newest, lists: [older, newest] })
  assert.equal(b.kind, 10164); assert.equal(a.kind, 10064)
  assert.deepEqual(b.tags, [...newest.tags, ["p", me]]); assert.equal(b.content, "words")
  assert.deepEqual(a.tags, [...older.tags, ["p", me]]); assert.equal(a.content, "old words")
  // The newest one, when the page had read a newer copy than the relays give now.
  const [, e] = await save({ title: "T" }, base, { list: newest, lists: [signed(10164, [["p", other], ["client", "Stale"]], 1_600_000_000)] })
  assert.deepEqual(e.tags, b.tags)
  // Only one kind there: the other starts as its copy.
  const [, c, d] = await save({ title: "T" }, base, { list: newest, lists: [newest] })
  assert.deepEqual(c.tags, d.tags); assert.equal(c.content, "words")
})

test("both kinds of the list are read from the relays", async () => {
  const older = signed(10064, [["p", other]], 5), newest = signed(10164, [["p", me]], 9)
  const found = await findOwnShow({ session: { pubkey: me }, account: { relays: { write: ["wss://r.example"], read: [] } } }, { ask: async () => ({ events: [older, newest, base], answered: true, connected: true }) })
  assert.equal(found.list.id, newest.id); assert.deepEqual(found.lists.map(e => e.id).sort(), [older.id, newest.id].sort())
})

test("words kept from before go on top of a show edited elsewhere since", async () => {
  const ctx = { session: { pubkey: me }, signer: { signEvent: async t => finalizeEvent(t, sk) }, account: { relays: { write: [], read: [] } } }
  const named = (c, n) => c.root.all(x => x.attributes.name === n)[0], at = show => async () => ({ show, list: null, lists: [], slot: "taken", listKnown: true })
  let c = await draw(PodcastShowScreen, { ctx, find: at(base) })
  await c.type(named(c, "title"), "Mine"); c.unmount()
  c = await draw(PodcastShowScreen, { ctx, find: at(edited(t => t.map(x => (x[0] === "description" ? ["description", "Theirs"] : x)))) })
  assert.equal(named(c, "title").value, "Mine"); assert.equal(named(c, "description").value, "Theirs")
  c.unmount(); forgetForm(`${me}:show`)
})

// ---- Saving again, two different lists, a relay that's down.
const relaysOf = (answers, vault) => {
  const urls = Object.keys(answers)
  const ctx = { session: { pubkey: me }, account: { relays: { write: urls, read: [] } }, vault: { outbox: { query: async f => (vault ?? []).filter(e => f.kinds.includes(e.kind)) } } }
  return { ctx, find: c => findOwnShow(c, { ask: async u => answers[u] }) }
}
const yes = (...events) => ({ events, answered: true, connected: true }), DOWN = { events: [], answered: false, connected: false }
async function saveOn({ ctx, find }, changes, { fails = () => false } = {}) {
  const sent = [], found = await find(ctx)
  const publish = async (_c, t) => { if (fails(t)) throw new Error("no relay took it"); sent.push(t); return { event: t } }
  let error = null
  try { await publishShow(ctx, { ...showFormFrom(found.show), ...changes }, found, { find, publish }) } catch (e) { error = e }
  return { sent, error }
}
const drawn = (find, publish) => draw(PodcastShowScreen, { find, publish: (x, f, found) => publishShow(x, f, found, { publish, find }),
  ctx: { session: { pubkey: me }, signer: { signEvent: async t => finalizeEvent(t, sk) }, account: { relays: { write: [], read: [] } } } })
const input = (c, n) => c.root.all(x => x.attributes.name === n)[0]

test("the show went out and the list didn't: saving again keeps the edit made elsewhere, also after leaving the page", async () => {
  const now = edited(t => [...t.map(x => (x[0] === "description" ? ["description", "Theirs"] : x)), ["p", co, "cohost"]])
  for (const leave of [false, true]) {
    const sent = []; let ok = false, reads = 0, held = now
    const publish = async (_c, t) => { if (t.kind !== 10154 && !ok) throw new Error("no"); const e = finalizeEvent(t, sk); sent.push(e); if (e.kind === 10154 && !leave) held = e; return { event: e } }
    const find = async () => ({ show: reads++ ? held : base, list: null, lists: [], slot: "taken", listKnown: true })
    let c = await drawn(find, publish)
    await c.type(input(c, "title"), "Mine"); await c.fire(c.first("form"), "submit")
    assert.match(c.text(), /Save again to fix it/); assert.equal(input(c, "description").value, "Theirs"); assert.equal(input(c, "title").value, "Mine")
    if (leave) { c.unmount(); c = await drawn(find, publish) } // the relays still give the copy from before that save
    await c.type(input(c, "language"), "de"); ok = true; await c.fire(c.first("form"), "submit")
    const last = sent.filter(e => e.kind === 10154).at(-1)
    assert.deepEqual(values(last, "description"), ["Theirs"]); assert.deepEqual(values(last, "title"), ["Mine"]); assert.deepEqual(values(last, "language"), ["de"])
    assert.ok(values(last, "p").includes(co)); c.unmount(); forgetForm(`${me}:show`)
  }
})

test("words typed while the show is going out stay in the form when the list fails", async () => {
  let go; const wait = new Promise(r => { go = r })
  const find = async () => ({ show: base, list: null, lists: [], slot: "taken", listKnown: true })
  const c = await drawn(find, async (_c, t) => { await wait; if (t.kind !== 10154) throw new Error("no"); return { event: finalizeEvent(t, sk) } })
  await c.type(input(c, "title"), "Mine"); await c.fire(c.first("form"), "submit")
  await c.type(input(c, "title"), "Sand Talk"); go(); await settle()
  assert.match(c.text(), /Save again to fix it/); assert.equal(input(c, "title").value, "Sand Talk")
  c.unmount(); forgetForm(`${me}:show`)
})

test("two lists with different shows: each keeps its own, and readers still pick the same one", async () => {
  const A = "a".repeat(64), l64 = signed(10064, [["p", A]], 1_700_000_000), l164 = signed(10164, [["p", other]], 1_700_000_005)
  for (const [older, newest] of [[l64, l164], [signed(10164, [["p", A]], 1_700_000_000), signed(10064, [["p", other]], 1_700_000_005)]]) {
    const { sent } = await saveOn(relaysOf({ "wss://r.example": yes(base, older, newest) }), { title: "T" })
    const of = kind => sent.find(t => t.kind === kind)
    assert.deepEqual(values(of(older.kind), "p"), [A, me]); assert.deepEqual(values(of(newest.kind), "p"), [other, me])
    assert.equal(of(newest.kind).created_at, of(older.kind).created_at + 1)
  }
})

test("the newest list didn't go out: the other isn't sent if that would hide a show, but is if it has them all", async () => {
  const A = "a".repeat(64), fails = t => t.kind === 10164, newest = signed(10164, [["p", other]], 1_700_000_005)
  const apart = await saveOn(relaysOf({ "wss://r.example": yes(base, newest, signed(10064, [["p", A]])) }), {}, { fails })
  assert.deepEqual(apart.sent.map(t => t.kind), [10154]); assert.match(apart.error.message, /list of shows didn't/)
  const same = await saveOn(relaysOf({ "wss://r.example": yes(base, newest, signed(10064, [["p", A], ["p", other]])) }), {}, { fails })
  assert.deepEqual(same.sent.map(t => t.kind), [10154, 10064]); assert.equal(same.error, null)
})

test("one of your relays is down: this browser's newer show is used, no show found is unknown, and a list not found isn't made up", async () => {
  const list = signed(10064, [["p", me]]), newer = edited(t => [...t, ["p", co, "cohost"]])
  const up = (...events) => ({ "wss://1.example": yes(...events), "wss://2.example": yes(...events), "wss://down.example": DOWN })
  for (const events of [[list], [list, base]]) {
    const { sent, error } = await saveOn(relaysOf(up(...events), [newer]), { title: "T" })
    assert.equal(error, null); assert.ok(values(sent[0], "p").includes(co)); assert.ok(values(sent[0], "i").includes("podcast:guid:g-1"))
    assert.deepEqual(sent.map(t => t.kind), [10154, 10064], "a 10164 may be on the one that's down")
  }
  const none = relaysOf(up(list)), { sent, error } = await saveOn(none, { title: "T" })
  assert.equal((await none.find(none.ctx)).slot, "unknown"); assert.match(error.message, /Couldn't check/); assert.deepEqual(sent, [])
  const all = relaysOf({ "wss://1.example": yes(list) })
  assert.equal((await all.find(all.ctx)).slot, "free")
})
