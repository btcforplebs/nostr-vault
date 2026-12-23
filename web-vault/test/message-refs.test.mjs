// The Nostr links in a message: which codes count, what they are called, and the words the Messages list, a quoted
// reply and a notification show for them (net/message-refs.js, net/message-line.js). The words are the same in every app.
import test from "node:test"
import assert from "node:assert/strict"
import * as nip19 from "nostr-tools/nip19"
import { MAX_CARDS, MESSAGE_TOKEN, kindLabel, messageRef, refLabel, takeCards, withoutReplyCode } from "../src/net/message-refs.js"
import { fileLabel, messageLine, splitTrailingMedia } from "../src/net/message-line.js"
import { lastPreview } from "../src/net/dms.js"
import { dmNotices, dmPreview } from "../src/net/dm-notify.js"
import { fileLink } from "../src/net/dm-file.js"

const PK = "ab".repeat(32), ID = "cd".repeat(32), HINT = "wss://hint.example"
const naddr = kind => nip19.naddrEncode({ kind, pubkey: PK, identifier: "x", relays: [HINT] })
const note = nip19.noteEncode(ID), npub = nip19.npubEncode(PK), nprofile = nip19.nprofileEncode({ pubkey: PK, relays: [HINT] })
const nevent = kind => nip19.neventEncode({ id: ID, author: PK, relays: [HINT], ...(kind == null ? {} : { kind }) })
const refs = t => t.split(MESSAGE_TOKEN).filter((_, i) => i % 2).map(messageRef).filter(Boolean)
const named = { nameOf: pk => (pk === PK ? "Alice" : "") }

test("a code counts with or without nostr:, in any case, with an @, next to punctuation, and twice in a message", () => {
  for (const c of [note, nevent(), naddr(30023), npub, nprofile]) {
    for (const t of [`nostr:${c}`, c, `NOSTR:${c.toUpperCase()}`, `@${c}`, `@nostr:${c}`, `see nostr:${c}, ok`, `see ${c}.`, `(${c})`, `a\n${c}\nb`]) {
      assert.deepEqual(refs(t).map(r => r.ref), [c], t.slice(0, 30))
    }
  }
  assert.equal(refs(`${naddr(30023)} and nostr:${note}`).length, 2)
})

test("a code inside an address, a path or a word is left alone, and so is one that doesn't read", () => {
  for (const t of [`${npub}@npub.cash`, `me@${npub}`, `${npub}.fips`, `x${npub}`, `/a/${note}`, `https://njump.me/${note}`, `https://evil.example/thread/${note}`,
    `https://nostrvault.app.evil.example/thread/${note}`, `${note.slice(0, -1)}q`, "nsec1" + "q".repeat(58)]) assert.deepEqual(refs(t), [], t.slice(0, 40))
})

test("our own share links are the code in them", () => {
  assert.equal(refs(`https://nostrvault.app/p/${npub}`)[0].q.pubkey, PK)
  assert.equal(refs(`https://www.nostrvault.app/thread/${nevent(1)}`)[0].q.id, ID)
  assert.deepEqual(refs(`https://nostrvault.app/p/${note}`), [], "a post is not a profile")
  assert.deepEqual(refs("https://nostrvault.app/download"), [])
})

test("labels come from the link itself: the same kinds in every app, anything else is a Nostr link", () => {
  const want = {
    Article: [30023, 30024], "Live stream": [30311], Song: [36787, 31337], Podcast: [30054],
    List: [30000, 30001, 30002, 30003, 30004, 30005, 30006, 30007, 30015, 30030, 34139, 39089, 39092],
    Listing: [30018, 30020, 30402, 30403], Group: [39000], Post: [1, 6, 16, 20, 21, 22, 1068, 1111, 1222, 9802, 34235, 34236],
  }
  const known = new Map(Object.entries(want).flatMap(([label, kinds]) => kinds.map(k => [k, label])))
  for (let k = 0; k <= 65535; k++) assert.equal(kindLabel(k), known.get(k) ?? "Nostr link", `kind ${k}`)
  assert.equal(kindLabel(null), "Post")
  assert.equal(refLabel(messageRef(naddr(30023))), "Article")
  assert.equal(refLabel(messageRef(nevent())), "Post"); assert.equal(refLabel(messageRef(note)), "Post")
  assert.equal(refLabel(messageRef(nevent(31999))), "Nostr link")
})

test("one line of words: never a raw code, and never empty for a message with only a link", () => {
  assert.equal(messageLine(`nostr:${naddr(30023)}`, named), "Article")
  assert.equal(messageLine(note, named), "Post")
  assert.equal(messageLine(`read ${naddr(30023)}, ok`, named), "read Article, ok")
  assert.equal(messageLine(`hi nostr:${nprofile}!`, named), "hi @Alice!")
  assert.equal(messageLine(`hi @${npub}`, named), "hi @Alice")
  assert.equal(messageLine(`hi ${npub}`, { nameOf: () => " \n " }), `hi ${npub.slice(0, 12)}…`, "the short npub, as in the message")
  assert.equal(messageLine(`hi ${npub}`, { nameOf: () => "A\n\n  B" + "x".repeat(90) }).length, "hi @".length + 40, "a name is one short line")
  assert.equal(messageLine(`https://nostrvault.app/thread/${note}`, named), "Post")
  assert.equal(messageLine("nostr:naddr1broken", named), "Nostr link")
  assert.equal(messageLine("https://x.example/a.jpg"), "Photo"); assert.equal(messageLine("look\nhttps://x.example/a.mp4"), "look")
  assert.equal(messageLine(`blossom:${ID}.jpg?xs=a`), "Photo")
  assert.equal(messageLine("https://x.example/page"), "https://x.example/page", "a web page keeps its address")
  assert.equal(messageLine(`nostr:${nevent(1)}\nI agree`), "I agree", "the code another app's reply starts with")
  assert.equal(messageLine(`nostr:${nevent(1)}`), "Post")
  assert.equal(messageLine(" \n "), "")
  assert.equal(lastPreview(`nostr:${naddr(30311)}`), "Live stream")
})

const locked = mime => fileLink("https://files.example/abc", { key: "1".repeat(64), nonce: "2".repeat(24), x: ID, mime, size: 1000 })
test("a locked file says what it is: Photo, Video, Audio, File, and its key is never in the words", () => {
  for (const [mime, word] of [["image/jpeg", "Photo"], ["video/mp4", "Video"], ["audio/mpeg", "Audio"], ["application/pdf", "File"]]) {
    assert.equal(fileLabel(locked(mime)), word)
    assert.equal(lastPreview(locked(mime)), word)
    assert.equal(dmPreview(`look ${locked(mime)} ok`), `look ${word} ok`)
  }
})

test("a notification for a message with only a link says what it is, never the code and never nothing", () => {
  const body = content => dmNotices(new Map([["a", { id: "a", from: PK, peer: PK, content, at: 200 }]]), ID, { mark: 100, now: 1000, nameOf: () => "Carol", showText: true }).notices[0].body
  assert.equal(body(`nostr:${naddr(30023)}`), "Article"); assert.equal(body(note), "Post"); assert.equal(body("https://x.example/a.jpg"), "Photo")
})

test("a reply's own parent code comes off its text; another post's stays", () => {
  assert.equal(withoutReplyCode(`nostr:${nevent(9)}\nyes`, ID), "yes")
  assert.equal(withoutReplyCode(`nostr:${nevent(9)}\nyes`, "ee".repeat(32)), `nostr:${nevent(9)}\nyes`)
  assert.equal(withoutReplyCode(`nostr:${nevent(9)}\nyes`, null), `nostr:${nevent(9)}\nyes`)
  assert.equal(withoutReplyCode(`nostr:${nevent(9)}`, ID), `nostr:${nevent(9)}`, "never an empty bubble")
})

test("a linked post leaves the words, with a full stop or comma after it; twice is one card; past ten it is its label", () => {
  const take = t => { const { parts, cards } = takeCards(t.split(MESSAGE_TOKEN), messageRef); return [parts.join(""), cards.length] }
  const a = naddr(30023), n = nevent(1)
  assert.deepEqual(take(`read ${a}, tonight`), ["read tonight", 1])
  assert.deepEqual(take(`see nostr:${a}.`), ["see", 1])
  assert.deepEqual(take(`look\nnostr:${a}\nbye`), ["look\nbye", 1])
  assert.deepEqual(take(a), ["", 1])
  assert.deepEqual(take(`${n} and nostr:${note} and ${n}`), ["and and", 1], "one post, whichever code names it")
  const { parts } = takeCards(`hi ${npub} ${a} ok`.split(MESSAGE_TOKEN), s => { const r = messageRef(s); return r?.q.type === "profile" ? null : r })
  assert.deepEqual(parts, ["hi ", npub, " ok"], "the space after a name stays")
  assert.deepEqual(take("  no links, here.  "), ["  no links, here.  ", 0])
  const many = Array.from({ length: 12 }, (_, i) => nip19.naddrEncode({ kind: 30023, pubkey: PK, identifier: `n${i}`, relays: [] }))
  assert.equal(MAX_CARDS, 10)
  assert.deepEqual(take(`all: ${many.join(" ")}!`), ["all: Article Article!", 10])
  assert.deepEqual(take(`${many.slice(0, 10).join(" ")} ${many[0]}`), ["", 10], "a repeat of a card isn't an eleventh")
})

test("a very long message costs a list row nothing to read, and its media lines still count", () => {
  const n = 200_000, worst = [`https://a${".".repeat(n)}x`, `https://a${".jpg?".repeat(n / 5)}\\ x`, `https://a${".jpg".repeat(n / 4)}x`, "!".repeat(n), `nostr:${"a".repeat(n)}`,
    `${note} `.repeat(3000), "npub1".repeat(n / 5), " \n".repeat(n / 2) + "x", `x${" ".repeat(n)}y`, `nostr:${note}${" ".repeat(n)}`, `${"(".repeat(n)}`, "https://a.b/".repeat(n / 12)]
  for (const s of worst) {
    const t = performance.now()
    messageLine(s)
    splitTrailingMedia(s)
    assert.ok(performance.now() - t < 300, `${s.slice(0, 16)}: ${Math.round(performance.now() - t)} ms`)
  }
  const old = /^\s*https?:\/\/\S+\.(?:jpe?g|png|gif|webp|avif|heic|mp4|mov|webm|m4v)(?:\?\S*)?\s*$/i
  for (const l of ["https://x.example/a.jpg", " https://x/a.JPG?w=1 ", "https://x/a.jpg#f", "https://x/a.jpgx", "https://.jpg", "https://x/a.png?b.c", "see https://x/a.jpg", "https://x/a b.jpg", "http://x.mp4", "https://x?y.gif", ""]) {
    assert.equal(splitTrailingMedia(l).media.length > 0, old.test(l), l)
  }
  assert.equal(messageLine(`look ${"w ".repeat(3990)}${note}`).includes("note1"), false, "a code at the cut goes whole")
})
