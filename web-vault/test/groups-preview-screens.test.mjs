// A group's page (screens/groups/GroupPage.jsx): what it shows someone in the group and someone who isn't, which buttons
// it offers, its address, and the invite code riding on it. Pure parts only (net/group-page.js); the engine's half, whose
// chat is read and when, is in groups-preview-engine.test.mjs.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { groupInfo, groupKey, groupRef } from "../src/net/group-ref.js"
import { deskRedirect, parseHash, phoneRedirect } from "../src/desktop/routes.js"
import { FOLDS } from "../src/net/group-web-fold.js"
import {
  followsLine, groupAboutHash, heldLabel, isLocked, joinActions, messageParts, newCount, pageActivity, pageLinks, pageMedia, pagePeople, placeOfKey, readsChat, shortLink,
} from "../src/net/group-page.js"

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
const { pageFacts } = await import("../src/screens/groups/GroupPageHeader.jsx")
const { lightboxItems } = await import("../src/screens/groups/GroupPageMedia.jsx")
const { inviteCodeOf } = await import("../src/screens/GroupChatScreen.jsx")

const ref = groupRef("wss://groups.example.com", "club").ref
const pk = n => String(n).repeat(64).slice(0, 64)
const msg = (id, text, more = {}) => ({ id, from: pk(1), text, tags: [], at: 10, mine: false, ...more })

test("its address: the group's own with /about, on a phone and beside Messages, both ways; the chat's stays as it was", () => {
  const hash = groupAboutHash(ref)
  const desk = deskRedirect(hash, "#/feed")
  assert.deepEqual(placeOfKey(parseHash(desk).params.get("group")), { ref, about: true })
  assert.equal(phoneRedirect(desk), hash)
  assert.deepEqual(placeOfKey(groupKey(ref)), { ref, about: false })
  assert.equal(placeOfKey("nonsense"), null)
})

test("the small line: Open or Invite only (never Closed), Private, and the members or that they're hidden", () => {
  const says = st => pageFacts(st).map(f => f.text)
  assert.deepEqual(says({ metadataLoaded: true, info: { isClosed: false }, members: [{}, {}] }), ["Open", "2 members"])
  assert.deepEqual(says({ metadataLoaded: true, info: { isClosed: true, isPrivate: true }, members: null }), ["Invite only", "Private", "Members hidden"])
  assert.deepEqual(says({ metadataLoaded: false, info: null, members: null }), [])
})

test("banner: an https link from the 39000, nothing else", () => {
  const of = banner => groupInfo({ kind: 39000, tags: [["d", "club"], ["banner", banner]] }, ref).banner
  assert.equal(of("https://x.example/b.jpg"), "https://x.example/b.jpg")
  assert.equal(of("http://x.example/b.jpg"), "")
  assert.equal(of("javascript:alert(1)"), "")
})

test("a private group you're not in is locked and its chat isn't read; no details yet reads nothing either", () => {
  assert.ok(isLocked(false, { isPrivate: true })); assert.ok(!isLocked(true, { isPrivate: true }))
  assert.ok(readsChat(false, { isPrivate: false }))
  for (const [inGroup, info] of [[false, { isPrivate: true }], [false, null], [true, { isPrivate: false }]]) assert.ok(!readsChat(inGroup, info))
})

test("buttons: open = Join; invite only or hidden = code + request; waiting = cancel only; read-only = none", () => {
  assert.deepEqual(joinActions({ info: { isClosed: false } }), { join: true })
  assert.deepEqual(joinActions({ info: { isClosed: true } }), { code: true, request: true })
  assert.deepEqual(joinActions({ info: null }), { code: true, request: true })
  assert.deepEqual(joinActions({ info: null, loading: true }), { loading: true })
  assert.deepEqual(joinActions({ info: { isClosed: true }, requested: true }), { waiting: true })
  assert.deepEqual(joinActions({ info: { isClosed: false }, canSign: false }), { readOnly: true })
})

test("a message's photos, videos and links: imeta names a bare blob; an unnamed blob, a .fips and a group link are left out", () => {
  const blob = `https://b.example/${"a".repeat(64)}`
  const m = msg("a", `see https://www.site.example/page/, https://x.example/p.jpg ${blob} http://site.abc.fips/x https://nostrvault.app/g/g.example.com%27x`, { tags: [["imeta", `url ${blob}`, "m video/mp4"]] })
  assert.deepEqual(messageParts(m), { media: [{ url: "https://x.example/p.jpg", type: "image" }, { url: blob, type: "video" }], links: ["https://www.site.example/page/"] })
  assert.deepEqual(messageParts(msg("b", blob)), { media: [], links: [] })
  assert.equal(shortLink("https://www.site.example/page/"), "site.example/page")
})

test("activity: the newest that show, newer ones from outside your web behind one Reveal, blocked ones nowhere", () => {
  const folds = { a: FOLDS.shown, b: FOLDS.shown, c: FOLDS.blocked, d: FOLDS.outside, e: FOLDS.shown, f: FOLDS.shown, g: FOLDS.outside }
  const all = Object.keys(folds).map(id => msg(id, id))
  const { rows, held } = pageActivity(all, m => folds[m.id])
  assert.deepEqual([rows.map(m => m.id), held.map(m => m.id)], [["f", "e", "b"], ["g", "d"]])
  assert.equal(heldLabel(held), "2 messages from outside your web")
  assert.equal(heldLabel([msg("x", "hi https://x.example/p.jpg")]), "Photo and message from outside your web")
})

test("photos and links: newest first, each once, and full screen never takes along one that waits for a tap", () => {
  const all = [msg("a", "https://x.example/1.jpg https://s.example/a"), msg("b", "https://x.example/2.jpg", { from: pk(2) }), msg("c", "https://x.example/1.jpg https://s.example/a https://s.example/b")]
  const media = pageMedia(all)
  assert.deepEqual(media.map(x => x.url.at(-5)), ["1", "2"])
  assert.deepEqual(pageLinks(all).map(l => [l.url, l.m.id]), [["https://s.example/a", "c"], ["https://s.example/b", "c"]])
  const mine = m => m.from === pk(1)
  assert.deepEqual([lightboxItems(media, 0, mine).items.length, lightboxItems(media, 1, mine).start, lightboxItems(media, 1, mine).items.length], [1, 1, 2])
})

test("people: admins, then who you follow in your list's order, then the rest, each once; new messages since you looked", () => {
  const st = { admins: [{ pubkey: pk(1), roles: ["king"] }], members: [1, 2, 3, 4].map(n => ({ pubkey: pk(n), roles: [] })) }
  const p = pagePeople(st, [pk(4), pk(2), pk(9), pk(1)])
  assert.deepEqual([p.admins, p.follows, p.others].map(l => l.map(m => m.pubkey[0]).join("")), ["1", "42", "3"])
  assert.equal(p.count, 4)
  assert.equal(followsLine(["Ann"], 1), "Ann, who you follow, is in it")
  assert.equal(followsLine(["Ann", "Bo"], 2), "Ann and Bo, who you follow, are in it")
  assert.equal(followsLine(["Ann", "Bo"], 5), "Ann, Bo and 3 more you follow are in it")
  const ms = [msg("a", "", { at: 5 }), msg("b", "", { at: 9 }), msg("c", "", { at: 9, mine: true })]
  assert.deepEqual([newCount(ms, 5), newCount(ms, undefined)], [1, 0])
})

test("the invite code comes from the address, on a phone and beside Messages", () => {
  assert.equal(inviteCodeOf("#/group/wss%3A%2F%2Fg.example.com'club?code=k3y"), "k3y")
  assert.equal(inviteCodeOf("#/messages?group=wss%3A%2F%2Fg.example.com'club&code=k3y"), "k3y")
  assert.equal(inviteCodeOf("#/group/x"), "")
})

test("‹ Back on a wide window closes a group too, and takes its invite code with it", () => {
  const src = readFileSync(new URL("../src/desktop/DesktopShell.jsx", import.meta.url), "utf8")
  assert.match(src, /const closeDetail = [^}]*"group", "code"\]/)
})
