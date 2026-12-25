// The web podcast publish forms (screens/podcasts, "Publish as me" Apple #3132): the as-me slot check, the events a show
// and an episode sign, the re-check before a new show, and a round trip through a throwaway relay on 127.0.0.1 (no
// real relay is ever asked). Throwaway keys.
import test, { after } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { WebSocketServer } from "ws"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { askRelay } from "../src/net/follows.js"
import { pool } from "../src/net/pool.js"
import {
  EMPTY_EPISODE, EMPTY_SHOW, AS_ME_TAKEN, asMeBlocked, asMeSlot, episodeProblem, episodeTemplate, findOwnShow, publishShow,
  showFormFrom, showGuidOf, showProblem, showTemplates,
} from "../src/screens/podcasts/podcast-publish.js"
import { listedShows } from "../src/readers/podcasts/podcast-host-claims.js"
import { nostrEpisode } from "../src/readers/podcasts/podcast-discovery-index.js"

const sk = generateSecretKey(), me = getPublicKey(sk)
const other = getPublicKey(generateSecretKey())
const audio = { urls: ["https://blossom.primal.net/ep.mp3", "https://blossom.nostr.build/ep.mp3"], mime: "audio/mpeg", sha256: "cd".repeat(32), size: 999, duration: 1800 }
const tag = (ev, n) => ev.tags.find(t => t[0] === n)
const form = { ...EMPTY_SHOW, title: " Sand Talk ", description: "Weekly", image: "https://blossom.primal.net/c.png", website: "https://example.com", category: "Sports", language: "en" }

test("the as-me slot: a show found is taken, an answer without one is free, no answer is unknown (never replaced)", () => {
  assert.equal(asMeSlot(true, 0), "taken"); assert.equal(asMeSlot(false, 2), "free"); assert.equal(asMeSlot(false, 0), "unknown")
  assert.equal(asMeBlocked("free"), null); assert.equal(asMeBlocked("taken"), null, "taken opens the edit")
  assert.match(asMeBlocked("unknown"), /Couldn't check your relays/)
})

test("a show signs its 10154 as the account (host = you) and your 10064 + 10164 keeping every show already listed; never 0/10002/10063", () => {
  const list = { kind: 10064, tags: [["p", other]] }
  const [show, ...lists] = showTemplates(form, me.toUpperCase(), { guid: "g-1", list })
  assert.equal(show.kind, 10154)
  assert.deepEqual(tag(show, "title"), ["title", "Sand Talk"])
  assert.deepEqual(tag(show, "p"), ["p", me, "host"])
  assert.deepEqual(tag(show, "i"), ["i", "podcast:guid:g-1"])
  assert.deepEqual(tag(show, "t"), ["t", "sports"])
  assert.deepEqual(lists.map(l => l.kind), [10064, 10164])
  for (const l of lists) assert.deepEqual([...listedShows(l)].sort(), [me, other].sort())
  assert.equal(showProblem(EMPTY_SHOW), "Give the show a title."); assert.equal(showProblem(form), null)
  // An edit starts from the show it had, guid and all.
  const signed = finalizeEvent({ ...show, created_at: 1 }, sk)
  assert.deepEqual(showFormFrom(signed), { ...form, title: "Sand Talk", category: "sports" })
  assert.equal(showGuidOf(signed), "g-1")
})

test("an episode (54) waits for its upload and a title, and reads back as one of our episodes", () => {
  assert.equal(episodeProblem(EMPTY_EPISODE, { state: "none" }), "Choose an audio file.")
  assert.equal(episodeProblem(EMPTY_EPISODE, { state: "sending" }), "Wait for the upload to finish.")
  assert.equal(episodeProblem(EMPTY_EPISODE, { state: "done", audio }), "Give the episode a title.")
  const t = episodeTemplate({ ...EMPTY_EPISODE, title: " Ep 1 ", notes: "Notes" }, audio, { guid: "e-1", now: 1700000000 })
  assert.equal(t.kind, 54); assert.equal(t.content, "Notes")
  assert.deepEqual(tag(t, "published_at"), ["published_at", "1700000000"])
  const ep = nostrEpisode(finalizeEvent({ ...t, created_at: 1700000000 }, sk))
  assert.equal(ep.title, "Ep 1")
})

test("a new show is checked again before it goes: taken or unknown sends nothing; an edit keeps its guid", async () => {
  const sent = [], ctx = { session: { pubkey: me } }
  const publish = async (_c, t) => { sent.push(t); return { event: { ...t, pubkey: me } } }
  await assert.rejects(publishShow(ctx, form, { show: null, slot: "free" }, { publish, find: async () => ({ show: {}, slot: "taken" }) }), { message: AS_ME_TAKEN })
  await assert.rejects(publishShow(ctx, form, { show: null, slot: "free" }, { publish, find: async () => ({ show: null, slot: "unknown" }) }), /Couldn't check/)
  assert.equal(sent.length, 0)
  const existing = finalizeEvent({ ...showTemplates(form, me, { guid: "keep-me" })[0], created_at: 1 }, sk)
  let asked = 0
  const taken = { list: null, slot: "taken", listKnown: true, silent: [] }
  await publishShow(ctx, { ...form, title: "Renamed" }, { show: existing, list: null, slot: "taken" }, { publish, find: async () => { asked++; return { ...taken, show: existing } } })
  assert.equal(asked, 1, "the list is read again; the edit isn't refused for the show it edits")
  assert.deepEqual(sent.map(t => t.kind), [10154, 10064, 10164])
  assert.deepEqual(tag(sent[0], "i"), ["i", "podcast:guid:keep-me"]); assert.deepEqual(tag(sent[0], "title"), ["title", "Renamed"])
  // Lists that no relay took are said, not hidden.
  const flaky = async (_c, t) => { if (t.kind !== 10154) throw new Error("no"); return { event: t } }
  await assert.rejects(publishShow(ctx, form, { show: existing, slot: "taken" }, { publish: flaky, find: async () => taken }), /list of shows didn't/)
})

test("U2: editing a show keeps its cohosts, its other websites and categories, and other apps' tags", async () => {
  const sent = [], ctx = { session: { pubkey: me } }
  const publish = async (_c, t) => { sent.push(t); return { event: { ...t, pubkey: me } } }
  const co = "c".repeat(64)
  const base = showTemplates(form, me, { guid: "keep-me" })[0]
  const tags = base.tags.filter(t => t[0] !== "alt")
  const existing = finalizeEvent({ ...base, created_at: 1, tags: [...tags, ["p", co, "cohost"], ["website", "https://second.example"],
    ["t", "music"], ["medium", "podcast"], ["alt", "x"]] }, sk)
  const edit = { ...showFormFrom(existing), title: "Renamed" }
  await publishShow(ctx, edit, { show: existing, list: null, slot: "taken" }, { publish, find: async () => ({ show: existing, list: null, slot: "taken", listKnown: true }) })
  const out = sent[0].tags
  assert.ok(out.some(t => t[0] === "p" && t[1] === co && t[2] === "cohost"), "cohost kept")
  assert.ok(out.some(t => t[0] === "website" && t[1] === "https://second.example"), "second website kept")
  assert.ok(out.some(t => t[0] === "t" && t[1] === "music"), "second category kept")
  assert.ok(out.some(t => t[0] === "medium" && t[1] === "podcast"), "another app's tag kept")
  assert.equal(out.filter(t => t[0] === "t").length, new Set(out.filter(t => t[0] === "t").map(t => t[1])).size, "no duplicate category")
  assert.deepEqual(out.at(-1)[0], "alt")
  assert.equal(out.filter(t => t[0] === "alt").length, 1)
})

// ---- A throwaway relay on 127.0.0.1: EVENT, REQ (kinds/authors), EOSE. ----
function throwawayRelay() {
  const events = []
  const wss = new WebSocketServer({ port: 0, host: "127.0.0.1" })
  wss.on("connection", ws => ws.on("message", raw => {
    const [type, a, ...filters] = JSON.parse(String(raw))
    if (type === "EVENT") { events.push(a); ws.send(JSON.stringify(["OK", a.id, true, ""])) }
    if (type === "REQ") {
      for (const ev of events) if (filters.some(f => (!f.kinds || f.kinds.includes(ev.kind)) && (!f.authors || f.authors.includes(ev.pubkey)))) ws.send(JSON.stringify(["EVENT", a, ev]))
      ws.send(JSON.stringify(["EOSE", a]))
    }
  }))
  return new Promise(r => wss.on("listening", () => r({ url: `ws://127.0.0.1:${wss.address().port}`, events, close: () => { for (const c of wss.clients) c.terminate(); wss.close() } })))
}

test("round trip on a throwaway relay: free before, the show and your list after, unknown when no relay answers", async () => {
  const relay = await throwawayRelay()
  after(() => { relay.close(); pool.close?.([relay.url]) })
  const ctx = { session: { pubkey: me }, account: { relays: { write: [relay.url], read: [] } } }
  const before = await findOwnShow(ctx, { ask: (u, f) => askRelay(u, f, 3000) })
  assert.deepEqual(before, { show: null, list: null, lists: [], slot: "free", listKnown: true, silent: [], down: [] })
  const publish = async (_c, t) => { const ev = finalizeEvent({ ...t }, sk); await Promise.any(pool.publish([relay.url], ev)); return { event: ev } }
  await publishShow(ctx, form, before, { publish, find: c => findOwnShow(c, { ask: (u, f) => askRelay(u, f, 3000) }) })
  assert.deepEqual(relay.events.map(e => e.kind), [10154, 10064, 10164])
  const now = await findOwnShow(ctx, { ask: (u, f) => askRelay(u, f, 3000) })
  assert.equal(now.slot, "taken"); assert.equal(now.show.pubkey, me); assert.ok(listedShows(now.list).has(me))
  await assert.rejects(publishShow(ctx, form, before, { publish, find: c => findOwnShow(c, { ask: (u, f) => askRelay(u, f, 3000) }) }), { message: AS_ME_TAKEN },
    "a second new show from a stale page doesn't replace the first")
  const dead = await findOwnShow({ ...ctx, account: { relays: { write: ["ws://127.0.0.1:1"], read: [] } } }, { ask: (u, f) => askRelay(u, f, 1000) })
  assert.equal(dead.slot, "unknown")
})

// ---- W1 #3 (web bug hunt 2026-12-22): a relay that times out never costs you the other shows in your list.
const signedList = (shows, at) => finalizeEvent({ kind: 10064, created_at: at, content: "", tags: shows.map(p => ["p", p]) }, sk)
/** An account on `answers`' relays: url -> askRelay's reply. `signed` fills with what publishShow sends. */
function showAccount(answers, { vault, listed } = {}) {
  const signed = [], relays = Object.keys(answers)
  const ctx = { session: { pubkey: me }, ...(vault ? { vault: { outbox: { query: async () => vault } } } : {}), account: { relays: { write: relays, read: [], ...(listed ? { listed } : {}) } } }
  return { ctx, signed, publish: async (_c, t) => { signed.push(t); return { event: t } }, find: c => findOwnShow(c, { ask: async url => answers[url] }) }
}
const yes = (...events) => ({ events, answered: true, connected: true })
const TIMED_OUT = { events: [], answered: false, connected: true }, DOWN = { events: [], answered: false, connected: false }
const myShow = finalizeEvent({ ...showTemplates(form, me, { guid: "g" })[0], created_at: 1 }, sk)

test("W1 #3: saving while the relay with your list times out signs nothing, and names the relay", async () => {
  const a = showAccount({ "wss://fast.example": yes(myShow), "wss://slow.example": TIMED_OUT })
  const found = await a.find(a.ctx)
  assert.equal(found.slot, "taken"); assert.equal(found.listKnown, false)
  await assert.rejects(publishShow(a.ctx, form, found, a), /no answer from slow\.example.*nothing was changed/)
  assert.deepEqual(a.signed, [])
  // An old copy elsewhere is no better: the silent relay may hold the newer one.
  const b = showAccount({ "wss://fast.example": yes(myShow, signedList([me], 5)), "wss://fast2.example": yes(), "wss://slow.example": TIMED_OUT })
  await assert.rejects(publishShow(b.ctx, form, await b.find(b.ctx), b), /couldn't be checked/)
  assert.deepEqual(b.signed, [])
  // A new show, too.
  const n = showAccount({ "wss://fast.example": yes(), "wss://slow.example": TIMED_OUT })
  await assert.rejects(publishShow(n.ctx, form, { show: null, list: null, slot: "free" }, n), /couldn't be checked/)
  assert.deepEqual(n.signed, [])
})

test("W1 #3: the list is read again at Save, so a page opened while the relay was silent keeps every show", async () => {
  const answers = { "wss://fast.example": yes(myShow), "wss://slow.example": TIMED_OUT }
  const a = showAccount(answers)
  const found = await a.find(a.ctx)
  answers["wss://slow.example"] = yes(signedList([other, me], 9))
  await publishShow(a.ctx, form, found, a)
  assert.deepEqual(a.signed.map(t => t.kind), [10154, 10064, 10164])
  for (const l of a.signed.slice(1)) assert.deepEqual([...listedShows(l)].sort(), [other, me].sort())
})

test("W1 #3: a relay that's down doesn't block a list the others hold, but does block 'no list'; a silent read relay doesn't count; the vault's copy is used", async () => {
  const held = signedList([other, me], 9)
  const a = showAccount({ "wss://one.example": yes(myShow, held), "wss://two.example": yes(), "wss://down.example": DOWN })
  await publishShow(a.ctx, form, await a.find(a.ctx), a)
  assert.deepEqual([...listedShows(a.signed[1])].sort(), [other, me].sort())
  const b = showAccount({ "wss://one.example": yes(myShow), "wss://two.example": yes(), "wss://down.example": DOWN })
  assert.equal((await b.find(b.ctx)).listKnown, false, "the one that's down may hold the only copy")
  const c = showAccount({ "wss://one.example": yes(myShow), "wss://reads.example": TIMED_OUT }, { listed: ["wss://one.example"], vault: [held] })
  const found = await c.find(c.ctx)
  assert.equal(found.listKnown, true); assert.equal(found.list.id, held.id)
})

test("the pages: routes #/show and #/episode, on the phone and the desktop, and the fan's Episode opens the episode form", async () => {
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /route === "show" && <PodcastShowScreen ctx=\{ctx\} \/>/); assert.match(main, /route === "episode" && <PodcastEpisodeScreen ctx=\{ctx\} \/>/)
  const desk = readFileSync(new URL("../src/desktop/DesktopShell.jsx", import.meta.url), "utf8")
  assert.match(desk, /view\.route === "episode" \? <PodcastEpisodeScreen ctx=\{ctx\} \/>/)
  const { FULL } = await import("../src/desktop/routes.js")
  assert.ok(FULL.has("show") && FULL.has("episode"))
  const ep = readFileSync(new URL("../src/screens/podcasts/PodcastEpisodeScreen.jsx", import.meta.url), "utf8")
  assert.match(ep, /href="#\/show">Start your show</, "no show yet: start one first")
})

test("every audio template signs as the local signer signs it (finalizeEvent, no created_at added): show, lists, episode, song", async () => {
  const { verifyEvent } = await import("nostr-tools/pure")
  const { songTemplate, EMPTY_SONG } = await import("../src/screens/song/song-publish.js")
  const templates = [...showTemplates(form, me), episodeTemplate({ ...EMPTY_EPISODE, title: "E" }, audio), songTemplate({ ...EMPTY_SONG, title: "S" }, audio, me)]
  for (const t of templates) {
    assert.ok(Number.isInteger(t.created_at) && t.created_at > 1.7e9, `kind ${t.kind} carries its created_at`)
    assert.ok(verifyEvent(finalizeEvent({ ...t }, sk)), `kind ${t.kind} signs`)
  }
})
