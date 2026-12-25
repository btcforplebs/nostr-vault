// Web twin of Apple #3171 and #3167: several photos and videos in one group message (net/group-photo.js,
// components/GroupAttach.jsx, GroupMessageMedia.jsx) and who reacted (GroupReactorsSheet.jsx).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { MAX_GROUP_MEDIA, groupMediaContent, groupPreviewText, linkWithExtension, sendGroupMedia, splitTrailingMedia, uploadStage } from "../src/net/group-photo.js"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { takeFiles, clipboardPhotos, MAX_GROUP_VIDEO } = await import("../src/components/GroupAttach.jsx")
const { groupMessageMedia } = await import("../src/components/GroupMessageMedia.jsx")
const { reactorTarget } = await import("../src/components/GroupReactorsSheet.jsx")

const ref = { relay: "wss://groups.example", id: "g1" }
const H = c => c.repeat(64)
const harness = (fail = new Set()) => {
  const sent = [], uploads = [], stages = []
  let n = 0
  const opts = {
    servers: ["https://blossom.example"], refuse: () => null, onStage: s => stages.push(s),
    size: async f => (f.w ? { width: f.w, height: f.h } : null),
    upload: async (f, o) => {
      uploads.push([f.name, o.servers]); n++
      if (fail.has(f.name)) throw new Error("No media server took it. blossom.example: 413")
      return { url: `https://blossom.example/${H(String(n))}${f.ext ?? ""}`, sha256: H(String(n)), mime: f.type, size: 100 * n, server: "https://blossom.example" }
    },
    send: async (text, r, o) => { sent.push({ text, r, ...o }); return null },
  }
  return { sent, uploads, stages, opts }
}

test("several photos and videos: each goes up, then ONE kind 9 with every link and an imeta each, in order", async () => {
  const h = harness()
  const photo = { name: "a", type: "image/jpeg", ext: ".jpg", w: 640, h: 480 }
  const video = { name: "b", type: "video/mp4", w: 1080, h: 1920 } // the server's link has no extension; a portrait clip, turned
  const hosted = { url: "https://blossom.example/" + H("c") + ".png", sha256: H("c"), mime: "image/png", size: 9, width: 10, height: 20 }
  const replyTo = { id: H("d"), from: H("e") }
  assert.equal(await sendGroupMedia({}, ref, " look ", [{ file: photo }, { file: video }, { hosted }], { ...h.opts, mentions: [H("f")], replyTo }), null)
  assert.deepEqual(h.uploads.map(u => u[0]), ["a", "b"], "the Vault item isn't uploaded again")
  assert.equal(h.sent.length, 1)
  const links = [`https://blossom.example/${H("1")}.jpg`, `https://blossom.example/${H("2")}.mp4`, hosted.url]
  assert.equal(h.sent[0].text, `look\n${links.join("\n")}`)
  assert.deepEqual(h.sent[0].imeta, [
    ["imeta", `url ${links[0]}`, "m image/jpeg", `x ${H("1")}`, "dim 640x480", "size 100"],
    ["imeta", `url ${links[1]}`, "m video/mp4", `x ${H("2")}`, "dim 1080x1920", "size 200"],
    ["imeta", `url ${links[2]}`, "m image/png", `x ${H("c")}`, "dim 10x20", "size 9"],
  ])
  assert.deepEqual(h.sent[0].mentions, [H("f")])
  assert.equal(h.sent[0].replyTo, replyTo, "the reply rides along")
  assert.deepEqual(h.stages, ["Uploading 1 of 3…", "Uploading 2 of 3…", "Uploading 3 of 3…", ""])
})

test("one upload fails: nothing is sent, and the error names which", async () => {
  const h = harness(new Set(["b"]))
  await assert.rejects(sendGroupMedia({}, ref, "x", [{ file: { name: "a", type: "image/jpeg" } }, { file: { name: "b", type: "video/mp4" } }], h.opts),
    /^Error: Nothing was sent\. Video 2 of 2: No media server took it/)
  assert.equal(h.sent.length, 0)
  // Mutation check of the gate: the same run with nothing failing does send.
  const ok = harness()
  await sendGroupMedia({}, ref, "x", [{ file: { name: "a", type: "image/jpeg" } }, { file: { name: "b", type: "video/mp4" } }], ok.opts)
  assert.equal(ok.sent.length, 1)
})

test("a Vault item with a LAN-only link is refused, not sent where nobody else can open it", async () => {
  const h = harness()
  await assert.rejects(sendGroupMedia({}, ref, "", [{ hosted: { url: "http://192.168.1.4:8080/" + H("a"), sha256: H("a") } }], h.opts), /only works on this network/)
  assert.equal(h.sent.length, 0)
})

test("not allowed to send: nothing goes up; more than the most are cut to MAX_GROUP_MEDIA", async () => {
  const h = harness()
  assert.equal(await sendGroupMedia({}, ref, "x", [{ file: { name: "a", type: "image/jpeg" } }], { ...h.opts, refuse: () => "You're not in this group." }), "You're not in this group.")
  assert.equal(h.uploads.length, 0)
  const many = Array.from({ length: 12 }, (_, i) => ({ file: { name: `p${i}`, type: "image/jpeg", ext: ".jpg" } }))
  await sendGroupMedia({}, ref, "", many, h.opts)
  assert.equal(h.uploads.length, MAX_GROUP_MEDIA)
  assert.equal(h.sent[0].imeta.length, MAX_GROUP_MEDIA)
})

test("message text, links and the row's preview", () => {
  assert.equal(groupMediaContent(" hi ", ["https://a/1.jpg", "https://a/2.mp4"]), "hi\nhttps://a/1.jpg\nhttps://a/2.mp4")
  assert.equal(groupMediaContent("", ["https://a/1.jpg"]), "https://a/1.jpg")
  assert.equal(linkWithExtension("https://b.example/abc", "video/mp4"), "https://b.example/abc.mp4")
  assert.equal(linkWithExtension("https://b.example/abc.mov", "video/mp4"), "https://b.example/abc.mov", "an extension stays")
  assert.equal(linkWithExtension("https://b.example/abc", "application/x-what"), "https://b.example/abc")
  assert.deepEqual(splitTrailingMedia("hi there\nhttps://a/1.jpg\nhttps://a/2.MP4"), { words: "hi there", media: ["https://a/1.jpg", "https://a/2.MP4"] })
  assert.deepEqual(splitTrailingMedia("https://a/1.jpg is nice"), { words: "https://a/1.jpg is nice", media: [] })
  assert.equal(groupPreviewText("https://a/1.jpg\nhttps://a/2.jpg\nhttps://a/3.png"), "3 photos")
  assert.equal(groupPreviewText("https://a/1.mp4"), "Video")
  assert.equal(groupPreviewText("https://a/1.mp4\nhttps://a/2.webm"), "2 videos")
  assert.equal(groupPreviewText("https://a/1.jpg\nhttps://a/2.jpg\nhttps://a/3.mov"), "2 photos, 1 video")
  assert.equal(groupPreviewText("look\nhttps://a/1.jpg\nhttps://a/2.mp4"), "look")
  assert.equal(uploadStage(0, 1), "Uploading…")
})

test("the tray takes photos and videos in pick order, up to the room left", () => {
  const f = (name, type) => ({ name, type })
  const { take, dropped } = takeFiles([f("1", "image/png"), f("doc", "application/pdf"), f("2", "video/mp4"), f("3", "image/jpeg")], 2)
  assert.deepEqual(take.map(x => x.name), ["1", "2"])
  assert.equal(dropped, 1)
  assert.equal(MAX_GROUP_VIDEO, 100 * 1024 * 1024)
})

test("Paste photo reads images off the clipboard, or says why not", async () => {
  assert.match((await clipboardPhotos(undefined)).why, /doesn't let the page read the clipboard/)
  assert.match((await clipboardPhotos({ read: async () => { throw new Error("denied") } })).why, /Couldn't read the clipboard/)
  assert.match((await clipboardPhotos({ read: async () => [{ types: ["text/plain"], getType: async () => new Blob(["x"]) }] })).why, /no photo/)
  const got = await clipboardPhotos({ read: async () => [{ types: ["text/plain", "image/png"], getType: async () => new Blob([new Uint8Array([1, 2])], { type: "image/png" }) }] })
  assert.equal(got.files.length, 1)
  assert.equal(got.files[0].type, "image/png")
})

test("a bubble's media is drawn as a grid only for a sender whose pictures may load, and only when every trailing link is media", () => {
  const t = "hi\nhttps://a.example/1.jpg\nhttps://a.example/2.mp4"
  assert.deepEqual(groupMessageMedia(t, true), { words: "hi", media: ["https://a.example/1.jpg", "https://a.example/2.mp4"] })
  assert.equal(groupMessageMedia(t, false), null, "a stranger's stays behind a tap")
  assert.equal(groupMessageMedia("just words", true), null)
  assert.equal(groupMessageMedia("http://npub1abc.fips/" + H("a") + ".jpg", true), null, "a mesh link never becomes an <img>")
})

test("a tap on a bubble's chips names that bubble's message; a tap elsewhere names none", () => {
  const bubble = { dataset: { id: H("a") } }
  const chips = { closest: s => (s === "[data-id]" ? bubble : null) }
  const inChip = { closest: s => (s === ".msg-reactions" ? chips : null) }
  assert.equal(reactorTarget(inChip), H("a"))
  assert.equal(reactorTarget({ closest: () => null }), "")
  assert.equal(reactorTarget(null), "")
})

test("U4: words typed while the media went up stay in the box; the sent words are cleared", async () => {
  const { boxAfterSend } = await import("../src/net/group-photo.js")
  assert.equal(boxAfterSend("look at this ", "look at this"), "")
  assert.equal(boxAfterSend("look at this and also", "look at this"), "look at this and also")
  assert.equal(boxAfterSend("", ""), "")
  const src = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /const left = boxAfterSend\(d\.text, typed\); return \{ uploading: null, text: left/)
})
