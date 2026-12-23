// The By person feed (net/by-person.js, readers/ByPersonScreen.jsx, napplet/reader-by-person.js): followed people with
// new notes, newest activity first; last seen per person on this browser; read from Haven /feed only.
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { WINDOW, KINDS, READ_LIMIT, counts, loadSeen, markSeen, newSince, personRows, preview, readByPerson, readPerson } from "../src/net/by-person.js"
import { byPersonRows, byPersonNotes, byPersonIntents, BY_PERSON_TOPIC } from "../src/napplet/reader-by-person.js"
import { freshenFeed } from "../src/net/by-person-sync.js"
import { FEED_ORDER } from "../src/net/feeds.js"
import { READER_DTAG } from "../src/napplet/first-party-list.js"

const hex = c => c.repeat(64)
const ME = hex("a"), ANN = hex("b"), BOB = hex("c"), STRANGER = hex("d")
const NOW = 1_800_000_000
let n = 0
const note = (pubkey, at, extra = {}) => ({ id: (++n).toString(16).padStart(64, "0"), pubkey, kind: 1, created_at: at, tags: [], content: "hi", sig: "s", ...extra })
const store = () => { const m = new Map(); return { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

test("the rows: followed people with new notes, counted, newest latest first", () => {
  const a1 = note(ANN, NOW - 500), a2 = note(ANN, NOW - 100), b1 = note(BOB, NOW - 50)
  const evs = [a1, a2, b1, a2, note(STRANGER, NOW - 10), note(ME, NOW - 10),
    note(ANN, NOW - 20, { tags: [["e", hex("f")]] }), // a reply: not counted
    note(ANN, NOW - 20, { kind: 6 }), // a repost: not counted
    note(BOB, NOW + 3600), // far in the future
    note(BOB, NOW - WINDOW - 5)] // older than the window
  const rows = personRows(evs, [ANN, BOB], {}, NOW)
  assert.deepEqual(rows.map(r => [r.pubkey, r.count, r.latest.id]), [[BOB, 1, b1.id], [ANN, 2, a2.id]])
  // A person seen after their notes stays listed with nothing new (user feedback f278dac8); seen between counts only
  // the newer ones.
  assert.deepEqual(personRows(evs, [ANN, BOB], { [BOB]: NOW - 10 }, NOW).map(r => [r.pubkey, r.count, r.latest.id]),
    [[BOB, 0, b1.id], [ANN, 2, a2.id]])
  assert.equal(personRows(evs, [ANN, BOB], { [ANN]: NOW - 200 }, NOW).find(r => r.pubkey === ANN).count, 1)
  assert.equal(newSince({}, ANN, NOW), NOW - WINDOW)
  // An article counts; a reply marked "mention" is a note.
  assert.equal(counts({ kind: 30023, tags: [] }), true)
  assert.equal(counts({ kind: 1, tags: [["e", hex("f"), "", "mention"]] }), true)
  assert.deepEqual(KINDS, [1, 30023])
})

test("last seen: per account, per person, on this browser; old entries pruned, junk ignored", () => {
  const s = store()
  assert.deepEqual(loadSeen(ME, s), {})
  markSeen(ME, ANN, NOW - 10, s, NOW)
  markSeen(ME, BOB, NOW - WINDOW - 100, s, NOW) // already outside the window: pruned
  markSeen(ME, ANN, NOW - 500, s, NOW) // never goes back
  markSeen(ME, "junk", NOW, s, NOW); markSeen("", ANN, NOW, s, NOW)
  assert.deepEqual(loadSeen(ME, s), { [ANN]: NOW - 10 })
  assert.deepEqual(loadSeen(BOB, s), {}, "another account's are its own")
  s.setItem("nv-by-person", "{not json"); assert.deepEqual(loadSeen(ME, s), {})
  s.setItem("nv-by-person", JSON.stringify({ [ME]: { [ANN]: "x", [BOB]: 5 } })); assert.deepEqual(loadSeen(ME, s), { [BOB]: 5 })
})

test("the preview line: one line, links shortened, articles by title, capped", () => {
  assert.equal(preview({ kind: 1, content: "gm\n\nfriends https://x.example/a.jpg https://x.example/page nostr:npub1" + "q".repeat(58) }), "gm friends 📷 🔗 …")
  assert.equal(preview({ kind: 30023, content: "# body", tags: [["title", "My post"]] }), "My post")
  const long = preview({ kind: 1, content: "w ".repeat(200) })
  assert.ok(long.length <= 140 && long.endsWith("…"))
})

test("reads: Haven /feed only, one query for the list, one per person page", async () => {
  const asked = []
  const vault = { feed: { query: async f => { asked.push(f); return [note(ANN, NOW - 5), note(ANN, NOW - 1, { tags: [["e", hex("f")]] })] } } }
  await readByPerson(vault, [ANN, BOB, ANN, "junk"], NOW)
  assert.deepEqual(asked[0], { kinds: KINDS, authors: [ANN, BOB], since: NOW - WINDOW, limit: READ_LIMIT })
  const one = await readPerson(vault, ANN, { until: 99 })
  assert.deepEqual(asked[1], { kinds: KINDS, authors: [ANN], limit: 100, until: 99 })
  assert.equal(one.length, 1, "replies left out")
  // Threaded View draws their replies too (under the start of each thread), newest first.
  const threaded = await readPerson(vault, ANN, { replies: true })
  assert.deepEqual(threaded.map(ev => ev.created_at), [NOW - 1, NOW - 5])
  assert.deepEqual(await readByPerson(vault, [], NOW), [])
  assert.deepEqual(await readPerson(vault, "junk"), [])
  assert.equal(asked.length, 3)
})

test("freshen: the Following sync, only when none ran lately, one at a time", async () => {
  const account = { follows: [ANN], relays: { read: ["wss://r.example"], write: [] } }
  let syncs = 0
  const sync = async () => { syncs++; await new Promise(r => setTimeout(r, 5)) }
  assert.equal(await freshenFeed({ vault: {}, me: ME, account }, { recently: () => true, sync }), false)
  assert.equal(await freshenFeed({ vault: {}, me: ME, account }, { recently: () => false, sync, online: () => false }), false)
  assert.equal(await freshenFeed({ vault: {}, me: ME, account: { follows: [] } }, { recently: () => false, sync }), false)
  assert.equal(syncs, 0)
  const opts = { recently: () => false, sync, fill: () => null }
  const both = await Promise.all([freshenFeed({ vault: {}, me: ME, account }, opts), freshenFeed({ vault: {}, me: ME, account }, opts)])
  assert.deepEqual(both, [true, true]); assert.equal(syncs, 1)
  let joined = 0
  assert.equal(await freshenFeed({ vault: {}, me: ME, account }, { recently: () => false, sync, fill: () => ({ join: async () => { joined++ } }) }), true)
  assert.equal(joined, 1); assert.equal(syncs, 1, "a first sign-in's fill is joined, not doubled")
})

test("the Reader's intents: its only; rows skip blocked people; opening a person marks them seen", async () => {
  const s = store(), regs = new Map(), told = []
  const bus = { register: r => { regs.set(r.actions[0], r); return () => regs.delete(r.actions[0]) } }
  const call = (a, p, from = { dTag: READER_DTAG }) => regs.get(a).deliver(p, from)
  const evs = [note(ANN, NOW - 30), note(BOB, NOW - 20)]
  const vault = { feed: { query: async f => evs.filter(e => f.authors.includes(e.pubkey)) } }
  const rows = await byPersonRows({ vault, me: ME, follows: [ANN, BOB], blocked: () => new Set([BOB]), storage: s, now: NOW })
  assert.deepEqual(rows.map(r => r.pubkey), [ANN])
  assert.equal((await byPersonNotes({ vault, me: ME, pubkey: ANN, until: 50, storage: s, now: NOW })).length, 1)
  assert.deepEqual(loadSeen(ME, s), {}, "an Older page doesn't mark seen")
  await byPersonNotes({ vault, me: ME, pubkey: ANN, storage: s, now: NOW })
  assert.deepEqual(loadSeen(ME, s), { [ANN]: NOW })
  assert.deepEqual(await byPersonNotes({ vault, me: ME, pubkey: "x", storage: s, now: NOW }), [])
  const off = byPersonIntents({ bus, ctx: () => ({ vault, me: BOB, follows: [ANN], now: NOW }), blocked: () => new Set(), freshen: async () => true, tell: () => told.push(1) })
  for (const a of ["rows", "notes"]) assert.deepEqual(await call(a, {}, { dTag: "nv-media" }), { ok: false, error: "the Reader's only" })
  assert.equal((await call("rows", {})).data.rows.length, 1)
  await new Promise(r => setTimeout(r, 0))
  assert.deepEqual(told, [1], "a sync that ran tells the Reader")
  off(); assert.equal(regs.size, 0)
  assert.equal(BY_PERSON_TOPIC, "nv.byperson.changed")
})

test("the wiring: picker place, phone reader, Reader napplet, shell pane, boot sheet", () => {
  const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
  assert.equal(FEED_ORDER.indexOf("byperson"), FEED_ORDER.indexOf("following") + 1, "right under Following")
  assert.match(read("src/readers/index.js"), /\{ id: "byperson", label: "By person", Screen: ByPersonScreen \}/)
  assert.match(read("src/components/FeedPickerMenu.jsx"), /\n {2}byperson: "/)
  assert.match(read("src/styles/boot-sheets.js"), /import "\.\/by-person\.css"/)
  const html = read("napplets/reader/index.html")
  assert.match(html, /\["following", "Following"\], \["byperson", "By person"\]/)
  assert.match(html, /if \(mode === "byperson"\) return showByPerson\(\)/)
  assert.match(html, /n\.inc\?\.on\?\.\("nv\.byperson\.changed"/)
  const pane = read("src/napplet/ReaderPane.jsx")
  assert.match(pane, /byPersonIntents\(\{/)
  assert.match(pane, /offByPerson\(\)/)
  // No relay of its own: the screen reads /feed and refreshes through the Following feed's sync and watch.
  const screen = read("src/readers/ByPersonScreen.jsx")
  assert.doesNotMatch(screen, /querySync|subscribeMany/)
  assert.match(screen, /watchFollowing\(\{ vault, follows, relays, outboxes/)
  assert.match(screen, /freshenFeed\(/)
})

test("every note in a person's list has the full action bar, threaded too (Logen 2026-12-14 c1bef998)", () => {
  const read = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
  // The phone layout: their notes are drawn open (NoteCard with NoteActions), not lines to tap open first.
  assert.match(read("src/readers/ByPersonScreen.jsx"), /<FeedRows notes=\{notes\} layout=\{layout\} fetchRoots=\{fetchRoots\} fullBy=\{pubkey\} \/>/)
  const rows = read("src/components/FeedRows.jsx")
  assert.match(rows, /<Threads [^>]*fullBy=\{fullBy\}/)
  assert.match(rows, /FeedThreadCardMemo [^>]*fullBy=\{fullBy\}/)
  assert.match(read("src/components/FeedThreadCard.jsx"), /\(openId && openId === shownId\(note\)\) \|\| \(fullBy && note\.pubkey === fullBy\)\s*\? <OpenNote [^>]*tapped=\{!fullBy \|\| note\.pubkey !== fullBy\}/)
  // Always open isn't opened by a tap: no room is made under the list for it (Tron, 2026-12-23).
  assert.match(read("src/components/FeedThreadCard.jsx"), /data-tap-open=\{tapped \? shownId\(note\) : undefined\}/)
  // The Reader napplet's person list uses the Following card, actions and all.
  const html = read("napplets/reader/index.html")
  assert.match(html, /\$\("list"\)\.replaceChildren\(bar, \.\.\.evs\.map\(ev => card\(ev\)\)\)/)
  assert.match(html, /acts\.append\(reply, ACT\("⟲", "Repost"/)
})

test("reposts (issue #3977): with the Reposts switch on, a follow's reposts sit under them, read and previewed as reposts", async () => {
  const inner = finalizeEvent({ kind: 1, created_at: NOW - 900, tags: [], content: "original  words" }, generateSecretKey())
  const rp = note(ANN, NOW - 30, { kind: 6, content: JSON.stringify(inner), tags: [["e", inner.id], ["p", STRANGER]] })
  const bare = note(BOB, NOW - 40, { kind: 16, content: "", tags: [["e", hex("9")], ["k", "20"]] })
  const a1 = note(ANN, NOW - 100), mine = note(ME, NOW - 10, { kind: 6, content: "" })
  const evs = [a1, rp, bare, mine]
  // Off (the default): left out, as before.
  assert.deepEqual(personRows(evs, [ANN, BOB], {}, NOW).map(r => r.pubkey), [ANN])
  // On: the reposter's row, counted, newest first; not your own.
  const rows = personRows(evs, [ANN, BOB], { [ANN]: NOW - 50 }, NOW, { reposts: true })
  assert.deepEqual(rows.map(r => [r.pubkey, r.count, r.latest.id]), [[ANN, 1, rp.id], [BOB, 1, bare.id]])
  assert.equal(counts(rp), false)
  assert.equal(counts(rp, true), true)
  assert.equal(preview(rp), "Reposted: original words")
  assert.equal(preview(bare), "Reposted a note")
  // Unsigned embedded text is never previewed.
  assert.equal(preview(note(ANN, NOW, { kind: 6, content: JSON.stringify({ ...inner, content: "forged" }) })), "Reposted a note")
  // Reads ask /feed for the repost kinds only when the switch is on.
  const asked = []
  const vault = { feed: { query: async f => { asked.push(f.kinds); return [a1, rp] } } }
  await readByPerson(vault, [ANN], NOW)
  await readByPerson(vault, [ANN], NOW, { reposts: true })
  assert.deepEqual(asked, [[1, 30023], [1, 30023, 6, 16]])
  assert.deepEqual((await readPerson(vault, ANN)).map(e => e.id), [a1.id])
  assert.deepEqual((await readPerson(vault, ANN, { reposts: true })).map(e => e.id), [rp.id, a1.id])
})

test("the By person screen follows the Feed's Reposts switch, and the Feed shows that switch for By person", () => {
  const screen = readFileSync(new URL("../src/readers/ByPersonScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /onFilters\(\(\) => setReposts\(loadFilters\(\)\.reposts\)\)/)
  assert.match(screen, /readPerson\(ctx\.vault, pubkey, \{ until, replies: threaded, reposts, hide:/)
  const feed = readFileSync(new URL("../src/screens/FeedScreen.jsx", import.meta.url), "utf8")
  assert.match(feed, /choice\.mode === "byperson" \? \["reposts"\]/)
  const css = readFileSync(new URL("../src/styles/feeds.css", import.meta.url), "utf8")
  assert.match(css, /\.feed-tool\.on\[data-toggle="reposts"\] \{ background:/)
  assert.match(css, /\.feed-tool\[data-toggle="reposts"\]:not\(\.on\)::after/)
})

test("reposts of a blocked person's note, or of one with a muted word, never list, preview or open (Tron #3983)", async () => {
  const { isBlockedNote } = await import("../src/net/blocks.js")
  const sk = generateSecretKey(), blockedPk = getPublicKey(sk), other = generateSecretKey()
  const blocked = Object.assign(new Set([blockedPk]), { words: ["secret"], hashtags: new Set(), threads: new Set() })
  const hide = ev => isBlockedNote(ev, blocked)
  const innerOf = (key, content) => JSON.stringify(finalizeEvent({ kind: 1, created_at: NOW - 900, tags: [], content }, key))
  // The blocked author named only by the signed inner note (no p tag), as Tron's proof had it.
  const ofBlocked = note(BOB, NOW - 30, { kind: 6, content: innerOf(sk, "text from the blocked person"), tags: [["e", hex("e")]] })
  const bareOfBlocked = note(BOB, NOW - 31, { kind: 6, content: "", tags: [["e", hex("8")], ["p", blockedPk]] })
  const mutedWord = note(ANN, NOW - 40, { kind: 6, content: innerOf(other, "the secret plan"), tags: [["e", hex("5")]] })
  const fine = note(ANN, NOW - 50, { kind: 6, content: innerOf(other, "a fine note"), tags: [["e", hex("6")]] })
  const evs = [ofBlocked, bareOfBlocked, mutedWord, fine]
  // Without the check (Tron's proof) the blocked person's text would be the preview.
  assert.equal(personRows(evs, [ANN, BOB], {}, NOW, { reposts: true })[0].latest.id, ofBlocked.id)
  const rows = personRows(evs, [ANN, BOB], {}, NOW, { reposts: true, hide })
  assert.deepEqual(rows.map(r => [r.pubkey, r.latest.id, r.count]), [[ANN, fine.id, 1]])
  const vault = { feed: { query: async f => evs.filter(e => f.authors.includes(e.pubkey)) } }
  assert.deepEqual((await readPerson(vault, BOB, { reposts: true, hide })).map(e => e.id), [])
  assert.deepEqual((await readPerson(vault, ANN, { reposts: true, replies: true, hide })).map(e => e.id), [fine.id])
  const screen = readFileSync(new URL("../src/readers/ByPersonScreen.jsx", import.meta.url), "utf8")
  assert.match(screen, /reposts: withReposts, hide \}/)
  assert.match(screen, /hide: ev => isBlockedNote\(ev, blocked\)/)
})
