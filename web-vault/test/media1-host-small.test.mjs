// A photo with no imeta thumb drew its original on the Media grid (MEDIA-1, bug+perf board 12-05): only 2 of 63
// photos in a sample of 2,001 notes named a thumb. Now the photo's own host's small copy, where it makes one.
import test from "node:test"
import assert from "node:assert/strict"
import { photoThumb, hostSmall, withThumbs, HOST_SMALL_MIN_BYTES } from "../src/components/grid-thumb.js"

const H = "9c79ce1cba7854945cc5b8d318e49a680eb45fa05e91cce34221a351615b0fa7"
const imeta = (url, ...parts) => [["imeta", `url ${url}`, ...parts]]

test("a nostr.build photo with no thumb draws the host's 240p copy, not the original", () => {
  assert.equal(photoThumb(`https://image.nostr.build/${H}.jpg`, []), `https://image.nostr.build/resp/240p/${H}.jpg`)
  assert.equal(photoThumb("https://i.nostr.build/1znbHmjYnGBWQNpGicq0ax.jpg", []), "https://i.nostr.build/resp/240p/1znbHmjYnGBWQNpGicq0ax.jpg")
})

test("nostr.build's Blossom (*.blossom.band) is asked for its 320 px copy", () => {
  const u = `https://npub1abc.blossom.band/${H}.png`
  assert.equal(photoThumb(u, []), `${u}?w=320`)
})

test("the note's own thumb still comes first", () => {
  const u = `https://image.nostr.build/${H}.jpg`
  assert.equal(photoThumb(u, imeta(u, "thumb https://cdn.example/t.webp")), "https://cdn.example/t.webp")
})

test("an original the note says is small is drawn as it is: the copy can be larger", () => {
  const u = `https://image.nostr.build/${H}.jpg`
  assert.equal(photoThumb(u, imeta(u, `size ${HOST_SMALL_MIN_BYTES - 1}`)), undefined)
  assert.equal(photoThumb(u, imeta(u, `size ${HOST_SMALL_MIN_BYTES * 10}`)), `https://image.nostr.build/resp/240p/${H}.jpg`)
})

test("no copy for a GIF, a copy already, another host, a plain-http or odd link", () => {
  for (const u of [`https://image.nostr.build/${H}.gif`, `https://image.nostr.build/resp/240p/${H}.jpg`, `https://image.nostr.build/thumb/${H}.jpg`,
    `https://blossom.primal.net/${H}.jpg`, `http://image.nostr.build/${H}.jpg`, `https://image.nostr.build/${H}.jpg?x=1`, `https://evil.nostr.build.example.com/${H}.jpg`, undefined])
    assert.equal(hostSmall(u), undefined, String(u))
})

test("Vault › Media rows get the host's copy too", () => {
  const url = `https://image.nostr.build/${H}.jpg`
  const [row] = withThumbs("media", "notes", [{ url, noteId: "n1", item: { type: "image", url } }], [{ id: "n1", tags: [] }])
  assert.equal(row.thumb, `https://image.nostr.build/resp/240p/${H}.jpg`)
})
