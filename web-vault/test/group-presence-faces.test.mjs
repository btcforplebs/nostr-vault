// The group chat's presence strip ("In voice", "Active recently") draws a person's own picture only by the voice room's
// rule (voiceFaceShown); anyone outside your web, or blocked, gets the group's picture (Logen c6cc3969; Apple #3307).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"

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

const { stripFaces } = await import("../src/components/GroupVoiceBar.jsx")
const p = c => c.repeat(64)
const me = p("a"), friend = p("b"), wot = p("c"), stranger = p("d"), blockedFriend = p("e")

test("strip faces: you and your web show their picture; strangers and blocked people get the group's", () => {
  const trust = { me, follows: [friend, blockedFriend], trusted: new Set([friend, wot, blockedFriend]), blocked: new Set([blockedFriend]), blocksLoaded: true }
  const faces = stripFaces([me, friend, wot, stranger], trust)
  assert.deepEqual(faces.map(f => [f.pubkey, f.face]), [[me, true], [friend, true], [wot, true], [stranger, false]])
  assert.equal(stripFaces([blockedFriend], trust)[0].face, false, "blocked, even if followed")
})

test("strip faces: before the block list loads, or with no trust, only the group's picture", () => {
  assert.equal(stripFaces([p("b")], { me, follows: [p("b")], trusted: new Set([p("b")]), blocked: new Set(), blocksLoaded: false })[0].face, false)
  assert.deepEqual(stripFaces([friend, stranger]).map(f => f.face), [false, false])
})

test("strip faces: at most four", () => {
  assert.equal(stripFaces([p("1"), p("2"), p("3"), p("4"), p("5")], { me }).length, 4)
})

test("the group chat hands the strip the room's trust inputs, not a follows-only load", () => {
  const src = readFileSync(new URL("../src/screens/GroupChatScreen.jsx", import.meta.url), "utf8")
  const strip = src.slice(src.indexOf("<GroupPresenceStrip"), src.indexOf("/>", src.indexOf("<GroupPresenceStrip")))
  assert.match(strip, /trust=\{\{ me: ctx\.session\.pubkey, follows: ctx\.account\?\.follows \?\? \[\], trusted, blocked, blocksLoaded \}\}/)
  assert.doesNotMatch(strip, /load=/)
})
