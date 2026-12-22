// A note hidden only by a muted word stays in the feed as a "Hidden: muted word" row with Show (net/word-hidden.js,
// Logen 2026-12-13); a muted person's note, a muted thread's or hashtag's stays out, even when it holds the word too.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { gateFeed } from "../src/net/feed-gate.js"
import { gateWeb } from "../src/net/web-gate.js"
import { muteSet } from "../src/net/blocks.js"
import { hiddenOnlyByWord, showWordHidden, wasShown, onWordShown, forgetWordShown } from "../src/net/word-hidden.js"

const pk = n => n.toString(16).padStart(64, "0")
const ME = pk(1), F = pk(2), STRANGER = pk(4), BAD = pk(5), THREAD = pk(900)
let seq = 100
const note = (pubkey, content, tags = []) => ({ id: pk(seq++), kind: 1, pubkey, created_at: seq, content, tags })
const blocked = muteSet([BAD], [["word", "spoiler"], ["t", "politics"], ["e", THREAD]])
const web = gateWeb({ own: [ME], web: [F], blocked })

test("word only: kept where the gate puts it without the word; person, thread or hashtag mutes stay out", () => {
  const word = note(F, "big Spoiler ahead")
  const plain = note(F, "hello")
  const person = note(BAD, "big spoiler ahead")
  const thread = note(F, "spoiler in a muted thread", [["e", THREAD, "", "root"]])
  const hashtag = note(F, "spoiler #politics", [["t", "politics"]])
  const strangerWord = note(STRANGER, "spoiler")
  const reposted = { id: pk(seq++), kind: 6, pubkey: F, created_at: seq, content: JSON.stringify(person), tags: [["e", person.id], ["p", BAD]] }
  const { shown, outside } = gateFeed([word, plain, person, thread, hashtag, strangerWord, reposted], web)
  assert.deepEqual(shown.map(n => n.id), [word.id, plain.id])
  assert.deepEqual(outside.map(n => n.id), [strangerWord.id], "a stranger's word-only note folds as before, still hidden")
  assert.equal(hiddenOnlyByWord(word, blocked), true)
  assert.equal(hiddenOnlyByWord(strangerWord, blocked), true)
  for (const n of [plain, person, thread, hashtag, reposted]) assert.equal(hiddenOnlyByWord(n, blocked), false, n.content)
})

test("a reply to a muted person's note stays out even when only its text has the word", () => {
  const parent = note(BAD, "hi")
  const reply = note(F, "spoiler", [["e", parent.id, "", "reply"]])
  assert.deepEqual(gateFeed([reply, parent], web).shown, [])
  assert.equal(hiddenOnlyByWord(reply, blocked, id => (id === parent.id ? BAD : null)), false)
})

test("no muted words: nothing is word-hidden, and the gate is unchanged", () => {
  const people = muteSet([BAD])
  const n = note(F, "spoiler")
  assert.equal(hiddenOnlyByWord(n, people), false)
  assert.deepEqual(gateFeed([n, note(BAD, "x")], gateWeb({ web: [F], blocked: people })).shown, [n])
})

test("Show keeps that one note shown for the page load and tells listeners", () => {
  forgetWordShown()
  const seen = []
  const off = onWordShown(id => seen.push(id))
  showWordHidden("a")
  showWordHidden("a")
  assert.equal(wasShown("a"), true)
  assert.equal(wasShown("b"), false)
  assert.deepEqual(seen, ["a"])
  off()
  forgetWordShown()
})


test("Media draws no 'Hidden: muted word' row, so a note a muted word hides stays out of its tiles", () => {
  const photo = note(F, "spoiler https://h.example/a.jpg")
  const fine = note(F, "https://h.example/b.jpg")
  const { shown, outside } = gateFeed([photo, fine], web, { dropWordHidden: true })
  assert.deepEqual(shown.map(n => n.id), [fine.id])
  assert.deepEqual(outside, [])
  assert.deepEqual(gateFeed([photo, fine], web).shown.map(n => n.id), [photo.id, fine.id], "the rows keep it, with Show")
  const fs = readFileSync(new URL("../src/screens/FeedScreen.jsx", import.meta.url), "utf8")
  assert.match(fs, /gate, \{ reach, dropWordHidden: media \}\)/)
  assert.match(fs, /mediaTiles\(drawn\.filter/)
})
