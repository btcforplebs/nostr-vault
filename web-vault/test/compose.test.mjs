// Compose: photo uploads (BUD-02, as the iPhone uploads), @mentions, and what a post and a draft carry.
// Throwaway keys, a stubbed fetch and stubbed relays: nothing is uploaded or published.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils" // Vite 8's own transformer
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import { decode, npubEncode } from "nostr-tools/nip19"
import { putProfile } from "../src/net/profiles.js"
import { DEFAULT_MEDIA_SERVERS, imetaTag, mediaServers, megabytes, refusal, serverList, sha256Hex, uploadAuthTemplate, uploadPhoto } from "../src/net/upload.js"
import { storeNames } from "../src/haven/vault.js"
import { EMPTY_DRAFT, addPhotos, movePhoto, photoToken, removePhoto, slotOrder, updatePhoto } from "../src/screens/compose/draft-model.js"

registerHooks({
  load(url, context, next) {
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { mentionAt, mentionedPubkeys, rankPeople, resolveMentions, toNostr, uniqueToken } = await import("../src/components/MentionPicker.jsx")
const { buildPost, draftKey, draftOf, isAudio, isMedia, isVideo, keyboardFrame } = await import("../src/screens/ComposeScreen.jsx")

const me = generateSecretKey(), other = generateSecretKey()
const pk = sk => getPublicKey(sk)
const ctxFor = (sk = me) => ({
  session: { pubkey: pk(me) },
  signer: { signEvent: async t => finalizeEvent(t, sk) },
  account: { relays: { read: ["wss://r.example"], write: ["wss://w.example"] }, follows: [] },
  vault: { outbox: { query: async () => [], event: async () => ({ ok: true }) } },
})
const photo = (bytes = [1, 2, 3, 4], type = "image/png") => ({ type, arrayBuffer: async () => new Uint8Array(bytes).buffer })
const decodeAuth = h => JSON.parse(Buffer.from(h.replace(/^Nostr /, ""), "base64").toString("utf8"))
const ok = body => ({ ok: true, status: 200, headers: { get: () => null }, json: async () => body })
const fail = (status, reason) => ({ ok: false, status, headers: { get: k => (k === "X-Reason" ? reason : null) } })

test("media servers: the account's kind 10063 in its order, dead and non-https hosts dropped; else the iPhone's defaults", () => {
  const ev = { tags: [["server", "https://cdn.example.com/"], ["server", "http://plain.example.com"], ["server", "https://cdn.satellite.earth"], ["server", "http://localhost:3355"], ["relay", "x"]] }
  assert.deepEqual(serverList(ev), ["https://cdn.example.com", "http://localhost:3355"])
  assert.deepEqual(serverList({ tags: [] }), DEFAULT_MEDIA_SERVERS)
  assert.deepEqual(serverList(undefined), ["https://blossom.nostr.build", "https://blossom.primal.net"])
})

test("media servers come from Haven first, then the account's relays (kept in Haven after)", async () => {
  const c = ctxFor(), list = finalizeEvent({ kind: 10063, created_at: 1, tags: [["server", "https://mine.example"]], content: "" }, me)
  const kept = []
  c.vault.outbox = { query: async () => [], event: async e => { kept.push(e); return { ok: true } } }
  assert.deepEqual(await mediaServers(c, { query: async () => [list] }), ["https://mine.example"])
  assert.equal(kept[0].id, list.id)
  c.vault.outbox.query = async () => [list]
  assert.deepEqual(await mediaServers(c, { query: async () => { throw new Error("network asked") } }), ["https://mine.example"])
  // Someone else's list is not this account's.
  c.vault.outbox.query = async () => []
  const theirs = finalizeEvent({ kind: 10063, created_at: 2, tags: [["server", "https://theirs.example"]], content: "" }, other)
  assert.deepEqual(await mediaServers(c, { query: async () => [theirs] }), DEFAULT_MEDIA_SERVERS)
})

test("the upload authorisation is BUD-02's: t upload, x hash, an hour's expiration", () => {
  const t = uploadAuthTemplate("ab".repeat(32), 1000)
  assert.equal(t.kind, 24242)
  assert.deepEqual(t.tags, [["t", "upload"], ["x", "ab".repeat(32)], ["expiration", "4600"]])
  assert.deepEqual(uploadAuthTemplate("ab".repeat(32), 1000, [], ["https://a.example", "https://A.example/x", "https://b.example:8443"]).tags.filter(t => t[0] === "server"),
    [["server", "a.example"], ["server", "b.example"]], "BUD-11: the servers it is for, once each")
})

test("a photo goes to the first server that takes it, signed by the account, the hash checked", async () => {
  const file = photo(), sha = await sha256Hex(new Uint8Array([1, 2, 3, 4]))
  const calls = []
  const fetch = async (url, init) => {
    calls.push({ url, init })
    if (url.startsWith("https://down.example")) return fail(503, "busy")
    if (url.startsWith("https://liar.example")) return ok({ url: "https://liar.example/x.png", sha256: "00".repeat(32) })
    return ok({ url: `https://good.example/${sha}.png`, sha256: sha, type: "image/png" })
  }
  const up = await uploadPhoto(file, { ctx: ctxFor(), servers: ["https://down.example", "https://liar.example", "https://good.example"], fetch, wait: async () => {} })
  assert.deepEqual(up, { url: `https://good.example/${sha}.png`, sha256: sha, mime: "image/png", size: 4, server: "https://good.example" })
  // Each server is asked first (BUD-06 HEAD, which these answer as they would a PUT: none refuses), then sent the file.
  const puts = calls.filter(c => c.init.method === "PUT")
  // down.example's 503 gets one more try (upload.js again); the liar's answer is a 200, not retried.
  assert.deepEqual(puts.map(c => c.url), ["https://down.example/upload", "https://down.example/upload", "https://liar.example/upload", "https://good.example/upload"])
  assert.equal(calls.filter(c => c.init.method === "HEAD").length, 3)
  const auth = decodeAuth(puts[3].init.headers.Authorization)
  assert.equal(puts[3].init.method, "PUT")
  assert.equal(auth.kind, 24242)
  assert.equal(auth.pubkey, pk(me))
  assert.ok(verifyEvent(auth))
  assert.deepEqual(auth.tags.find(t => t[0] === "x"), ["x", sha])
  // One signature for every server tried.
  assert.equal(new Set(calls.filter(c => c.init.method !== "GET").map(c => c.init.headers.Authorization)).size, 1)
})

test("BUD-06: a server that refuses at the pre-check is never sent the file, and its reason is shown", async () => {
  const sha = await sha256Hex(new Uint8Array([1, 2, 3, 4]))
  const calls = []
  const fetch = async (url, init) => {
    calls.push({ url, method: init.method, headers: init.headers })
    if (url.startsWith("https://strict.example") && init.method === "HEAD") return fail(413, "max 1 KB here")
    if (url.startsWith("https://old.example") && init.method === "HEAD") return fail(404, "")
    if (init.method === "GET") { calls.pop(); return ok({}) } // the look at the uploaded link (upload-loads.test.mjs)
    return ok({ url: `https://old.example/${sha}.png`, sha256: sha, type: "image/png" })
  }
  const up = await uploadPhoto(photo(), { ctx: ctxFor(), servers: ["https://strict.example", "https://old.example"], fetch })
  assert.equal(up.server, "https://old.example", "a server with no HEAD /upload still gets the upload")
  assert.deepEqual(calls.map(c => `${c.method} ${c.url}`), ["HEAD https://strict.example/upload", "HEAD https://old.example/upload", "PUT https://old.example/upload"])
  assert.equal(calls[0].headers["X-SHA-256"], sha)
  assert.equal(calls[0].headers["X-Content-Length"], "4")
  assert.equal(calls[0].headers["X-Content-Type"], "image/png")
  await assert.rejects(uploadPhoto(photo(), { ctx: ctxFor(), servers: ["https://strict.example"], fetch }),
    /No media server took it\. strict\.example: too large \(0\.0 MB\), max 1 KB here/)
})

test("BUD-06: only a real no stops an upload; a pre-check that can't run goes ahead", async () => {
  const { precheckAllows, precheck } = await import("../src/net/upload.js")
  for (const s of [200, 204, 404, 405, 408, 429, 500, 503, undefined]) assert.ok(precheckAllows(s), String(s))
  for (const s of [400, 401, 402, 403, 413, 415]) assert.ok(!precheckAllows(s), String(s))
  assert.equal(await precheck("https://x.example", { sha256: "a", size: 1, mime: "image/png", auth: "Nostr x", fetch: () => Promise.reject(new TypeError("CORS")) }), "")
})

test("no server took it: every reason is in the error", async () => {
  const fetch = async url => (url.includes("a.example") ? fail(401, "auth required") : Promise.reject(new Error("Failed to fetch")))
  await assert.rejects(uploadPhoto(photo(), { ctx: ctxFor(), servers: ["https://a.example", "https://b.example"], fetch }),
    /No media server took it\. a\.example: auth required · b\.example: Failed to fetch/)
})

test("a signer on another account never uploads", async () => {
  let fetched = 0
  await assert.rejects(uploadPhoto(photo(), { ctx: ctxFor(other), servers: ["https://a.example"], fetch: async () => { fetched++ } }), /different account/)
  assert.equal(fetched, 0)
})

test("imeta: url, m, x, dim, size, alt; unknown fields left out", () => {
  assert.deepEqual(imetaTag({ url: "https://x/a.jpg", mime: "image/jpeg", sha256: "ab", width: 640, height: 480, size: 99, alt: "a\nb" }),
    ["imeta", "url https://x/a.jpg", "m image/jpeg", "x ab", "dim 640x480", "size 99", "alt a b"])
  assert.deepEqual(imetaTag({ url: "https://x/a.jpg" }), ["imeta", "url https://x/a.jpg"])
  assert.equal(imetaTag({}), null)
})

test("the @query at the caret: at the start or after a space, until a space", () => {
  assert.deepEqual(mentionAt("hi @al", 6), { start: 3, end: 6, query: "al" })
  assert.deepEqual(mentionAt("@", 1), { start: 0, end: 1, query: "" })
  assert.equal(mentionAt("mail@al", 7), null)
  assert.equal(mentionAt("hi @al there", 12), null)
  assert.deepEqual(mentionAt("hi @al there", 6), { start: 3, end: 6, query: "al" })
})

const A = "a".repeat(64), B = "b".repeat(64), C = "c".repeat(64)

test("tokens are unique: a second person with the same name gets a pubkey suffix", () => {
  assert.equal(uniqueToken("Alice", A, {}), "@Alice")
  assert.equal(uniqueToken("Alice", A, { "@Alice": A }), "@Alice")
  assert.equal(uniqueToken("Alice", B, { "@Alice": A }), "@Alice·bbbbbbbb")
  assert.equal(uniqueToken("", C, {}), "@cccccccc")
})

test("posting: tokens become nostr:npub (longest first, whole tokens only), and only the ones still there get p tags", () => {
  const map = { "@Al": A, "@Alice": B, "@Gone": C }
  const text = "hi @Alice and @Al, not @Alfred"
  assert.equal(toNostr(text, map), `hi nostr:${npubEncode(B)} and nostr:${npubEncode(A)}, not @Alfred`)
  assert.deepEqual(mentionedPubkeys(text, map).sort(), [A, B].sort())
})

test("suggestions: follows first, then names starting with the query, then shorter names", () => {
  for (const [pkx, name] of [[A, "Zed Alpha"], [B, "Alpha"], [C, "Alphabet"]])
    putProfile({ kind: 0, pubkey: pkx, created_at: 1, content: JSON.stringify({ name }) })
  assert.deepEqual(rankPeople("alp", [A, B, C], [A]), [A, B, C])
  assert.deepEqual(rankPeople("alp", [A, B, C], []), [B, C, A])
  assert.deepEqual(rankPeople("nobody", [A, B, C], [A]), [])
})

// B3 + B12 (Messages UX check 2026-11-18): the New message / mention picker never offers someone you blocked, and a
// stranger's picture waits (their server would learn your IP as you type), as on the inbox rows.
test("suggestions: blocked people are never offered; strangers' pictures don't load", () => {
  assert.deepEqual(rankPeople("alp", [A, B, C], [A], new Set([B])), [A, C])
  assert.deepEqual(rankPeople("", [A], [A], new Set([A])), [])
  const src = readFileSync(new URL("../src/components/MentionPicker.jsx", import.meta.url), "utf8")
  assert.match(src, /rankPeople\(query, \[\.\.\.thread, \.\.\.follows, \.\.\.found\], follows, blocked, \{/)
  assert.match(src, /<Avatar pubkey=\{pk\} size=\{28\} load=\{follows\.includes\(pk\) \|\| pk === ctx\.session\?\.pubkey\} \/>/)
  const thread = readFileSync(new URL("../src/screens/ConversationScreen.jsx", import.meta.url), "utf8")
  assert.doesNotMatch(thread, /blocked this person on your phone/, "a block made on the web isn't 'on your phone'")
})

test("a post with a mention and photos: reply tags, the mention's p tag once, a link and an imeta per photo", () => {
  const author = generateSecretKey()
  const parent = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "root" }, author)
  const photos = [{ url: "https://m/1.png", mime: "image/png", sha256: "11", width: 2, height: 1, size: 5 }, { url: "https://m/2.png" }]
  const { content, tags } = buildPost({ text: "  look @Alice  ", mentions: { "@Alice": A, "@Old": B }, photos, target: { mode: "reply", id: parent.id }, parent })
  assert.equal(content, `look nostr:${npubEncode(A)}\nhttps://m/1.png\nhttps://m/2.png`)
  assert.deepEqual(tags, [
    ["e", parent.id, "", "root", parent.pubkey], ["p", parent.pubkey], ["p", A],
    ["imeta", "url https://m/1.png", "m image/png", "x 11", "dim 2x1", "size 5"], ["imeta", "url https://m/2.png"],
  ])
})

test("a quote with a photo: the photo link before the nevent line", () => {
  const author = generateSecretKey()
  const parent = finalizeEvent({ kind: 1, created_at: 1, tags: [], content: "q" }, author)
  const { content, tags } = buildPost({ text: "", mentions: {}, photos: [{ url: "https://m/1.png" }], target: { mode: "quote", id: parent.id }, parent })
  const [link, ref] = content.split("\nnostr:")
  assert.equal(link, "https://m/1.png")
  assert.equal(decode(ref).data.id, parent.id)
  assert.equal(tags[0][0], "q")
})

test("typed #hashtags become t tags (NoteTagging), once each, and a URL fragment doesn't", () => {
  const { content, tags } = buildPost({ text: "gm #Nostr #nostr see https://x.com/a#b #日本", mentions: {}, photos: [], target: null, parent: null })
  assert.equal(content, "gm #Nostr #nostr see https://x.com/a#b #日本")
  assert.deepEqual(tags.filter(t => t[0] === "t"), [["t", "nostr"], ["t", "日本"]])
})

test("custom emoji picked in the Emoji napplet: an emoji tag each while in the text, kept with the draft (NIP-30)", () => {
  const emojis = { soapbox: "https://cdn.example/s.png", dropped: "https://cdn.example/d.png" }
  const { content, tags } = buildPost({ text: "gm :soapbox:", mentions: {}, photos: [], target: null, parent: null, emojis })
  assert.equal(content, "gm :soapbox:")
  assert.deepEqual(tags.filter(t => t[0] === "emoji"), [["emoji", "soapbox", "https://cdn.example/s.png"]])
  assert.deepEqual(draftOf("gm :soapbox:", {}, [], emojis).emojis, { soapbox: "https://cdn.example/s.png" })
  assert.equal("emojis" in draftOf("gm", {}, [], emojis), false)
})

test("a draft keeps the text, the mentions still in it and only uploaded photos; one per target", () => {
  const d = draftOf("hi @Alice", { "@Alice": A, "@Bob": B }, [{ id: 1, url: "https://m/1.png", sha256: "1", preview: "blob:x", file: {}, status: "done" }, { id: 2, status: "uploading", preview: "blob:y" }])
  assert.deepEqual(d, { text: "hi @Alice", mentions: { "@Alice": A }, photos: [{ url: "https://m/1.png", sha256: "1", mime: undefined, size: undefined, width: undefined, height: undefined }] })
  assert.equal(draftKey(null), "new")
  assert.equal(draftKey({ mode: "reply", id: A }), `reply:${A}`)
})

test("sign-out deletes the drafts database with Haven's own", async () => {
  const pubkey = pk(me)
  const idb = { databases: async () => [{ name: `haven:${pubkey}:drafts` }, { name: `haven:${pk(other)}:drafts` }] }
  const names = await storeNames(pubkey, idb)
  assert.ok(names.includes(`haven:${pubkey}:drafts`))
  assert.ok(!names.includes(`haven:${pk(other)}:drafts`))
})

// Review fixes (Tom, PR 699).
test("a deleted mention leaves no p tag: '@Al' doesn't match inside '@Al·bbbbbbbb' or its '-2' form", () => {
  const map = { "@Al": A, "@Al·bbbbbbbb": B, "@Al·bbbbbbbb-2": C }
  for (const [text, want] of [["hi @Al·bbbbbbbb", [B]], ["hi @Al·bbbbbbbb-2", [C]], ["@Al and @Al·bbbbbbbb", [A, B]], ["nobody", []]]) {
    const { content, pubkeys } = resolveMentions(text, map)
    assert.deepEqual(pubkeys, want, text)
    // The p tags are exactly the npubs in the content.
    assert.deepEqual([...content.matchAll(/nostr:(npub1[a-z0-9]+)/g)].map(m => decode(m[1]).data).filter((v, i, a) => a.indexOf(v) === i), want, text)
    assert.deepEqual(mentionedPubkeys(text, map), want, text)
  }
  const { tags } = buildPost({ text: "hi @Al·bbbbbbbb", mentions: map, photos: [], target: null, parent: null })
  assert.deepEqual(tags, [["p", B]])
})

test("a token must start a word: 'bob@Al' and an email stay text", () => {
  const map = { "@Al": A }
  assert.deepEqual(resolveMentions("bob@Al, mail me at x@Al", map), { content: "bob@Al, mail me at x@Al", pubkeys: [] })
  assert.deepEqual(resolveMentions("@Al\n@Al", map).pubkeys, [A])
  assert.equal(resolveMentions("(@Al)", map).pubkeys.length, 0) // as mentionAt: only after the start or whitespace
})

test("an upload answer without a sha256 is not used", async () => {
  const fetch = async url => ok(url.includes("nohash") ? { url: "https://nohash.example/x.png" } : { url: "https://good.example/y.png", sha256: await sha256Hex(new Uint8Array([9])) })
  const up = await uploadPhoto(photo([9]), { ctx: ctxFor(), servers: ["https://nohash.example", "https://good.example"], fetch })
  assert.equal(up.server, "https://good.example")
  await assert.rejects(uploadPhoto(photo([9]), { ctx: ctxFor(), servers: ["https://nohash.example"], fetch }), /nohash\.example: didn't confirm the file's hash/)
})

test("sign-out deletes the drafts database on browsers without indexedDB.databases() too", async () => {
  const pubkey = pk(me)
  const names = await storeNames(pubkey, {}) // Firefox < 126: no databases()
  assert.ok(names.includes(`haven:${pubkey}:drafts`))
})

test("photos, videos and audio can be attached, nothing else; a tile knows a video or audio by its mime or its file", () => {
  assert.ok(isMedia({ type: "image/heic" }) && isMedia({ type: "video/mp4" }) && isMedia({ type: "video/quicktime" }))
  assert.ok(isMedia({ type: "audio/mpeg" }) && isMedia({ type: "audio/mp4" }) && isMedia({ type: "audio/ogg" }))
  assert.ok(!isMedia({ type: "application/pdf" }) && !isMedia({ type: "" }) && !isMedia(null))
  assert.ok(isVideo({ mime: "video/mp4" }) && isVideo({ file: { type: "video/webm" } }))
  assert.ok(!isVideo({ mime: "image/png" }) && !isVideo({}) && !isVideo({ mime: "audio/mpeg" }))
  assert.ok(isAudio({ mime: "audio/mpeg" }) && isAudio({ file: { type: "audio/wav" } }) && !isAudio({ mime: "video/mp4" }))
})

test("the composer writes no ALT: a draft drops it, even one an older draft carried, and keeps post order", () => {
  const d = draftOf("x\nhttps://m/p.png", {}, [{ id: 1, url: "https://m/v.mp4", mime: "video/mp4", alt: "A dog on a beach", status: "done" }, { id: 2, url: "https://m/p.png", alt: "a", status: "done" }])
  assert.deepEqual(d.photos.map(p => p.url), ["https://m/p.png", "https://m/v.mp4"])
  assert.ok(d.photos.every(p => !("alt" in p)))
})

test("a video goes in the note as a link with its own imeta", () => {
  const { content, tags } = buildPost({ text: "look", mentions: {}, target: null, parent: null,
    photos: [{ url: "https://m/v.mp4", mime: "video/mp4", sha256: "ab", width: 1920, height: 1080, size: 5e6 }] })
  assert.equal(content, "look\nhttps://m/v.mp4")
  assert.deepEqual(tags.find(t => t[0] === "imeta"), ["imeta", "url https://m/v.mp4", "m video/mp4", "x ab", "dim 1920x1080", "size 5000000"])
})

test("an audio file goes in the note as a link with its own imeta", () => {
  const { content, tags } = buildPost({ text: "", mentions: {}, target: null, parent: null, photos: [{ url: "https://m/s.mp3", mime: "audio/mpeg", sha256: "cd", size: 4e6 }] })
  assert.equal(content, "https://m/s.mp3")
  assert.deepEqual(tags.find(t => t[0] === "imeta"), ["imeta", "url https://m/s.mp3", "m audio/mpeg", "x cd", "size 4000000"])
})

test("a size refusal says so, with the file's size and the server's reason", async () => {
  const res = (status, reason) => ({ status, headers: { get: h => (h === "X-Reason" ? reason : null) } })
  assert.equal(refusal(res(413, "max 100 MB"), 250e6), "too large (250 MB), max 100 MB")
  assert.equal(refusal(res(413, null), 4.2e6), "too large (4.2 MB)")
  assert.equal(refusal(res(401, "auth required"), 1), "auth required")
  assert.equal(refusal(res(500, null), 1), "HTTP 500")
  assert.equal(megabytes(12.6e6), "13 MB")
  const fetch = async () => fail(413, "file too big")
  await assert.rejects(uploadPhoto(photo(), { ctx: ctxFor(), servers: ["https://a.example"], fetch }), /a\.example: too large \(0\.0 MB\), file too big/)
})

test("the sheet is pinned to the visible area only while a keyboard is up, not when zoomed", () => {
  // iPhone 17 Pro Safari: 714 px tall, the keyboard leaves 380 and Safari has scrolled the page 60 px to the caret.
  assert.equal(keyboardFrame({ height: 714, scale: 1, offsetTop: 0 }, 714), null)
  assert.deepEqual(keyboardFrame({ height: 380, scale: 1, offsetTop: 60 }, 714), { top: 60, height: 380 })
  // Pinch zoom shrinks the visual viewport just as much, with no keyboard: height * scale is still the whole screen.
  assert.equal(keyboardFrame({ height: 357, scale: 2, offsetTop: 120 }, 714), null)
  assert.equal(keyboardFrame({ height: 476.6, scale: 1.4981, offsetTop: 9.5 }, 714), null)
  // Zoomed and typing: what's left after cancelling the zoom is the keyboard.
  assert.deepEqual(keyboardFrame({ height: 190, scale: 2, offsetTop: 30 }, 714), { top: 30, height: 190 })
  assert.equal(keyboardFrame(undefined, 714), null)
})

// The media organizer (plan NV_MEDIA_UPLOADER_PLAN_2026_12_10 §2): the strip shows the post order, and the post order is
// the strip. Vectors 1-6 are the plan's, copied here as every lane copies them.
const pic = id => ({ id, status: "uploading", preview: `blob:${id}` })
const up = id => ({ url: `https://m/${id}.png`, status: "done", sha256: `${id}${id}` })
const ids = d => slotOrder(d.text, d.photos).map(p => p.id)
const imetaUrls = tags => tags.filter(t => t[0] === "imeta").map(t => t[1].slice(4))
const posted = d => buildPost({ text: d.text, mentions: {}, photos: slotOrder(d.text, d.photos).filter(p => p.url), target: null, parent: null })

test("pick 3: the strip reads 1-2-3 and the note posts 1-2-3, even when the uploads land 3-2-1", () => {
  for (const text of ["", "hi"]) {
    let d = addPhotos({ ...EMPTY_DRAFT, text }, [pic(1), pic(2), pic(3)], text.length)
    assert.deepEqual(ids(d), [1, 2, 3])
    for (const id of [3, 2, 1]) d = updatePhoto(d, id, up(id))
    assert.deepEqual(ids(d), [1, 2, 3])
    const { content, tags } = posted(d)
    assert.equal(content, `${text ? "hi\n" : ""}https://m/1.png\nhttps://m/2.png\nhttps://m/3.png`)
    assert.deepEqual(imetaUrls(tags), [1, 2, 3].map(i => `https://m/${i}.png`))
  }
})

test("organizer 1: three picked into an empty box, 3 dragged to the front: the note ends 3,1,2 and imeta reads 3,1,2", () => {
  let d = addPhotos(EMPTY_DRAFT, [pic(1), pic(2), pic(3)])
  for (const id of [1, 2, 3]) d = updatePhoto(d, id, up(id))
  d = movePhoto(d, 3, 0)
  assert.deepEqual(ids(d), [3, 1, 2])
  const { content, tags } = posted(d)
  assert.equal(content, "https://m/3.png\nhttps://m/1.png\nhttps://m/2.png")
  assert.deepEqual(imetaUrls(tags), [3, 1, 2].map(i => `https://m/${i}.png`))
})

test("organizer 2: swapping two placed links moves only the links; the words stay", () => {
  const d = { ...EMPTY_DRAFT, text: "Hello\nhttps://m/1.png\nworld\nhttps://m/2.png", photos: [{ id: 1, ...up(1) }, { id: 2, ...up(2) }] }
  const e = movePhoto(d, 2, 0)
  assert.equal(e.text, "Hello\nhttps://m/2.png\nworld\nhttps://m/1.png")
  assert.deepEqual(ids(e), [2, 1])
  assert.deepEqual(imetaUrls(posted(e).tags), ["https://m/2.png", "https://m/1.png"])
})

test("organizer 3: a trailing one dragged before a placed one takes its slot; the placed one becomes trailing", () => {
  const d = { ...EMPTY_DRAFT, text: "a\nhttps://m/1.png\nb", photos: [{ id: 1, ...up(1) }, { id: 2, ...up(2) }] }
  const e = movePhoto(d, 2, 0)
  assert.equal(e.text, "a\nhttps://m/2.png\nb")
  assert.deepEqual(ids(e), [2, 1])
  assert.equal(posted(e).content, "a\nhttps://m/2.png\nb\nhttps://m/1.png")
})

test("organizer 4: moved while still uploading, its placeholder moves, and its link lands in the new slot", () => {
  let d = addPhotos({ ...EMPTY_DRAFT, text: "x" }, [pic(1), pic(2)], 1)
  d = updatePhoto(d, 1, up(1))
  assert.equal(d.text, `x\nhttps://m/1.png\n${photoToken(2)}\n`)
  d = movePhoto(d, 2, 0)
  assert.equal(d.text, `x\n${photoToken(2)}\nhttps://m/1.png\n`)
  d = updatePhoto(d, 2, up(2))
  assert.equal(posted(d).content, "x\nhttps://m/2.png\nhttps://m/1.png")
  // Trailing while uploading: no placeholder, its place in the order is kept for when it lands.
  let t = addPhotos(EMPTY_DRAFT, [pic(1), pic(2)])
  t = updatePhoto(movePhoto(t, 2, 0), 1, up(1))
  t = updatePhoto(t, 2, up(2))
  assert.equal(posted(t).content, "https://m/2.png\nhttps://m/1.png")
})

test("organizer 5: links reordered by editing the text re-sort the strip to match", () => {
  const d = { ...EMPTY_DRAFT, text: "https://m/2.png\nmid\nhttps://m/1.png", photos: [{ id: 1, ...up(1) }, { id: 2, ...up(2) }, { id: 3, ...up(3) }] }
  assert.deepEqual(ids(d), [2, 1, 3])
  assert.deepEqual(imetaUrls(posted(d).tags), [2, 1, 3].map(i => `https://m/${i}.png`))
  // buildPost itself writes imeta in the note's order, whatever order the photos come in (was photos order).
  const { content, tags } = buildPost({ text: d.text, mentions: {}, photos: d.photos, target: null, parent: null })
  assert.equal(content, "https://m/2.png\nmid\nhttps://m/1.png\nhttps://m/3.png")
  assert.deepEqual(imetaUrls(tags), [2, 1, 3].map(i => `https://m/${i}.png`))
})

test("organizer 6: removing the middle one keeps the others' order, its link and line break go", () => {
  const d = { ...EMPTY_DRAFT, text: "a\nhttps://m/1.png\nhttps://m/2.png\nhttps://m/3.png", photos: [1, 2, 3].map(i => ({ id: i, ...up(i) })) }
  const e = removePhoto(d, 2)
  assert.equal(e.text, "a\nhttps://m/1.png\nhttps://m/3.png")
  assert.deepEqual(ids(e), [1, 3])
})

test("organizer: a link that is the start of another link never claims the longer one's slot (Tron #3476)", () => {
  const P = "https://b/abc", Q = "https://b/abc.mp4"
  const d = { ...EMPTY_DRAFT, text: `t\n${Q}\n${P}`, photos: [{ id: 1, url: P, status: "done" }, { id: 2, url: Q, status: "done" }] }
  assert.deepEqual(ids(d), [2, 1])
  const e = movePhoto(d, 1, 0)
  assert.equal(e.text, `t\n${P}\n${Q}`)
  assert.deepEqual(ids(e), [1, 2])
  assert.ok(!e.text.includes(".mp4.mp4"))
  // Words after a link on its line still count as its end; a link inside a longer word does not.
  assert.deepEqual(ids({ ...d, text: `${P} nice\n${Q}` }), [1, 2])
})

test("organizer: once uploaded, a photo's slot is its link, not a pasted copy of its old placeholder (Tron #3476)", () => {
  const A = "https://m/1.png", B = "https://m/2.png"
  const d = { ...EMPTY_DRAFT, text: `hi\n${A}\n\n${photoToken(1)}\n${B}`, photos: [{ id: 1, ...up(1) }, { id: 2, ...up(2) }] }
  assert.deepEqual(ids(d), [1, 2])
  const e = movePhoto(d, 2, 0)
  assert.equal(e.text, `hi\n${B}\n\n${photoToken(1)}\n${A}`)
  assert.deepEqual(ids(e), [2, 1])
})

test("a move past either end or of an unknown id changes nothing", () => {
  const d = addPhotos(EMPTY_DRAFT, [pic(1), pic(2)])
  assert.deepEqual(ids(movePhoto(d, 1, -1)), [1, 2])
  assert.deepEqual(ids(movePhoto(d, 2, 9)), [1, 2])
  assert.equal(movePhoto(d, 7, 0), d)
})

test("organizer tiles: a kind per mime, a clock for audio, and the drag preview's order", async () => {
  const { clock, kindOf, moved } = await import("../src/screens/compose/ComposeAttachments.jsx")
  assert.deepEqual(["image/png", "video/mp4", "audio/mpeg"].map(mime => kindOf({ mime })), ["Photo", "Video", "Audio"])
  assert.deepEqual([0, 7.9, 62, 3723, NaN].map(clock), ["0:00", "0:07", "1:02", "1:02:03", "0:00"])
  assert.deepEqual(moved([1, 2, 3], 2, 0), [3, 1, 2])
  assert.deepEqual(moved([1, 2, 3], 0, 2), [2, 3, 1])
})
