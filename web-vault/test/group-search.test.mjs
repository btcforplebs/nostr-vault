// Group chats in the Messages search (search audit 2026-12-25, finding 3): joined groups by name and by the messages
// already in the browser. Made-up groups; nothing here opens a socket.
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
import { searchGroups } from "../src/net/group-search.js"
import { groupFold } from "../src/net/group-web-fold.js"
import { groupKey, groupRef } from "../src/net/group-ref.js"

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const pk = c => c.repeat(64), ME = pk("a"), FRIEND = pk("b"), STRANGER = pk("c"), BLOCKED = pk("d")
const ref = id => groupRef("wss://groups.example.com", id).ref
const msg = (id, from, at, text) => ({ id, from, at, text, tags: [], mine: from === ME })
const state = (name, messages = []) => ({ info: name ? { name } : null, messages })
const garden = ref("g1"), books = ref("g2"), bare = ref("chess-club"), asked = ref("g4")
const g = {
  me: ME, entries: [{ ref: garden }, { ref: books, name: "Old saved name" }, { ref: bare }],
  requests: [{ ref: asked, name: "Garden waiting list" }],
  groups: new Map([
    [groupKey(garden), state("Garden Crew", [msg("1", FRIEND, 1, "Tomatoes are in"), msg("2", ME, 2, "more TOMATOES tonight"), msg("3", FRIEND, 3, "see you there")])],
    [groupKey(books), state("Café Books", [msg("4", STRANGER, 4, "cheap watches here"), msg("5", BLOCKED, 5, "rude pelican"), msg("6", FRIEND, 6, "chapter two")])],
    [groupKey(asked), state("Garden waiting list")],
  ]),
}
const blocked = new Set([BLOCKED])
const fold = (over = {}) => m => groupFold(m, { me: ME, follows: [FRIEND], trusted: new Set([FRIEND]), blocked, blocksLoaded: true, ...over })
const find = (q, opts = {}) => searchGroups(opts.g ?? g, q, { me: opts.me ?? ME, foldOf: opts.foldOf ?? fold() })?.map(r => [r.entry.ref.id, r.hit?.id ?? null])

test("nothing typed is no search", () => {
  assert.equal(find(""), undefined)
  assert.equal(find("   "), undefined)
})

test("a joined group is found by its name: case and accents folded, a saved name or the id when that's all there is", () => {
  assert.deepEqual(find("garden"), [["g1", null]], "a group you only asked to join is not one of yours yet")
  assert.deepEqual(find("cafe"), [["g2", null]])
  assert.deepEqual(find("CHESS"), [["chess-club", null]])
  assert.deepEqual(find("nothing like it"), [])
})

test("message text matches in any message held, and the newest match is the one shown", () => {
  assert.deepEqual(find("tomatoes"), [["g1", "2"]])
  assert.deepEqual(find("tomatoes are"), [["g1", "1"]])
  assert.deepEqual(find("chapter"), [["g2", "6"]])
})

test("a message folded behind Reveal is never found: outside your web, blocked, or blocks still loading", () => {
  assert.deepEqual(find("watches"), [])
  assert.deepEqual(find("pelican"), [])
  assert.deepEqual(find("chapter", { foldOf: fold({ blocksLoaded: false }) }), [])
})

test("only the account on screen: another account's groups never match", () => {
  assert.deepEqual(find("garden", { me: FRIEND }), [])
  assert.deepEqual(find("garden", { g: { ...g, me: "" }, me: "" }), [])
})

test("a found row shows the matching message and opens its group", async () => {
  const { groupHash } = await import("../src/components/GroupsSection.jsx")
  const row = src("components/GroupsSection.jsx")
  assert.match(row, /line = hit \? lineOf\(hit\) : rowLine\(g, e, foldOf\)/)
  assert.match(row, /href=\{groupHash\(e\.ref\)\}/)
  assert.equal(groupHash(garden), `#/group/${encodeURIComponent(groupKey(garden))}`)
})

test("the typed words stay on the page: no relay, fetch or history read in the search, on either tab", () => {
  for (const f of ["net/group-search.js", "components/GroupsFound.jsx"]) assert.doesNotMatch(src(f), /\bpool\b|fetch\(|querySync|subscribe|readGroupChat|previewGroup|useLiveGroups/, f)
  const ms = src("screens/MessagesScreen.jsx")
  assert.match(ms, /const groupsFound = searching && !showRequests \? searchGroups\(g, query, \{ me, foldOf \}\) : null/, "both tabs, not Requests")
  assert.match(ms, /const canSearch = groupsTab \? g\.me === me && g\.entries\.length > 0 : all\.length > 0/)
})
