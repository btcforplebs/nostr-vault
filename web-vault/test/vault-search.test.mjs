// The Vault's search: every word has to match (names/about/NIP-05 for people; text and title/summary/subject for
// notes), hits are re-checked even when a store hands back more than it should, sections split by kind, hashtags and
// links come from the matched notes. Throwaway keys and fake stores.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { decode, npubEncode } from "nostr-tools/nip19"
import { terms, matchesNote, hashtags, links, trimUrl, searchVault, NOTE_KINDS } from "../src/net/vault-search.js"

const key = () => { const sk = generateSecretKey(); return { sk, pk: getPublicKey(sk) } }
const A = key(), B = key(), C = key()
let t = 1000
const ev = (who, kind, content, tags = []) => finalizeEvent({ kind, content, tags, created_at: t++ }, who.sk)
const profile = (who, p) => ev(who, 0, JSON.stringify(p))

// A store that ignores `search` (hands back everything its kinds/authors allow), so the re-check is what filters.
const store = evs => ({ asked: [], async query(f) { this.asked.push(f); return evs.filter(e => (!f.kinds || f.kinds.includes(e.kind)) && (!f.authors || f.authors.includes(e.pubkey))).slice(0, f.limit) } })

test("under two characters is no search; words are split and lowercased", () => {
  assert.equal(terms(""), null); assert.equal(terms(" a "), null)
  assert.deepEqual(terms("  Jane   DOE "), ["jane", "doe"])
})

test("a note matches on every word, in its text or headline tags, in any order", () => {
  const art = ev(A, 30023, "body text", [["title", "Sourdough Starter"], ["summary", "how to"], ["t", "bread"]])
  assert.ok(matchesNote(["starter", "body"], art))
  assert.ok(!matchesNote(["starter", "rye"], art))
  assert.ok(!matchesNote(["bread"], art), "a t tag isn't text")
})

test("hashtags that contain a word of the query, from text and t tags; # ignored", () => {
  const n = [ev(A, 1, "love #Bitcoin and #nostr"), ev(B, 1, "x", [["t", "bitcoiners"]])]
  assert.deepEqual(hashtags(n, "#bitcoin"), ["bitcoin", "bitcoiners"])
  assert.deepEqual(hashtags(n, ""), [])
})

test("links once each, sentence punctuation trimmed, a URL's own brackets kept", () => {
  assert.equal(trimUrl("https://x.y/a)."), "https://x.y/a")
  assert.equal(trimUrl("https://en.wikipedia.org/wiki/Foo_(bar)"), "https://en.wikipedia.org/wiki/Foo_(bar)")
  const n = [ev(A, 1, "see https://x.y/a, and (https://x.y/b)"), ev(B, 1, "again https://x.y/a!")]
  assert.deepEqual(links(n).map(l => [l.url, l.title, l.noteId]), [["https://x.y/a", "x.y/a", n[0].id], ["https://x.y/b", "x.y/b", n[0].id]])
})

test("searchVault: only your own posts, replies, articles and media, asked by author with Haven's search", async () => {
  const reply = ev(A, 1, "sourdough reply", [["e", "a".repeat(64), "", "reply"]])
  const mention = ev(A, 1, "sourdough with a mention", [["e", "b".repeat(64), "", "mention"]])
  const outbox = store([ev(A, 1, "my sourdough loaf https://bake.example/r."), reply, mention, ev(A, 30023, "x", [["title", "Sourdough guide"]]), ev(A, 20, "sourdough picture")])
  const inbox = store([ev(B, 1, "your sourdough?"), ev(C, 20, "sourdough picture")])
  const feed = store([profile(B, { name: "Sourdough Sam" }), ev(B, 1, "sourdough from a stranger")])
  const r = await searchVault([outbox, inbox, feed], "Sourdough", { me: A.pk })
  assert.deepEqual(r.posts.map(n => n.content), ["my sourdough loaf https://bake.example/r.", "sourdough with a mention"], "newest first; a mention isn't a reply")
  assert.deepEqual(r.replies.map(n => n.id), [reply.id])
  assert.equal(r.articles.length, 1)
  assert.equal(r.media.length, 1)
  assert.equal(r.people, undefined, "no People: other people's profiles aren't yours")
  assert.deepEqual(r.links.map(l => l.url), ["https://bake.example/r"])
  for (const s of [outbox, inbox, feed]) assert.ok(s.asked.every(f => f.search === "sourdough" && f.authors?.length === 1 && f.authors[0] === A.pk && !f.kinds.includes(0) && !f.kinds.includes(6)))
  // A store that ignores authors: the re-check still keeps only yours.
  const loose = { async query() { return [ev(B, 1, "bread from B"), ev(A, 1, "bread from A")] } }
  assert.deepEqual((await searchVault([loose], "bread", { me: A.pk })).posts.map(n => n.pubkey), [A.pk])
  assert.deepEqual((await searchVault([outbox], "sourdough", {})).posts, [], "no account, no search")
})

test("searchVault: what you reposted, liked and bookmarked is matched by its text; blocked authors left out", async () => {
  const theirs = ev(B, 1, "rye bread recipe"), other = ev(B, 1, "nothing to see"), blockedNote = ev(C, 1, "rye from someone blocked"), art = ev(B, 30023, "y", [["title", "Rye article"]])
  const mine = { reposts: [theirs], likes: [theirs, other, blockedNote], bookmarks: [art] }
  const r = await searchVault([store([])], "rye", { me: A.pk, mine, blocked: new Set([C.pk]) })
  assert.deepEqual(r.reposts.map(e => e.id), [theirs.id])
  assert.deepEqual(r.likes.map(e => e.id), [theirs.id])
  assert.deepEqual(r.bookmarks.map(e => e.id), [art.id], "a bookmarked article is found by its title")
  assert.deepEqual(r.posts, [])
})

test("searchVault: a full page says there may be more; one letter is no search", async () => {
  const many = store(Array.from({ length: 5 }, (_, i) => ev(A, 1, `bread ${i}`)))
  assert.equal((await searchVault([many], "bread", { me: A.pk, limit: 5 })).cut, true)
  assert.equal((await searchVault([many], "b", { me: A.pk })).posts.length, 0)
})
