// A post's code with "nostr:" is the framed post; without it, a short link that fetches nothing to draw (net/plain-post.js,
// components/PlainRefLink.jsx). The bar in the composer (PlainRefBar.jsx) turns one into the other, and Post never waits.
import test, { beforeEach } from "node:test"
import assert from "node:assert/strict"
import { h, render } from "preact"
import { act } from "preact/test-utils"
import { useState } from "preact/hooks"
import * as nip19 from "nostr-tools/nip19"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { Node, asked, load } from "./message-dom.mjs"

const { NoteText } = await load("/src/components/NoteText.jsx")
const { CondensedNote } = await load("/src/components/CondensedNote.jsx")
const { GroupMessageMedia } = await load("/src/components/GroupMessageMedia.jsx")
const { Markdown } = await load("/src/readers/Markdown.jsx")
const { PlainRefBar } = await load("/src/components/PlainRefBar.jsx")
const { buildPost } = await load("/src/screens/ComposeScreen.jsx")
const { setQuoteSource } = await load("/src/net/quotes.js")
const { plainPosts, showPost } = await load("/src/net/message-refs.js")
const { noteParts } = await load("/thread-page/page.js")

const sk = generateSecretKey(), PK = getPublicKey(sk), ID = "cd".repeat(32), HINT = "wss://hint.example"
const nevent = nip19.neventEncode({ id: ID, author: PK, kind: 1, relays: [HINT] }), note = nip19.noteEncode(ID)
const naddr = nip19.naddrEncode({ kind: 30023, pubkey: PK, identifier: "a", relays: [HINT] }), group = nip19.naddrEncode({ kind: 39000, pubkey: PK, identifier: "grp1", relays: [HINT] })
const short = c => `${c.slice(0, 9)}…${c.slice(-4)}`
let reads = 0
const none = { query: async () => { reads++; return [] }, event: async () => ({ ok: true }) }
const drawn = []
const draw = async v => { const host = new Node(1, "div"); drawn.push(host); await act(() => render(v, host)); for (let i = 0; i < 5; i++) await act(() => new Promise(r => setTimeout(r, 2))); return host }
beforeEach(async () => { await act(() => drawn.splice(0).forEach(host => render(null, host))); setQuoteSource({ me: PK, relays: ["wss://mine.example"], vault: { feed: none, outbox: none } }); asked.length = 0; reads = 0 })

const post = content => finalizeEvent({ kind: 1, content, tags: [], created_at: 1000 }, sk)
const places = {
  post: t => h(NoteText, { content: t }), "post in a quote": t => h(NoteText, { content: t, depth: 1 }), article: t => h(Markdown, { body: t }),
  message: t => h(NoteText, { content: t, dm: true, depth: 1 }), "group chat": t => h(GroupMessageMedia, { text: t, open: true }), 
}
const links = host => host.cls("nostr-link").map(n => n.text)

test("a plain code is a short link in the running text, in every place, and drawing it asks nobody", async () => {
  for (const [where, view] of Object.entries(places)) for (const c of [nevent, note, naddr]) for (const written of [c, c.toUpperCase(), `@${c}`]) {
    const host = await draw(view(`look at ${written}, ok`))
    assert.deepEqual(links(host), [short(c)], where)
    assert.equal(host.text, `look at ${short(c)}, ok`, where)
    assert.equal(host.cls("quote").length + host.cls("msg-card").length, 0, where)
    assert.deepEqual([asked.length, reads], [0, 0], `${where}: nothing fetched, not even from the vault`)
  }
})

test("a feed line shows it short too, and says nothing of a quote", async () => {
  const host = await draw(h(CondensedNote, { event: post(`look at ${nevent} ok`) }))
  assert.deepEqual(links(host), [short(nevent)])
  assert.match(host.cls("condensed-text")[0].text, new RegExp(`^look at ${short(nevent)} ok$`))
  assert.equal(host.cls("quote").length, 0)
})

test("with nostr:, in any case, it is the framed post as before", async () => {
  for (const c of [`nostr:${nevent}`, `NOSTR:${nevent.toUpperCase()}`]) {
    assert.equal((await draw(places.post(c))).cls("quote").length, 1)
    assert.equal((await draw(places.message(c))).cls("msg-card").length, 1)
    assert.equal((await draw(places.article(c))).cls("quote").length, 1)
  }
})

test("a tap opens the post", async () => {
  const [a] = (await draw(places.post(nevent))).cls("nostr-link")
  assert.equal(a.attributes.href, `#/thread/${ID}`)
  const [b] = (await draw(places.message(nevent))).cls("nostr-link")
  await act(async () => { b.on.click(); await new Promise(r => setTimeout(r, 30)) })
  assert.ok(reads > 0, "a message's link looks for it on a tap, not before")
  assert.ok(!asked.join().includes("hint.example"), "never the relay the sender picked")
})

test("a code in a web address, a word, or one that doesn't read is left alone; a group is a group's link", async () => {
  for (const t of [`https://njump.me/${nevent}`, `x${nevent}`, `${nevent}@host`, `${note.slice(0, -1)}${note.endsWith("q") ? "p" : "q"}`]) {
    assert.deepEqual(plainPosts(t), [], t.slice(0, 30))
    assert.deepEqual(links(await draw(places.post(t))), [], t.slice(0, 30))
  }
  assert.equal((await draw(places.post(group))).cls("group-link").length, 1)
  assert.deepEqual(plainPosts(group), [])
})

test("the public post page draws the same short link", () => {
  assert.deepEqual(noteParts(`see ${nevent} ok`).parts, [{ type: "text", text: "see " }, { type: "ref", code: nevent, plain: true }, { type: "text", text: " ok" }])
})

// The bar
let text, box
function Box({ start }) { const [t, setT] = useState(start); text = t; box = setT; return h(PlainRefBar, { text: t, setText: setT, field: { current: null } }) }
const button = (host, words) => host.all(n => n.localName === "button").find(b => b.text === words)

test("the bar: Show the post writes nostr: before that code, Keep as a link puts it away, one code at a time", async () => {
  const host = await draw(h(Box, { start: `a ${nevent} b ${naddr}` }))
  assert.equal(host.cls("plain-ref-code")[0].text, short(nevent))
  await act(() => button(host, "Show the post").on.click())
  assert.equal(text, `a nostr:${nevent} b ${naddr}`)
  assert.equal(host.cls("plain-ref-code").length, 0, "the last one needs no name")
  await act(() => button(host, "Keep as a link").on.click())
  assert.equal(text, `a nostr:${nevent} b ${naddr}`)
  assert.equal(host.cls("plain-ref-bar").length, 0)
  await act(() => box("")); await act(() => box(naddr))
  assert.equal(host.cls("plain-ref-bar").length, 1, "taken out and pasted again, it is asked again")
  for (const t of [`nostr:${nevent}`, "no code", nip19.npubEncode(PK), group]) { await act(() => box(t)); assert.equal(host.cls("plain-ref-bar").length, 0, t.slice(0, 12)) }
  assert.equal(showPost(`@${nevent.toUpperCase()}.`, nevent), `nostr:${nevent}.`)
})

test("Post works without choosing: the code goes out as written with no quote tag; only one with nostr: is tagged", () => {
  const build = t => buildPost({ text: t, mentions: {}, photos: [], target: null, parent: null })
  assert.deepEqual(build(`look ${nevent}`), { content: `look ${nevent}`, tags: [] })
  assert.deepEqual(build(`look ${showPost(nevent, nevent)}`).tags, [["q", ID, HINT, PK], ["p", PK]])
  assert.deepEqual(build(`nostr:${naddr} nostr:${naddr}`).tags, [["q", `30023:${PK}:a`, HINT, PK], ["p", PK]])
  assert.deepEqual(build(`nostr:${group}`).tags, [])
})
