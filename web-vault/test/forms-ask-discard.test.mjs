// Selling something, a diVine, a song, an episode, a show and a meme ask before Cancel, Back or a swipe throws away
// what's filled in. An untouched form closes at once, and so does one whose draft is kept when a tab opens over it.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { registerHooks } from "node:module"
// A window with a history, before anything loads: leave-guard.js puts its listener on it as it loads.
const heard = []
const emit = (type, e = {}) => { let on = true; e.stopImmediatePropagation = () => { on = false }; for (const [t, f] of [...heard]) if (on && t === type) f(e) }
globalThis.window = globalThis; globalThis.parent = globalThis
globalThis.addEventListener = (t, f) => { heard.push([t, f]) }
globalThis.removeEventListener = (t, f) => { const i = heard.findIndex(x => x[0] === t && x[1] === f); if (i >= 0) heard.splice(i, 1) }
const { account, mediaServer, picture } = await import("./support/composers.mjs")
const { draw, settle } = await import("./support/screen.mjs")
const { finalizeEvent, generateSecretKey } = await import("nostr-tools/pure")
const { startNavDepth } = await import("../src/components/nav-depth.js")
await import("../src/net/leave-guard.js")
// Node loads neither fonts nor canvases: the meme editor's drawing is stood in for.
registerHooks({ load: (u, c, next) => (u.endsWith("/meme-render.js") ? { format: "module", shortCircuit: true, source: `
  export const loadPicture = async () => ({ width: 10, height: 10, frames: [{ delay: 1 }], animated: false }), loadFont = async () => {}
  export const drawCaption = () => 10, drawFrame = () => {}, exportGif = async () => null, exportPng = async () => null` } : next(u, c)) })
const { ListingCompose } = await import("../src/screens/compose/ListingCompose.jsx")
const { DivineCompose } = await import("../src/screens/compose/DivineCompose.jsx")
const { SongPublishScreen } = await import("../src/screens/song/SongPublishScreen.jsx")
const { PodcastEpisodeScreen } = await import("../src/screens/podcasts/PodcastEpisodeScreen.jsx")
const { PodcastShowScreen } = await import("../src/screens/podcasts/PodcastShowScreen.jsx")

/** #/feed, then the form's page, as opened from it. `back()` is the browser's Back or a swipe; `tab(hash)` a tapped tab. */
let entries, at, router
const url = hash => `https://nostrvault.app/${hash}`
function open(hash) {
  entries = [{ hash: "#/feed", state: { nvDepth: 0 } }, { hash, state: { nvDepth: 1 } }]; at = 1
  const go = n => { if (n && entries[at + n]) setTimeout(() => { const was = entries[at].hash; at += n; emit("popstate"); if (entries[at].hash !== was) emit("hashchange") }) }
  globalThis.history = { get state() { return entries[at].state }, back: () => go(-1), forward: () => go(1), go, replaceState: s => { entries[at].state = s }, pushState: s => { entries.splice(++at, Infinity, { hash: entries[at - 1].hash, state: s }) } }
  const link = h => { entries.splice(++at, Infinity, { hash: h, state: null }); setTimeout(() => { emit("popstate"); emit("hashchange") }) }
  globalThis.location = { hostname: "nostrvault.app", get hash() { return entries[at].hash }, set hash(h) { link(h) }, get href() { return url(entries[at].hash) }, set href(u) { link(u.slice(u.indexOf("#"))) } }
  router ??= startNavDepth(globalThis)
  return { back: async () => { history.back(); await settle() }, tab: async h => { link(h); await settle() }, page: () => entries[at].hash }
}
const closing = () => { const e = { asked: false, preventDefault() { e.asked = true } }; emit("beforeunload", e); return e.asked }
const field = (c, name) => c.root.all(n => n.attributes.name === name || n.attributes["aria-label"] === name)[0]
const files = c => c.root.all(n => n.localName === "input" && n.attributes.type === "file")
const pick = async (c, n, file) => { files(c)[n].files = [file]; await c.fire(files(c)[n], "change"); await settle(6) }
const showOf = () => finalizeEvent({ kind: 10154, created_at: 1, content: "", tags: [["title", "Sand Talk"]] }, generateSecretKey())
const taken = async () => ({ show: showOf(), list: null, slot: "taken", listKnown: true })
const free = async () => ({ show: null, list: null, slot: "free", listKnown: true })

const FORMS = [
  ["song", "#/song", ctx => draw(SongPublishScreen, { ctx }), "artist", /Discard this song\?/],
  ["episode", "#/episode", ctx => draw(PodcastEpisodeScreen, { ctx, find: taken }), "description", /Discard this episode\?/],
  ["new show", "#/show", ctx => draw(PodcastShowScreen, { ctx, find: free }), "description", /Discard this show\?/],
  ["show being edited", "#/show", ctx => draw(PodcastShowScreen, { ctx, find: taken }), "description", /Discard your show's changes\?/],
]
for (const [name, hash, form, input, question] of FORMS) {
  test(`${name}: untouched, Back leaves at once`, async () => {
    const b = open(hash), c = await form(account().ctx)
    assert.equal(closing(), false)
    await c.press("‹ Back"); assert.doesNotMatch(c.text(), /Discard/); assert.equal(b.page(), "#/feed"); c.unmount()
  })
  test(`${name}: filled in, both Backs ask; Keep Editing keeps it, Discard empties it`, async () => {
    const b = open(hash), { ctx } = account(), c = await form(ctx)
    await c.type(field(c, input), "words")
    assert.equal(closing(), true, "closing the tab asks too")
    for (const leave of [() => c.press("‹ Back"), b.back]) {
      await leave()
      assert.match(c.text(), question); assert.equal(b.page(), hash)
      await c.press("Keep Editing"); assert.doesNotMatch(c.text(), question); assert.equal(field(c, input).value, "words")
    }
    await b.back(); await c.press("Discard Changes"); assert.equal(b.page(), "#/feed"); c.unmount()
    open(hash)
    const again = await form(ctx); assert.equal(field(again, input).value, ""); again.unmount()
  })
  test(`${name}: a tab opened over it doesn't ask, and it's still there`, async () => {
    const b = open(hash), { ctx } = account(), c = await form(ctx)
    await c.type(field(c, input), "words"); await b.tab("#/messages")
    assert.doesNotMatch(c.text(), question); assert.equal(b.page(), "#/messages"); c.unmount()
    open(hash)
    const again = await form(ctx); assert.equal(field(again, input).value, "words")
    await again.press("‹ Back"); await again.press("Discard Changes"); again.unmount()
  })
}

test("a song whose file is still uploading asks on a tab too: leaving would stop it", async t => {
  mediaServer(t)
  const b = open("#/song"), c = await draw(SongPublishScreen, { ctx: account().ctx })
  await pick(c, 0, new File([new Uint8Array([1, 2])], "a.mp3", { type: "audio/mpeg" }))
  await b.tab("#/messages"); assert.match(c.text(), /Discard this song\?/); assert.equal(b.page(), "#/song")
  await c.press("Discard Changes"); assert.equal(b.page(), "#/messages"); c.unmount()
})

test("selling something: Back asks as Cancel does, and Save Draft leaves with the draft kept", async () => {
  const b = open("#/compose?type=listing"), a = account(), c = await draw(ListingCompose, { ctx: a.ctx })
  await b.back(); assert.equal(b.page(), "#/feed"); c.unmount()
  open("#/compose?type=listing")
  const d = await draw(ListingCompose, { ctx: a.ctx })
  await d.type(field(d, "What are you selling?"), "Bike")
  assert.equal(closing(), false, "the draft has it")
  history.back(); await settle()
  assert.match(d.text(), /Save this listing as a draft\?/); assert.equal(location.hash, "#/compose?type=listing")
  await d.press("Keep Editing"); assert.doesNotMatch(d.text(), /Save this listing/)
  await d.press("Cancel"); await d.press("Save Draft")
  assert.equal(location.hash, "#/feed"); assert.equal(a.drafts().get("listing").title, "Bike"); d.unmount()
})

test("selling something: Back then Discard leaves without the draft", async () => {
  const b = open("#/compose?type=listing"), a = account(), c = await draw(ListingCompose, { ctx: a.ctx })
  await c.type(field(c, "What are you selling?"), "Bike"); await b.back(); await c.press("Discard")
  assert.equal(b.page(), "#/feed"); assert.equal(a.drafts().has("listing"), false); c.unmount()
})

test("selling something: a photo still uploading is asked about everywhere, and the question says so", async t => {
  mediaServer(t)
  const b = open("#/compose?type=listing"), c = await draw(ListingCompose, { ctx: account().ctx })
  await pick(c, 0, picture())
  assert.equal(closing(), true)
  await b.tab("#/messages"); assert.match(c.text(), /A photo still uploading won't be in it\./); assert.equal(b.page(), "#/compose?type=listing")
  c.unmount()
})

test("a diVine: empty closes at once; with a video, Cancel, Back and a tab ask first", async () => {
  const b = open("#/compose?type=divine"), c = await draw(DivineCompose, { ctx: account().ctx })
  await c.press("Cancel"); assert.equal(b.page(), "#/feed"); c.unmount()
  const p = open("#/compose?type=divine"), d = await draw(DivineCompose, { ctx: account().ctx }), make = document.createElement
  document.createElement = name => {
    const n = make(name)
    if (name === "video") (Object.assign(n, { duration: 3, videoWidth: 10, videoHeight: 10 }), setTimeout(() => { n.onloadedmetadata?.(); n.onseeked?.() }))
    if (name === "canvas") Object.assign(n, { getContext: () => ({ drawImage() {} }), toBlob: f => f(new Blob(["p"], { type: "image/jpeg" })) })
    return n
  }
  await pick(d, 0, new File(["v"], "a.mp4", { type: "video/mp4" })); document.createElement = make
  for (const leave of [() => d.press("Cancel"), p.back, () => p.tab("#/messages")]) {
    await leave(); assert.match(d.text(), /Discard this diVine\?/); assert.equal(p.page(), "#/compose?type=divine")
    await d.press("Keep Editing")
  }
  await d.press("Cancel"); await d.press("Discard Changes"); assert.equal(p.page(), "#/feed"); d.unmount()
})

test("a meme: the browser's Back goes captions (asked) > pictures > the note, never past it", async t => {
  const { MemeSheet } = await import("../src/screens/compose/meme/MemeSheet.jsx")
  const real = globalThis.fetch, asked = []
  let yes = false, closed = 0
  t.after(() => { globalThis.fetch = real; delete globalThis.confirm; })
  globalThis.confirm = q => { asked.push(q); return yes }
  globalThis.fetch = async () => ({ ok: true, status: 200, json: async () => ({ success: true, data: { memes: [{ id: "1", name: "Two Buttons", url: "https://i.imgflip.com/1.jpg", width: 600, height: 900, box_count: 2 }] } }) })
  const b = open("#/compose"), c = await draw(MemeSheet, { onAttach() {}, onClose: () => closed++ }); await settle()
  const pick = async () => { await c.fire(c.root.all(n => n.localName === "button" && /Two Buttons/.test(n.textContent))[0], "click"); await settle() }
  await pick(); assert.ok(c.button("Attach"), "in the editor")
  await b.back(); assert.ok(!c.button("Attach"), "back to the pictures"); assert.equal(asked.length, 0); assert.equal(closed, 0)
  await pick(); await c.type(c.first("textarea"), "me")
  await b.back(); await b.back(); assert.equal(asked.length, 2, "asked each time"); assert.equal(c.first("textarea").value, "me")
  yes = true; await b.back(); assert.ok(!c.button("Attach")); assert.equal(closed, 0)
  await b.back(); assert.equal(closed, 1); assert.equal(b.page(), "#/compose")
  c.unmount(); await settle(); assert.equal(at, 1, "no entry left behind")
})

test("the app loads the leave guard itself, ahead of its router: a form's own chunk comes too late", () => {
  const main = readFileSync(new URL("../main.jsx", import.meta.url), "utf8")
  assert.match(main, /^import "\.\/src\/net\/leave-guard\.js"/m)
})
