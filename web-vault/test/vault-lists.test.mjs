// Vault tab lists: the "Vault" activity lines folded as the phone folds them (VaultActivity.lines), the Notes /
// Articles / Highlights filters, pictures for Media, Likes and Zaps received or given, and followers from kind 3
// lists. Throwaway keys and fake Haven routes: nothing is published.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { itemsFor,
  MODES, FILTERS, CLEARABLE, nextFilter, validFilter, defaultFilter, isMode, imagesOf, previewOf, activityRows, activityFilter, notesFor, articlesFor, isRecipe,
  highlightsFor, highlightSource, mediaFor, likesFor, zapsFor, zapSender, followersOf, followersFilter, followersInWeb, followersSeenAt, markFollowersSeen,
  readOwn, readInbound, fetchOwnExtras, fetchVault, INBOUND_KINDS,
} from "../src/net/vault-lists.js"

const keys = new Map()
const person = () => { const sk = generateSecretKey(), pk = getPublicKey(sk); keys.set(pk, sk); return pk }
const ME = person(), ALICE = person(), BOB = person(), CAROL = person()
const N1 = "1".repeat(64), N2 = "2".repeat(64)
let seq = 0
const ev = (kind, pubkey, tags = [], content = "", created_at = 1000 + ++seq) => ({ id: `${kind}-${pubkey.slice(0, 1)}-${seq}`.padEnd(64, "0"), kind, pubkey, tags, content, created_at })
// Signed by the sender, paying `to` (the user unless said otherwise).
const zapReq = (sender, tags = [], content = "", to = ME) => JSON.stringify(finalizeEvent({ kind: 9734, created_at: 1000, tags: [["p", to], ...tags], content }, keys.get(sender)))
const mine = [{ ...ev(1, ME, [], "my first note https://x.io/a.jpg"), id: N1 }, { ...ev(1, ME, [], "my second"), id: N2 }]

test("modes and filters are the phone's, in its order, each with a default", () => {
  assert.deepEqual(MODES.map(m => m.id), ["activity", "notes", "articles", "highlights", "media", "likes", "zaps", "followers"])
  assert.equal(MODES[0].title, "Recent")
  for (const m of MODES) assert.equal(typeof defaultFilter(m.id), "string")
  assert.equal(defaultFilter("media"), "", "no filter on is All media")
  assert.deepEqual(FILTERS.media.map(f => f.id), ["photos", "videos", "gifs", "audio", "notes"])
  assert.equal(FILTERS.likes.map(f => f.title).join(", "), "Likes received, Likes given")
  assert.ok(isMode("notes") && !isMode("dashboard") && !isMode(undefined))
})

test("pictures come from imeta tags first, then bare links; the preview leaves them out", () => {
  const n = ev(1, ME, [["imeta", "url https://img.io/one.png", "m image/png"]], "look  https://img.io/two.jpg\nand https://img.io/one.png text")
  assert.deepEqual(imagesOf(n), ["https://img.io/one.png", "https://img.io/two.jpg"])
  assert.equal(previewOf(n), "look and text")
  const a = ev(30023, ME, [["title", "A title"], ["summary", "S"]], "body")
  assert.equal(previewOf(a), "A title")
  assert.equal(previewOf(ev(30023, ME, [["summary", "Only summary"]], "body")), "Only summary")
})

test("likes, reposts and plain zaps on one of your notes fold into one line each; a zap with words stands alone", () => {
  const inbound = [
    ev(7, ALICE, [["e", N1], ["p", ME]], "+"),
    ev(7, BOB, [["e", N1], ["p", ME]], "🔥"),
    ev(6, CAROL, [["e", N1], ["p", ME]]),
    ev(9735, "f".repeat(64), [["p", ME], ["e", N1], ["description", zapReq(ALICE, [["e", N1]])], ["bolt11", "lnbc210n1"]]),
    ev(9735, "f".repeat(64), [["p", ME], ["e", N1], ["description", zapReq(BOB, [["e", N1]])], ["bolt11", "lnbc210n1"]]),
    ev(9735, "f".repeat(64), [["p", ME], ["e", N2], ["description", zapReq(CAROL, [["e", N2]], "great post")], ["bolt11", "lnbc1u1"]]),
  ]
  const rows = activityRows(inbound, ME, { mine })
  const like = rows.find(r => r.kind === "like")
  assert.equal(like.actors.length, 2)
  assert.deepEqual(like.emojis, ["❤️", "🔥"])
  assert.equal(like.openId, N1)
  assert.equal(like.preview, "my first note")
  assert.deepEqual(like.images, ["https://x.io/a.jpg"])
  const repost = rows.find(r => r.kind === "repost")
  assert.deepEqual(repost.actors, [CAROL])
  const zaps = rows.filter(r => r.kind === "zap")
  assert.equal(zaps.length, 2)
  const folded = zaps.find(z => z.openId === N1)
  assert.equal(folded.sats, 42)
  assert.equal(folded.actors.length, 2)
  const worded = zaps.find(z => z.openId === N2)
  assert.deepEqual(worded.actors, [CAROL])
  assert.equal(worded.preview, "great post")
  assert.equal(worded.sats, 100)
  // Newest first; the line's time is its newest event's.
  assert.ok(rows.every((r, i) => !i || rows[i - 1].created_at >= r.created_at))
})

test("replies, mentions and quotes are their own lines; what doesn't tag you or isn't about your note is left out", () => {
  const inbound = [
    ev(1, ALICE, [["e", N1, "", "reply"], ["p", ME]], "a reply"),
    ev(1, BOB, [["p", ME]], "a mention"),
    ev(1, CAROL, [["q", N1], ["p", ME]], "quoting you"),
    ev(1, CAROL, [["p", ALICE]], "not for you"),
    ev(7, ALICE, [["e", "9".repeat(64)], ["p", ME], ["p", BOB]], "+"), // a like on a note that isn't yours (last p: its author, NIP-25)
    ev(6, BOB, [["p", ME]]), // a repost with no target
    ev(1, ME, [["p", ME]], "me tagging me"),
  ]
  const rows = activityRows(inbound, ME, { mine })
  assert.deepEqual(rows.map(r => r.kind).sort(), ["mention", "quote", "reply"])
  assert.equal(rows.find(r => r.kind === "quote").preview, "quoting you")
  assert.deepEqual(rows.filter(r => activityFilter(r, "mentions")).length, 3)
  assert.ok(rows.every(r => activityFilter(r, "all")))
})

test("articles and highlights tagging you are lines; follows on one day fold into one line", () => {
  const inbound = [ev(30023, ALICE, [["p", ME], ["title", "On you"]], "…"), ev(9802, BOB, [["p", ME]], "a quote")]
  const day = Math.floor(Date.UTC(2026, 9, 14, 12) / 1000)
  const follows = [{ pubkey: ALICE, at: day }, { pubkey: BOB, at: day + 60 }, { pubkey: CAROL, at: day + 3 * 86400 }, { pubkey: ME, at: day }]
  const rows = activityRows(inbound, ME, { mine, follows })
  assert.deepEqual(rows.map(r => r.kind).sort(), ["article", "follow", "follow", "highlight"])
  const sameDay = rows.find(r => r.kind === "follow" && r.actors.length === 2)
  assert.deepEqual(sameDay.actors, [BOB, ALICE]) // newest first within the line
  assert.equal(sameDay.created_at, day + 60)
  assert.equal(rows.find(r => r.kind === "article").preview, "On you")
})

test("blocked people are left out of every line; a like from only blocked people disappears", () => {
  const inbound = [ev(7, ALICE, [["e", N1], ["p", ME]], "+"), ev(1, ALICE, [["p", ME]], "hi"), ev(1, BOB, [["p", ME]], "hello")]
  const rows = activityRows(inbound, ME, { mine, blocked: new Set([ALICE]) })
  assert.deepEqual(rows.map(r => r.kind), ["mention"])
  assert.deepEqual(rows[0].actors, [BOB])
})

test("notes: all is yours plus the ones tagging you, mine is yours, tagged is theirs; a seen id isn't repeated", () => {
  const own = [...mine, ev(6, ME, [["e", N1]]), ev(30023, ME, [["title", "x"]])]
  const inbound = [ev(1, ALICE, [["p", ME]], "tagging you"), ev(1, BOB, [["p", CAROL]], "not you"), mine[0]]
  assert.equal(notesFor(own, inbound, ME, "all").length, 4)
  assert.equal(notesFor(own, inbound, ME, "mine").length, 3)
  assert.deepEqual(notesFor(own, inbound, ME, "tagged").map(n => n.pubkey), [ALICE])
  assert.equal(notesFor(own, inbound, ME, "tagged", new Set([ALICE])).length, 0)
})

test("articles: recipes are the ones tagged zapcooking or nostrcooking", () => {
  const own = [ev(30023, ME, [["title", "Soup"], ["t", "zapcooking"]]), ev(30023, ME, [["title", "Essay"]]), ev(1, ME, [], "note")]
  const inbound = [ev(30023, ALICE, [["p", ME], ["t", "NostrCooking"]])]
  assert.equal(articlesFor(own, inbound, ME, "all").length, 3)
  assert.deepEqual(articlesFor(own, inbound, ME, "recipes").map(a => a.pubkey), [ALICE, ME])
  assert.ok(isRecipe(own[0]) && !isRecipe(own[1]))
})

test("highlights: yours and the ones tagging you, with the source they came from", () => {
  const own = [ev(9802, ME, [["r", "https://a.io/post"]], "quoted")]
  const inbound = [ev(9802, ALICE, [["p", ME], ["a", "30023:x:y"]], "yours quoted")]
  assert.equal(highlightsFor(own, inbound, ME, "all").length, 2)
  assert.equal(highlightsFor(own, inbound, ME, "mine").length, 1)
  assert.equal(highlightSource(own[0]), "https://a.io/post")
  assert.equal(highlightSource(inbound[0]), "30023:x:y")
  assert.equal(highlightSource(ev(9802, ME, [], "")), "")
})

test("media: every picture in your notes and articles once, newest first, with the note it is in", () => {
  const own = [
    ev(1, ME, [], "https://x.io/old.jpg", 10),
    ev(1, ME, [["imeta", "url https://x.io/new.png"]], "https://x.io/new.png", 30),
    ev(30023, ME, [], "https://x.io/old.jpg https://x.io/art.webp", 20),
    ev(7, ME, [], "https://x.io/not-a-note.jpg", 40),
  ]
  const m = mediaFor(own)
  assert.deepEqual(m.map(p => p.url), ["https://x.io/new.png", "https://x.io/old.jpg", "https://x.io/art.webp"])
  assert.equal(m[1].noteId, own[2].id)
})

test("likes: received folds others' reactions per note; given lists your own reactions", () => {
  const own = [ev(7, ME, [["e", N1], ["p", ALICE]], "+"), ev(1, ME, [], "x")]
  const inbound = [ev(7, ALICE, [["e", N1], ["p", ME]], "+"), ev(7, BOB, [["e", N1], ["p", ME]], "🤙"), ev(7, CAROL, [["e", N2], ["p", ME]], "+"), ev(1, ALICE, [["p", ME]], "no")]
  const received = likesFor(own, inbound, ME, "received")
  assert.equal(received.length, 2)
  assert.equal(received.find(r => r.noteId === N1).who.length, 2)
  const given = likesFor(own, inbound, ME, "given")
  assert.equal(given.length, 1)
  assert.deepEqual(given[0].who, [ME])
  assert.equal(given[0].noteId, N1)
  assert.equal(likesFor(own, inbound, ME, "received", new Set([CAROL])).length, 1)
})

test("zaps: received are receipts on your notes; given are receipts whose request you signed", () => {
  const LN = "f".repeat(64)
  const inbound = [ev(9735, LN, [["p", ME], ["e", N1], ["description", zapReq(ALICE, [["e", N1]])], ["bolt11", "lnbc210n1"]])]
  const given = [
    ev(9735, LN, [["p", ALICE], ["P", ME], ["e", N2], ["description", zapReq(ME, [["e", N2]], "", ALICE)], ["bolt11", "lnbc1u1"]]),
    ev(9735, LN, [["p", ALICE], ["P", ME], ["description", zapReq(BOB, [], "", ALICE)]]), // a forged P: the request says Bob
    ev(9735, LN, [["p", ALICE], ["P", ME], ["description", JSON.stringify({ kind: 9734, pubkey: ME, tags: [["p", ALICE]], content: "" })]]), // unsigned, in my name
  ]
  const r = zapsFor(given, inbound, ME, "received")
  assert.equal(r.length, 1)
  assert.equal(r[0].sats, 21)
  const g = zapsFor(given, inbound, ME, "given")
  assert.equal(g.length, 1)
  assert.equal(g[0].to, ALICE)
  assert.equal(g[0].noteId, N2)
  assert.equal(g[0].sats, 100)
  assert.equal(zapSender(given[1]), "", "the P tag disagrees with the request: nobody")
  assert.equal(zapSender(given[2]), "", "an unsigned request names nobody")
  assert.equal(zapSender(given[0]), ME)
})

test("followers: each author's newest list counts, only while it still names you; newest first", () => {
  const lists = [
    ev(3, ALICE, [["p", ME]], "", 100),
    ev(3, ALICE, [["p", BOB]], "", 200), // unfollowed
    ev(3, BOB, [["p", ME]], "", 150),
    ev(3, BOB, [["p", ME], ["p", CAROL]], "", 50), // older
    ev(3, CAROL, [["p", ME]], "", 300),
    ev(3, ME, [["p", ME]], "", 400),
    ev(1, CAROL, [["p", ME]], "", 500),
  ]
  const f = followersOf(lists, ME)
  assert.deepEqual(f, [{ pubkey: CAROL, at: 300 }, { pubkey: BOB, at: 150 }])
  assert.deepEqual(followersOf(lists, ME, new Set([CAROL])).map(x => x.pubkey), [BOB])
  // No network (null) checks nobody: everyone is in the list.
  assert.equal(followersFilter(f, "", ME).length, 2)
  assert.equal(followersFilter(f, "outside", ME).length, 0)
})

test("followers: the list is your web, ··· Outside is the rest; an empty web puts everyone outside", () => {
  const f = [{ pubkey: CAROL, at: 300 }, { pubkey: BOB, at: 150 }, { pubkey: ALICE, at: 100 }]
  const web = new Set([BOB])
  assert.deepEqual(followersFilter(f, "", ME, web).map(x => x.pubkey), [BOB])
  assert.deepEqual(followersFilter(f, "outside", ME, web).map(x => x.pubkey), [CAROL, ALICE])
  assert.deepEqual(followersInWeb(f, ME, web).map(x => x.pubkey), [BOB])
  assert.deepEqual(followersInWeb(f, ME, new Set()), [], "fails closed, as the Vault list does")
})

test("a follower outside your web is no follow line (and so no notification)", () => {
  const day = Math.floor(Date.UTC(2026, 9, 14, 12) / 1000)
  const follows = [{ pubkey: ALICE, at: day }, { pubkey: BOB, at: day + 60 }]
  const rows = activityRows([], ME, { follows, trusted: new Set([ALICE]) })
  assert.deepEqual(rows.filter(r => r.kind === "follow").flatMap(r => r.actors), [ALICE])
})

test("the followers seen mark is per account in storage", () => {
  const store = new Map()
  const storage = { getItem: k => store.get(k) ?? null, setItem: (k, v) => store.set(k, v) }
  assert.equal(followersSeenAt(ME, storage), 0)
  markFollowersSeen(ME, 1234, storage)
  assert.equal(followersSeenAt(ME, storage), 1234)
  assert.equal(followersSeenAt(ALICE, storage), 0)
})

test("reading: own from the outbox, inbound from the inbox when there is one, and fetched events kept in it", async () => {
  const asked = []
  const kept = []
  const vault = {
    outbox: { query: async f => { asked.push(["outbox", f]); return [mine[0], mine[0], mine[1]].filter(e => !f.ids || f.ids.includes(e.id)) } },
    inbox: { query: async f => { asked.push(["inbox", f]); return [ev(7, ALICE, [["e", N1], ["p", ME]], "+")] }, event: async e => { kept.push(e.id); return { ok: true } } },
    feed: { query: async () => [] },
  }
  assert.equal((await readOwn(vault, ME)).length, 2) // the duplicate dropped
  assert.deepEqual(asked[0][1].authors, [ME])
  assert.equal((await readInbound(vault, ME)).length, 1)
  assert.deepEqual(asked[1][1], { kinds: INBOUND_KINDS, "#p": [ME], limit: 500 })
  assert.deepEqual(await readInbound({ outbox: vault.outbox }, ME), [])
})

test("every filter has a title; the long ones a short pill form", () => {
  for (const list of Object.values(FILTERS)) for (const f of list) {
    assert.ok(f.title.length > 0)
    if (f.pill !== undefined) assert.ok(f.pill.length < f.title.length)
  }
  assert.equal(typeof fetchOwnExtras, "function")
})

test("the Vault draws each answer as it lands: inbound shows while zaps given are still being checked", async () => {
  const seen = []
  let finishGiven
  const given = new Promise(r => { finishGiven = r })
  const fetchers = {
    fetchInbound: async (v, me, r, o) => { o.on(["reply"]); return ["reply"] },
    fetchFollowerLists: async (me, r, o) => { o.on(["list"]); return ["list"] },
    fetchGivenZaps: (me, r, o) => given.then(g => { o.on(g); return g }),
    fetchOwnExtras: async () => 0,
  }
  const done = fetchVault({}, "me", [], { fetchers, on: { inbound: e => seen.push(["inbound", e]), lists: l => seen.push(["lists", l]), given: g => seen.push(["given", g]) } })
  await new Promise(r => setTimeout(r, 20))
  assert.deepEqual(seen, [["inbound", ["reply"]], ["lists", ["list"]]], "inbound and followers waited on zaps given")
  finishGiven(["zap"])
  assert.equal(await done, null)
  assert.deepEqual(seen.at(-1), ["given", ["zap"]])
})

test("a Vault fetch that fails is reported once the rest are in, and does not hold back the others", async () => {
  const seen = []
  const fetchers = { fetchInbound: async () => { throw new Error("no relay") }, fetchFollowerLists: async (me, r, o) => { o.on(["list"]); return ["list"] }, fetchGivenZaps: async () => [], fetchOwnExtras: async () => 0 }
  const err = await fetchVault({}, "me", [], { fetchers, on: { lists: l => seen.push(l) } })
  assert.equal(err?.message, "no relay")
  assert.deepEqual(seen, [["list"]])
})

// Logen 2026-11-04 (RESEARCH/NV_TOOLBAR_FILTER_AUDIT.md): All is never a button, the lit filter clears; Notes @, the
// Articles/Highlights @ and ? are gone; Outside moves to the Vault page's ···; Recipes is a radio; two up front at most.
test("the filter trim: no All button, the lit one clears, two up front, extras in ···", () => {
  const ids = m => FILTERS[m].map(f => f.id)
  assert.deepEqual(ids("activity"), ["mentions", "outside"])
  assert.deepEqual(ids("notes"), ["mine"])
  assert.deepEqual(ids("articles"), ["mine", "recipes"])
  assert.deepEqual(ids("highlights"), ["mine"])
  for (const m of Object.keys(FILTERS)) {
    assert.ok(!FILTERS[m].some(f => f.id === "all" && CLEARABLE.has(m)), `${m}: no All button`)
    assert.ok(!FILTERS[m].some(f => f.id === "tagged"), `${m}: no Mentions filter but the Vault page's`)
    const upFront = FILTERS[m].filter(f => !f.more && !f.group).length + (FILTERS[m].some(f => f.group) ? 1 : 0)
    assert.ok(upFront <= 2, `${m}: ${upFront} up front`)
  }
  assert.ok(FILTERS.activity.find(f => f.id === "outside").more, "Outside sits in the Vault page's ···")
  assert.ok(FILTERS.media.find(f => f.id === "notes").more, "In your notes sits in Media's ···")
  assert.ok(FILTERS.followers.find(f => f.id === "outside").more, "Outside sits in Followers' ···")
  for (const m of ["activity", "notes", "articles", "highlights", "media", "followers"]) assert.equal(defaultFilter(m), "")
  assert.equal(defaultFilter("likes"), "received")
  assert.equal(nextFilter("notes", "mine", "mine"), "", "the lit one, tapped again: All")
  assert.equal(nextFilter("notes", "", "mine"), "mine")
  assert.equal(nextFilter("articles", "mine", "recipes"), "recipes", "a radio: Recipes replaces Yours")
  assert.equal(nextFilter("likes", "received", "received"), "received", "Likes keeps one of its two on")
  assert.equal(validFilter("notes", "tagged"), "", "a filter kept from before the trim falls back")
  assert.equal(validFilter("media", "all"), "")
  assert.equal(validFilter("followers", "all"), "", "New / All folded into the list (Logen 2026-11-14)")
  assert.equal(validFilter("followers", "new"), "")
  assert.equal(nextFilter("followers", "outside", "outside"), "", "Outside tapped again: back to your web")
})

test("Articles: Yours is your own only; Recipes takes yours and the ones tagging you", () => {
  const own = [ev(30023, ME, [["t", "zapcooking"]]), ev(30023, ME)]
  const tagging = [ev(30023, ALICE, [["t", "nostrcooking"], ["p", ME]])]
  assert.deepEqual(articlesFor(own, tagging, ME, "mine").map(e => e.pubkey), [ME, ME])
  const recipes = articlesFor(own, tagging, ME, "recipes")
  assert.equal(recipes.length, 2)
  assert.ok(recipes.every(isRecipe))
  assert.equal(articlesFor(own, tagging, ME, "").length, 3)
})

test("Outside your web: only what tags you from outside your network; the plain list still leaves it out", () => {
  const trusted = new Set([ALICE])
  const inbound = [ev(1, ALICE, [["p", ME]], "from my web"), ev(1, BOB, [["p", ME]], "from outside"), ev(1, BOB, [], "not tagging me"),
    ev(7, BOB, [["e", "f".repeat(64)], ["p", ME]], "+")]
  const plain = activityRows(inbound, ME, { trusted })
  assert.deepEqual(plain.map(r => r.actors[0]), [ALICE])
  const outside = activityRows(inbound, ME, { trusted, outside: true })
  assert.deepEqual(outside.map(r => [r.actors[0], r.preview]), [[BOB, "from outside"]])
  // Fails closed (Logen 2026-11-04): with no web yet everyone else is outside, so the plain list has no one's notes.
  assert.deepEqual(activityRows(inbound, ME, { trusted: new Set(), outside: true }).map(r => r.actors[0]).sort(), [ALICE, BOB].sort())
  assert.deepEqual(activityRows(inbound, ME, { trusted: new Set() }), [])
  assert.deepEqual(activityRows(inbound, ME, { outside: true }), [], "no network given: nobody is outside")
})

test("the Notes, Articles and Highlights tabs leave out what tags you from outside your web, as Activity does", () => {
  const trusted = new Set([ALICE])
  const inbound = [ev(1, ALICE, [["p", ME]], "from my web"), ev(1, BOB, [["p", ME]], "from outside"),
    ev(30023, BOB, [["p", ME], ["d", "x"]], "an outside article"), ev(9802, BOB, [["p", ME]], "an outside highlight")]
  assert.deepEqual(itemsFor("notes", "all", { inbound, me: ME, trusted }).map(e => e.content), ["from my web"])
  assert.deepEqual(itemsFor("articles", "all", { inbound, me: ME, trusted }), [])
  assert.deepEqual(itemsFor("highlights", "all", { inbound, me: ME, trusted }), [])
  assert.equal(itemsFor("notes", "all", { inbound, me: ME, trusted: new Set() }).length, 0, "no web yet: fails closed")
})

test("cutPreview: about 140 characters, never inside a nostr: reference", async () => {
  const { cutPreview } = await import("../src/net/vault-lists.js")
  const { npubEncode } = await import("nostr-tools/nip19")
  assert.equal(cutPreview("short"), "short")
  assert.equal(cutPreview("a".repeat(150)), "a".repeat(140) + "…")
  const ref = `nostr:${npubEncode(ALICE)}`
  const text = `${"x".repeat(130)} ${ref} and more`
  const out = cutPreview(text)
  assert.ok(out.includes(ref), "the npub the cut landed in is kept whole")
  assert.equal(out, `${"x".repeat(130)} ${ref}…`)
  assert.equal(cutPreview(`${"x".repeat(130)} ${ref}`), `${"x".repeat(130)} ${ref}`, "no … when the reference ends the text")
})
