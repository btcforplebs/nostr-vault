// The WoT page's search is the full global search (Logen 12-02, Tod's task 1): src/screens/WotSearch.jsx mounts the
// Search screen's session (screens/useSearch.js) and results (screens/SearchResults.jsx), with your web's own names
// mixed in (net/wot-local-matches.js). Picking a person still turns the globe to them.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { localMatches, LOCAL_MAX } from "../src/net/wot-local-matches.js"

const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const pk = n => n.toString(16).padStart(64, "0")
const names = new Map([[pk(1), { name: "Alice" }], [pk(2), { name: "Bob" }], [pk(3), { name: "alicia keys" }], [pk(4), {}]])
const profileOf = p => names.get(p)

test("your web's names match as you type; too short, a pasted key or a note ID finds none here", () => {
  const web = [pk(1), pk(2), pk(3), pk(4)]
  assert.deepEqual(localMatches(web, "ali", profileOf), [pk(1), pk(3)])
  assert.deepEqual(localMatches(web, "bob", profileOf), [pk(2)])
  assert.deepEqual(localMatches(web, "a", profileOf), [], "one letter waits, as the relays do (MIN_QUERY)")
  assert.deepEqual(localMatches(web, pk(1), profileOf), [], "a pasted key is the direct path, not a name search")
  assert.deepEqual(localMatches(web, "zed", profileOf), [])
})

test("the names on hand are capped, so a 150k web can't flood the list", () => {
  const many = Array.from({ length: LOCAL_MAX + 10 }, (_, i) => pk(100 + i))
  assert.equal(localMatches(many, "al", () => ({ name: "Al" })).length, LOCAL_MAX)
})

test("the WoT search is Search's session and results; a person picked turns the globe", () => {
  const wot = src("screens/WotSearch.jsx")
  assert.match(wot, /useSearch\(ctx, \{ localFor, othersNotes: true \}\)/)
  assert.match(wot, /<SearchResults \{\.\.\.search\} caption=\{caption\} tab=\{tab\} setTab=\{setTab\} onProfile=\{onPick\} \/>/, "Users rows pick")
  assert.match(wot, /go\(onPick\)/, "a pasted npub + Return picks that person too")
  assert.match(wot, /<SearchTabs /, "result tabs and the Who/When filter")
  const screen = src("screens/WotScreen.jsx")
  assert.match(screen, /<WotSearch ctx=\{ctx\}[^\n]*onPick=\{pk => \{ setSearchOpen\(false\); if \(root !== me\) goTo\(me\); setPicked\(pk\); setCentre\(pk\) \}\}/)
})

test("before anything is typed: Recent and Trending only (For you and Active are dropped)", () => {
  const wot = src("screens/WotSearch.jsx")
  const start = wot.slice(wot.indexOf("export function WotSearchStart"))
  assert.match(start, /Recent/)
  assert.match(start, /Trending/)
  assert.doesNotMatch(wot.slice(wot.indexOf("import ")), /For you|ForYou|activePosters|Active in your feed|useSearchStart|LiveNow/)
})

test("the names on hand show before any source answers, and blocked people are dropped from both", () => {
  const use = src("screens/useSearch.js")
  assert.match(use, /const got = found \?\? \(local\.length \? \{ people: \[\], notes: \[\] \} : null\)/)
  assert.match(use, /visiblePeople\(uniq\(\[\.\.\.got\.people, \.\.\.local\]\), blocked\)/)
})
