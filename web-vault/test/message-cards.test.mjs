// A link in a message is a card that asks nobody until it is tapped (components/MessageCard.jsx, net/message-ref-load.js).
// Draws the real bubble text in a small fake DOM with every way out to the network counted: fetch, WebSocket, Image,
// XMLHttpRequest, EventSource, sendBeacon, and any element with an address to load.
import test, { after, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { createServer } from "vite"
import { h, render } from "preact"
import { act } from "preact/test-utils"
import * as nip19 from "nostr-tools/nip19"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"

let asked = []
class Node {
  constructor(nodeType, localName) { this.nodeType = nodeType; this.localName = localName; this.childNodes = []; this.parentNode = null; this.style = { setProperty() {} }; this.attributes = {}; this.dataset = {}; this.on = {} }
  get firstChild() { return this.childNodes[0] ?? null }
  get nextSibling() { const s = this.parentNode?.childNodes; return s ? s[s.indexOf(this) + 1] ?? null : null }
  insertBefore(n, ref) { n.parentNode?.removeChild(n); const i = ref ? this.childNodes.indexOf(ref) : -1; i < 0 ? this.childNodes.push(n) : this.childNodes.splice(i, 0, n); n.parentNode = this; return n }
  appendChild(n) { return this.insertBefore(n, null) }
  removeChild(n) { this.childNodes.splice(this.childNodes.indexOf(n), 1); n.parentNode = null; return n }
  remove() { this.parentNode?.removeChild(this) }
  setAttribute(k, v) { this.attributes[k] = String(v); if (["src", "poster", "srcset"].includes(k) || (k === "href" && this.localName === "link")) asked.push(`${this.localName} ${v}`) }
  removeAttribute(k) { delete this.attributes[k] }
  addEventListener(k, f) { this.on[k.toLowerCase()] = () => f.call(this, { type: k, stopPropagation() {} }) }
  removeEventListener() {}
  get text() { return this.nodeType === 3 ? this.data : this.childNodes.map(n => n.text).join("") }
  all(f) { return [...(f(this) ? [this] : []), ...this.childNodes.flatMap(n => (n.all ? n.all(f) : []))] }
  cls(c) { return this.all(n => String(n.attributes?.class ?? "").split(" ").includes(c)) }
}
globalThis.document = {
  createElement: n => new Node(1, n), createElementNS: (_, n) => new Node(1, n),
  createTextNode: d => Object.assign(new Node(3, "#text"), { data: String(d) }), head: new Node(1, "head"), body: new Node(1, "body"), addEventListener() {}, removeEventListener() {}, visibilityState: "visible",
}
globalThis.location = new URL("https://vault.example/#/messages")
const count = (name, C) => { globalThis[name] = C }
count("WebSocket", class { constructor(u) { asked.push(`ws ${u}`); throw new Error("no network in tests") } })
count("Image", class { set src(u) { asked.push(`image ${u}`) } })
count("XMLHttpRequest", class { open(_, u) { asked.push(`xhr ${u}`) } send() {} })
count("EventSource", class { constructor(u) { asked.push(`es ${u}`) } })
const realFetch = globalThis.fetch
globalThis.fetch = async u => { asked.push(`fetch ${u?.url ?? u}`); throw new Error("no network in tests") }

const root = fileURLToPath(new URL("..", import.meta.url))
const vite = await createServer({ root, configFile: false, logLevel: "silent", appType: "custom", server: { middlewareMode: true, hmr: false, ws: false }, oxc: { jsx: { runtime: "automatic", importSource: "preact" } } })
after(async () => { globalThis.fetch = realFetch; await vite.close() })
const load = p => vite.ssrLoadModule(p)
const { NoteText, trimUrl } = await load("/src/components/NoteText.jsx")
const { GroupMessageMedia } = await load("/src/components/GroupMessageMedia.jsx")
const { DmReplyQuote } = await load("/src/components/DmReply.jsx")
const { setQuoteSource } = await load("/src/net/quotes.js")
const { setActionContext } = await load("/src/net/actions.js")
const refLoad = await load("/src/net/message-ref-load.js")
const { openPlan } = await load("/src/components/open-ref.js")
const { CARD_TEXT, refText } = await load("/src/components/MessageCard.jsx")
const { messageRef } = await load("/src/net/message-refs.js")

const sk = generateSecretKey(), PK = getPublicKey(sk), HINT = "wss://sender-picked.example"
const ev = (kind, content, tags = [], at = 1000) => finalizeEvent({ kind, content, tags, created_at: at }, sk)
const article = ev(30023, "Body", [["d", "a"], ["title", "My article"], ["image", "https://img.example/a.jpg"]])
const post = ev(1, "Hello from a post https://img.example/p.jpg")
const naddr = (kind, d = "a") => nip19.naddrEncode({ kind, pubkey: PK, identifier: d, relays: [HINT] })
const nevent = e => nip19.neventEncode({ id: e.id, author: PK, kind: e.kind, relays: [HINT] })
const npub = nip19.npubEncode(PK)
const store = evs => ({ query: async f => evs.filter(e => (!f.ids || f.ids.includes(e.id)) && (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey)) &&
  (!f["#e"] || e.tags.some(t => t[0] === "e" && f["#e"].includes(t[1]))) && (!f["#a"] || e.tags.some(t => t[0] === "a" && f["#a"].includes(t[1]))) && (!f["#d"] || e.tags.some(t => t[0] === "d" && f["#d"].includes(t[1])))), event: async () => ({ ok: true }) })
const vaultWith = (...evs) => setQuoteSource({ me: PK, relays: ["wss://default.example"], vault: { feed: store(evs), outbox: store([]) } })
// Signed in, with a relay of its own to ask: a card that asked on its own would show up in `asked`.
const readFrom = url => setActionContext({ me: PK, account: { relays: { read: [url], write: [] }, follows: [] } })
readFrom("wss://mine.example")
const drawn = []
const draw = async v => { const host = new Node(1, "div"); drawn.push(host); await act(() => render(v, host)); for (let i = 0; i < 5; i++) await act(() => new Promise(r => setTimeout(r, 2))); return host }
const dm = (content, images = true) => h(NoteText, { content, depth: 1, dm: true, images })

beforeEach(async () => { await act(() => drawn.splice(0).forEach(host => render(null, host))); asked = []; refLoad.forgetRefs(); vaultWith() })

const LINKS = [30023, 30311, 36787, 30054, 39089, 30030, 34139, 30402, 31999, 10002, 10050].map(k => naddr(k))
  .concat(nevent(post), nip19.noteEncode(post.id), npub, nip19.nprofileEncode({ pubkey: PK, relays: [HINT] }), naddr(39000, "grp1"))
const WEB = [`https://nostrvault.app/p/${npub}`, `https://nostrvault.app/thread/${nevent(post)}`, `https://njump.me/${nevent(post)}`, "https://news.example/story", "https://www.youtube.com/watch?v=dQw4w9WgXcQ",
  "https://a.example/s.mp3", "https://v.example/v.mp4", "https://wavlake.com/track/abc"]
const locked = m => `https://files.example/${"f".repeat(64)}#nv-dm=${Buffer.from(JSON.stringify({ k: "1".repeat(64), n: "2".repeat(24), x: "f".repeat(64), m, s: 1000 })).toString("base64url")}`

test("drawing a message with every kind of link makes no request at all, in a message, a group and a quoted reply", async () => {
  const all = [...LINKS.map(c => `nostr:${c}`), ...LINKS, ...WEB, locked("audio/mpeg"), locked("application/pdf"), "lnbc10u1pxyz", "cashuAabc", ":emoji:", "#nostr"].join("\n")
  // A message has ten cards at most, so every link is also drawn in a message of its own.
  const views = t => [dm(t), dm(t, false), h(GroupMessageMedia, { text: t, open: true }), h(GroupMessageMedia, { text: t, open: false }), h(DmReplyQuote, { parent: { id: "x", from: PK, content: t }, me: PK })]
  for (const v of [all, ...LINKS, ...LINKS.map(c => `nostr:${c}`)].flatMap(views)) {
    const host = await draw(v)
    assert.deepEqual(asked, [])
    // A page on another site keeps its address, code and all.
    assert.doesNotMatch(host.text.replace(/njump\.me\/\S+/g, ""), /(naddr|nevent|nprofile|note)1[a-z0-9]{20}/, "no raw code")
  }
})

test("a filled card draws its words and still asks nobody: no picture, no profile, no relay", async () => {
  vaultWith(article, post)
  const host = await draw(dm(`nostr:${naddr(30023)} ${nevent(post)}`))
  assert.deepEqual(asked, [])
  assert.deepEqual(host.cls("msg-card-text").map(n => n.text), ["My article", "Hello from a post https://img.example/p.jpg"])
  assert.equal(host.cls("msg-card-label")[0].text, "Article")
})

test("a stranger's pictures, GIFs, videos and locked files wait for a tap: nothing is asked when they are drawn", async () => {
  const text = ["https://img.example/p.jpg", "https://img.example/g.gif", "https://img.example/v.mp4", `blossom:${"a".repeat(64)}.jpg`, locked("image/jpeg"), locked("video/mp4")].join("\n")
  for (const v of [dm(text, false), h(GroupMessageMedia, { text, open: false }), h(GroupMessageMedia, { text: "https://img.example/p.jpg\nhttps://img.example/v.mp4", open: false })]) { await draw(v); assert.deepEqual(asked, []) }
})

test("a tap on a name nobody has loaded opens the profile", async () => {
  const host = await draw(dm(`hi ${npub}`))
  assert.equal(host.cls("mention-stub")[0].attributes.href, `#/profile/${PK}`)
})

test("cards sit under the words, and the same post twice is one card", async () => {
  const host = await draw(dm(`read ${naddr(30023)}. and\nnostr:${nevent(post)} then ${nip19.noteEncode(post.id)}`))
  assert.equal(host.cls("msg-card").length, 2)
  assert.equal(host.text, "read and\nthenArticleTap to loadPostTap to load")
})

test("an address of a kind that isn't one is never looked up in the vault: drawn, tapped or asked of its author", async () => {
  // Haven answers a read of an author's 10002 or 10050 by asking other relays for it.
  const reads = [], spy = { query: async f => { reads.push(f); return [] }, event: async e => { reads.push(e); return { ok: true } } }
  setQuoteSource({ me: PK, relays: ["wss://default.example"], vault: { feed: spy, outbox: spy, inbox: spy, query: spy.query } })
  readFrom("wss://other.example") // the pool leaves a relay that keeps failing alone, and the next test needs its own
  for (const kind of [10002, 10050, 0, 29999, 40000]) {
    const host = await draw(dm(`nostr:${naddr(kind, "")}`))
    assert.equal(host.cls("msg-card-label")[0].text, "Nostr link")
    await act(() => host.all(n => n.localName === "button")[0].on.click())
    await act(() => new Promise(r => setTimeout(r, 20)))
    const asks = []
    await refLoad.loadRefFromAuthor(q(naddr(kind, "")), { relays: ["wss://mine.example"], ask: async () => [], query: async urls => { asks.push(...urls); return [] } })
    assert.ok(asks.length, "the author's relays are still looked for, on relays")
    assert.deepEqual(reads, [], `kind ${kind}`)
  }
  readFrom("wss://mine.example")
  await draw(dm(naddr(30023)))
  assert.ok(reads.length, "an article is looked up")
  assert.ok(reads.every(f => !f.kinds?.some(k => k === 10002 || k === 10050)))
})

test("opening a filled card writes nothing: the thread gets the post in memory", async () => {
  const wrote = [], keep = { ...store([post]), event: async e => { wrote.push(e); return { ok: true } } }
  setQuoteSource({ me: PK, relays: [], vault: { feed: keep, outbox: keep } })
  const host = await draw(dm(nevent(post)))
  await act(() => host.all(n => n.localName === "button")[0].on.click())
  await new Promise(r => setTimeout(r, 20))
  assert.equal(location.hash, `#/thread/${post.id}`)
  assert.deepEqual(wrote, [])
  const { fetchNoteFromAuthor } = await load("/src/net/note-lookup.js")
  assert.equal((await fetchNoteFromAuthor(post.id, { query: async () => assert.fail("no relay needed") })).id, post.id)
})

test("a hidden card gives nothing of the post away: no Ended, no label from its kind", async () => {
  const { getBlocks } = await load("/src/net/blocks.js")
  const ended = ev(30311, "", [["d", "l"], ["title", "My stream"], ["status", "ended"], ["streaming", "https://s.example/x.m3u8"]])
  vaultWith(ended)
  const links = [naddr(30311, "l"), nip19.noteEncode(ended.id)]
  const labels = async () => (await draw(dm(links.join(" ")))).cls("msg-card").map(n => n.text)
  assert.deepEqual(await labels(), ["Live stream · EndedMy stream", "Live stream · EndedMy stream"])
  const had = getBlocks().blocked
  had.add(PK)
  try { assert.deepEqual(await labels(), ["Live streamQuote from someone you blocked", "PostQuote from someone you blocked"]) } finally { had.delete(PK) }
})

test("a link's trailing punctuation goes, and a ) only when the link has no ( for it", () => {
  for (const [s, want] of [["https://x.com/a).", "https://x.com/a"], ["https://x.com/a_(b)", "https://x.com/a_(b)"], ["https://x.com/a_(b)).,", "https://x.com/a_(b)"], ["https://x.com/a.)", "https://x.com/a"], ["https://x.com/a]", "https://x.com/a]"], ["https://x.com/(a)))!", "https://x.com/(a)"]]) assert.equal(trimUrl(s), want)
})

test("200 links in one message are ten cards, and the vault is read for those only", async () => {
  let reads = 0
  const count = { query: async () => { reads++; return [] }, event: async () => ({ ok: true }) }
  setQuoteSource({ me: PK, relays: [], vault: { feed: count, outbox: count } })
  const host = await draw(dm(Array.from({ length: 200 }, (_, i) => naddr(30023, `n${i}`)).join(" ")))
  assert.equal(host.cls("msg-card").length, 10)
  assert.ok(reads <= 40, `${reads} reads`)
  assert.equal(host.text.split("Article").length - 1, 200, "the rest say what they are")
})

test("a blocked person's card says so, shows nothing of theirs and doesn't open", async () => {
  const { getBlocks } = await load("/src/net/blocks.js")
  const { hiddenText } = await load("/src/components/HiddenPost.jsx")
  vaultWith(article)
  const had = getBlocks().blocked
  had.add(PK)
  try {
    const host = await draw(dm(naddr(30023)))
    assert.equal(host.text, `Article${hiddenText("blocked", { quote: true })}`)
    assert.equal(host.all(n => n.localName === "button").length, 0)
  } finally { had.delete(PK) }
})

test("the counting works: a tap on a card does reach for a relay, your own", async () => {
  const host = await draw(dm(nevent(post)))
  const b = host.all(n => n.localName === "button")[0]
  await act(() => b.on.click())
  await act(() => new Promise(r => setTimeout(r, 30)))
  assert.ok(asked.length > 0); assert.ok(asked.every(a => a.startsWith("ws wss://mine.example")), asked.join())
})

const q = naddrOf => messageRef(naddrOf).q
// One relay's answer: its events, or no answer at all for a relay not in `byRelay` (net/relay-ask.js askRelay).
const net = (byRelay, log = []) => async (url, f) => { log.push(url); if (!byRelay[url]) throw Object.assign(new Error("no answer"), { events: [] }); return store(byRelay[url]).query(f) }
const lists = (...urls) => async () => new Map([[PK, urls]])

test("Tap to load asks your own relays only, never the one in the link; the author's are a second step", async () => {
  const log = [], ask = net({ "wss://mine.example": [], [HINT]: [article], "wss://author.example": [article] }, log)
  assert.deepEqual(await refLoad.loadRef(q(naddr(30023)), { relays: ["wss://mine.example"], ask }), { missing: true }, "not on your relays")
  assert.deepEqual([...new Set(log)], ["wss://mine.example"])
  log.length = 0
  const got = await refLoad.loadRefFromAuthor(q(naddr(30023)), { vault: null, relays: ["wss://mine.example"], ask, outboxes: lists("wss://author.example") })
  assert.equal(got.ev.id, article.id)
  assert.deepEqual([...new Set(log)], ["wss://author.example"])
})

test("not found is said only when a relay answered: none asked, or none answering, is no answer", async () => {
  const mine = ["wss://a.example", "wss://b.example"], from = (byRelay, relays = mine) => refLoad.loadRef(q(nevent(post)), { relays, ask: net(byRelay) })
  assert.equal(await from({}), null); assert.equal(await from({}, []), null)
  assert.deepEqual(await from({ "wss://b.example": [] }), { missing: true })
  // Offline, your own vault still answers: that isn't your relays saying they don't have it.
  const vault = "ws://127.0.0.1:3355/"
  assert.equal(await from({ [vault]: [] }, [vault, ...mine]), null)
  assert.deepEqual(await from({ [vault]: [], "wss://b.example": [] }, [vault, ...mine]), { missing: true })
  assert.equal((await from({ [vault]: [post] }, [vault, ...mine])).ev.id, post.id, "what it has still fills the card")
  const author = (byRelay, ...urls) => refLoad.loadRefFromAuthor(q(nevent(post)), { vault: null, relays: mine, ask: net(byRelay), outboxes: lists(...urls) })
  assert.equal(await author({}), null, "no list of the author's found")
  assert.equal(await author({}, "wss://author.example"), null)
  assert.deepEqual(await author({ "wss://author.example": [] }, "wss://author.example"), { missing: true })
  // A relay that sent the post and then failed still counts for the post.
  assert.equal((await refLoad.loadRef(q(nevent(post)), { relays: mine, ask: async () => { throw Object.assign(new Error("slow"), { events: [post] }) } })).ev.id, post.id)
})

test("only the read of the post counts as an answer, not the deletion check", async () => {
  // The relay fails the read of the post and answers the one of its deletion.
  const half = gone => async (_, f) => { if (f.kinds?.[0] === 5) return gone; throw Object.assign(new Error("failed"), { events: [] }) }
  const mine = ["wss://a.example"], mineAsk = ask => refLoad.loadRef(q(naddr(30023)), { relays: mine, ask })
  const authorAsk = ask => refLoad.loadRefFromAuthor(q(naddr(30023)), { vault: null, relays: mine, ask, outboxes: lists("wss://author.example") })
  for (const load of [mineAsk, authorAsk]) {
    assert.equal(await load(half([])), null)
    assert.deepEqual(await load(async () => []), { missing: true })
    refLoad.forgetRefs()
    assert.deepEqual(await load(half([ev(5, "", [["a", `30023:${PK}:a`]], 2000)])), { deleted: true }, "a deletion it does have still counts")
    refLoad.forgetRefs()
  }
})

test("a card goes back to Tap to load when none of your relays answered", async () => {
  readFrom("wss://silent.example")
  const host = await draw(dm(nevent(post)))
  await act(() => host.all(n => n.localName === "button")[0].on.click())
  for (let i = 0; i < 40 && host.cls("msg-card-text")[0].text !== CARD_TEXT.tap; i++) await act(() => new Promise(r => setTimeout(r, 25)))
  readFrom("wss://mine.example")
  assert.ok(asked.includes("ws wss://silent.example/"), asked.join())
  assert.equal(host.cls("msg-card-text")[0].text, CARD_TEXT.tap)
  assert.equal(host.all(n => n.localName === "button").length, 1, "and can be tapped again")
})

test("a vault among your own relays is left out of a tap on an address of a kind that isn't one", async () => {
  const vaults = ["ws://127.0.0.1:3355", "ws://localhost:3355/feed", "ws://192.168.1.20:3355/", "wss://npub1x.fips/feed", "wss://home.example/feed", "wss://home.example/inbox/", "wss://vault.example/"]
  for (const kind of [10002, 10050]) {
    const log = [], ask = net({ "wss://mine.example": [] }, log)
    assert.deepEqual(await refLoad.loadRef(q(naddr(kind, "")), { relays: [...vaults, "wss://mine.example"], ask }), { missing: true })
    assert.equal(await refLoad.loadRef(q(naddr(kind, "")), { relays: vaults, ask }), null, "only a vault: nothing to ask")
    let forLists = null
    await refLoad.loadRefFromAuthor(q(naddr(kind, "")), { relays: [...vaults, "wss://mine.example"], ask, outboxes: async o => { forLists = o; return new Map([[PK, ["wss://home.example/feed", "wss://mine.example"]]]) } })
    assert.deepEqual([forLists.relays, forLists.vault], [["wss://mine.example"], null])
    assert.deepEqual([...new Set(log)], ["wss://mine.example"])
  }
  const log = []
  await refLoad.loadRef(q(naddr(30023)), { relays: vaults, ask: net({}, log) })
  assert.equal(new Set(log).size, vaults.length, "an article may be asked for there")
})

test("a forged or different post never fills the card", async () => {
  const other = ev(1, "other"), forged = { ...post, content: "changed" }
  assert.deepEqual(await refLoad.loadRef(q(nevent(post)), { relays: ["wss://mine.example"], ask: async () => [other, forged] }), { missing: true })
})

test("a deleted post says so and is never asked for again; someone else's deletion doesn't count", async () => {
  const mallory = generateSecretKey(), del = ev(5, "", [["e", post.id]], 2000)
  const fake = finalizeEvent({ kind: 5, content: "", tags: [["e", post.id]], created_at: 2000 }, mallory)
  assert.equal((await refLoad.loadRef(q(nevent(post)), { relays: ["wss://m.example"], ask: net({ "wss://m.example": [post, fake] }) })).ev.id, post.id)
  refLoad.forgetRefs()
  assert.deepEqual(await refLoad.loadRef(q(nevent(post)), { relays: ["wss://m.example"], ask: net({ "wss://m.example": [post, del] }) }), { deleted: true })
  const host = await draw(dm(nevent(post)))
  assert.equal(host.cls("msg-card-text")[0].text, CARD_TEXT.deleted)
  assert.equal(host.all(n => n.localName === "button").length, 0, "nothing left to tap")
  // Not found: the author a link names is only its sender's word, so that person's deletion says nothing.
  refLoad.forgetRefs()
  assert.deepEqual(await refLoad.loadRef(q(nevent(post)), { relays: ["wss://m.example"], ask: net({ "wss://m.example": [del] }) }), { missing: true })
  assert.deepEqual(await refLoad.loadRefFromAuthor(q(nevent(post)), { vault: null, relays: [], ask: net({ "wss://a.example": [del] }), outboxes: lists("wss://a.example") }), { missing: true })
  assert.equal(refLoad.heldRef(q(nevent(post))), null, "and an honest link to it isn't marked")
  // An address posted again after its deletion is there.
  refLoad.forgetRefs()
  const again = ev(30023, "New", [["d", "a"], ["title", "Again"]], 3000), old = ev(5, "", [["a", `30023:${PK}:a`]], 2000)
  assert.equal((await refLoad.loadRef(q(naddr(30023)), { relays: ["wss://m.example"], ask: net({ "wss://m.example": [article, again, old] }) })).ev.id, again.id)
})

test("the card is one height in every state, and its words fit two lines", () => {
  const css = readFileSync(new URL("../src/styles/message-card.css", import.meta.url), "utf8")
  assert.match(css, /\.msg-card \{[^}]*width: 260px;[^}]*height: 84px;/)
  assert.doesNotMatch(css, /height: auto/)
  assert.match(css, /-webkit-line-clamp: 2/)
})

test("each filled card opens its own screen", () => {
  assert.equal(openPlan(article), "thread"); assert.equal(openPlan(post), "thread")
  const live = at => ev(30311, "", [["d", "l"], ["title", "S"], ["status", "live"], ["streaming", "https://s.example/x.m3u8"]], at)
  assert.equal(openPlan(live(5000), 5100), "live"); assert.equal(openPlan(live(5000), 99999), "ended")
  assert.equal(openPlan(ev(39089, "", [["d", "p"], ["title", "Pack"]])), "list")
  assert.equal(openPlan(ev(30402, "A bike", [["d", "b"], ["title", "Bike"]])), "sheet")
  assert.equal(refText(ev(1, `see nostr:${naddr(30023)}`)), "see Article")
  assert.equal(refText(ev(31999, "")), "No text")
})

test("a very long message draws in time: in the chat, in a group, in a list row and as a quoted reply", async () => {
  const n = 32_000, note = nip19.noteEncode(post.id)
  const long = {
    spaces: `${note} x${" ".repeat(n)}y`, linkDots: `https://x.example/a?${".".repeat(n)}`, dots: ".".repeat(n),
    links: Array.from({ length: 300 }, (_, i) => `${naddr(30023, `n${i}`)} https://x.example/${i}`).join(" "),
    brackets: `https://x.example/a${")".repeat(n)}`, square: `https://x.example/a${"]".repeat(n)}`,
    marks: "**a ".repeat(n / 4), em: "_a ".repeat(n / 3), strike: "~~a ".repeat(n / 4), ticks: "` ".repeat(n / 2), mixed: "**a *b __c _d ~~e ".repeat(n / 18),
  }
  await draw(dm("warm up"))
  for (const [name, text] of Object.entries(long)) {
    for (const v of [dm(text), dm(text, false), h(GroupMessageMedia, { text, open: true }), h(DmReplyQuote, { parent: { id: "x", from: PK, content: text }, me: PK })]) {
      // The best of three: a busy machine can hold up any one of them.
      let best = Infinity
      for (let i = 0; i < 3 && best >= 300; i++) { const t = performance.now(); await draw(v); best = Math.min(best, performance.now() - t) }
      assert.ok(best < 300, `${name}: ${Math.round(best)} ms`)
    }
  }
  assert.deepEqual(asked, [])
})
