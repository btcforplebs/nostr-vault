// A "Vault" line's look (net/vault-row-media.js rowLook): videos and YouTube links are thumbnails, the first other
// link is a card, and none of them stays in the words (Logen 17792f64).
import { test } from "node:test"
import assert from "node:assert/strict"
import { rowLook, rowFields, trimLink } from "../src/net/vault-row-media.js"

const note = (content, tags = [], kind = 1) => ({ id: "a".repeat(64), kind, pubkey: "b".repeat(64), created_at: 1, content, tags })

test("a video link, with or without a query, is a thumbnail and leaves the words", () => {
  const l = rowLook(note("look https://v.example/clip.mp4 and https://v.example/b.mov?x=1 done"))
  assert.deepEqual(l.media, [{ url: "https://v.example/clip.mp4", type: "video" }, { url: "https://v.example/b.mov?x=1", type: "video" }])
  assert.equal(l.preview, "look and done")
  assert.equal(l.link, null)
})

test("every YouTube shape is a thumbnail with its picture, never a card", () => {
  for (const url of ["https://www.youtube.com/watch?v=gGaOMT677TM", "https://youtu.be/gGaOMT677TM", "https://youtube.com/shorts/gGaOMT677TM", "https://m.youtube.com/watch?v=gGaOMT677TM&t=3"]) {
    const l = rowLook(note(`${url} human-blading did it better`))
    assert.deepEqual(l.media, [{ url, type: "youtube", poster: "https://i.ytimg.com/vi/gGaOMT677TM/mqdefault.jpg" }], url)
    assert.equal(l.preview, "human-blading did it better")
    assert.equal(l.link, null)
  }
})

test("an imeta video is a video (with its poster), not a picture; an imeta-only one still shows", () => {
  const tags = [["imeta", "url https://b.example/" + "c".repeat(64), "m video/mp4", "image https://b.example/poster.jpg"], ["imeta", "url https://b.example/p.png", "m image/png"]]
  const f = rowFields(note("hi", tags))
  assert.deepEqual(f.media, [{ url: "https://b.example/" + "c".repeat(64), type: "video", poster: "https://b.example/poster.jpg" }, { url: "https://b.example/p.png", type: "image" }])
  assert.deepEqual(f.images, ["https://b.example/p.png"], "only pictures are images, so no <img> of a video")
})

test("GIFs are pictures (drawn as they are, so they move)", () => {
  assert.deepEqual(rowLook(note("lol https://g.example/a.gif?w=1")).media, [{ url: "https://g.example/a.gif?w=1", type: "image" }])
})

test("the first web link that isn't media is the line's card and leaves the words; later ones stay", () => {
  const l = rowLook(note("read https://news.example/a, then https://blog.example/b. ok https://news.example/a"))
  assert.equal(l.link, "https://news.example/a")
  assert.equal(l.preview, "read, then https://blog.example/b. ok")
})

test("punctuation after a cut link joins the word before it", () => {
  assert.equal(rowLook(note("see https://i.example/pic.jpg, nice")).preview, "see, nice")
  assert.equal(trimLink("https://x.example/(a)"), "https://x.example/(a)")
  assert.equal(trimLink("https://x.example/a)."), "https://x.example/a")
})

test("a .fips page is no card and a .fips picture no picture (its name would go to DNS)", () => {
  const page = "http://npub1qqxjlqqqlr465efdc65pdqjzlm0tew3f3ca34u6p4yh6yn0edu6s79wkc6.fips/about"
  const l = rowLook(note(`at ${page}`))
  assert.equal(l.link, null)
  assert.equal(l.preview, `at ${page}`)
  const pic = "http://npub1qqxjlqqqlr465efdc65pdqjzlm0tew3f3ca34u6p4yh6yn0edu6s79wkc6.fips/" + "e4".repeat(32)
  assert.deepEqual(rowLook(note(pic)).media, [])
  assert.deepEqual(rowLook(note(pic + ".jpg")).media, [])
})

test("an article's line is its title; its media still come from its text", () => {
  const l = rowLook(note("body https://v.example/a.webm", [["title", "T"], ["summary", "S"]], 30023))
  assert.equal(l.preview, "T")
  assert.equal(l.media[0].type, "video")
})
