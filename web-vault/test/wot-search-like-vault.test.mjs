// WoT search opens and looks as the Vault's search does (Logen 12-03, Tod 3930d24f): one shared bar
// (components/SearchBar.jsx, the iPhone VaultSearchBar's circle-to-bar opening) on the Vault search's window; only the
// results stay global. And WoT Notes leave out notes by any account signed in here (Tod 1c0b4799): they live in the
// Vault's search now (net/own-notes.js). Profiles under Users stay.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { withoutOwnNotes } from "../src/net/own-notes.js"
import { shapeResults, NO_FILTER } from "../src/net/search.js"

const src = f => readFileSync(new URL(`../${f}`, import.meta.url), "utf8")
const pk = n => n.toString(16).padStart(64, "0")
const note = (id, author, content = "bitcoin is here") => ({ id: pk(id), pubkey: author, kind: 1, created_at: 1_800_000_000 + id, content, tags: [], sig: "" })
const ME = pk(1), MY_OTHER = pk(2), FRIEND = pk(3), STRANGER = pk(4)

test("notes by any account signed in here are dropped; everyone else's stay, in order", () => {
  const notes = [note(10, ME), note(11, FRIEND), note(12, MY_OTHER), note(13, STRANGER)]
  assert.deepEqual(withoutOwnNotes(notes, new Set([ME, MY_OTHER])).map(n => n.pubkey), [FRIEND, STRANGER])
  assert.deepEqual(withoutOwnNotes(notes, [ME]).map(n => n.pubkey), [FRIEND, MY_OTHER, STRANGER], "an array works too")
  assert.equal(withoutOwnNotes(notes, new Set()), notes, "no accounts: nothing dropped")
})

test("through Search's shaping: Notes lose your accounts' notes, Users keep your profiles", () => {
  const notes = [note(10, ME), note(11, FRIEND), note(12, MY_OTHER)]
  const own = new Set([ME, MY_OTHER])
  const opts = { me: ME, follows: [FRIEND, MY_OTHER], wot: null, filter: NO_FILTER, fold: false, profileOf: () => null, own }
  const shown = shapeResults({ people: [ME, MY_OTHER, FRIEND], notes: withoutOwnNotes(notes, own) }, "bitcoin", opts)
  assert.deepEqual(shown.notes.map(n => n.pubkey), [FRIEND])
  assert.ok(shown.people.includes(MY_OTHER) && shown.people.includes(ME), "your accounts still show under Users")
})

test("the WoT page asks for others' notes only; the Search screen and Reader don't", () => {
  assert.match(src("src/screens/WotSearch.jsx"), /useSearch\(ctx, \{ localFor, othersNotes: true \}\)/)
  assert.match(src("src/screens/useSearch.js"), /notes: visibleNotes\(othersNotes \? withoutOwnNotes\(got\.notes, \[\.\.\.own, ctx\.session\.pubkey\]\) : got\.notes, blocked\)/)
  for (const f of ["src/screens/SearchScreen.jsx", "src/napplet/ReaderSearchSource.jsx"]) {
    let s = ""; try { s = src(f) } catch { continue }
    assert.doesNotMatch(s, /othersNotes/, f)
  }
})

test("Vault and WoT draw the same bar; the WoT window is the Vault search's", () => {
  const vault = src("src/screens/VaultSearch.jsx"), wot = src("src/screens/WotSearch.jsx")
  assert.match(vault, /import \{ SearchBar \} from "\.\.\/components\/SearchBar\.jsx"/)
  assert.match(wot, /import \{ SearchBar \} from "\.\.\/components\/SearchBar\.jsx"/)
  assert.match(vault, /<SearchBar /); assert.match(wot, /<SearchBar /)
  assert.doesNotMatch(vault + wot, /<input /, "neither draws a field of its own")
  assert.match(wot, /<div class="vault-search wot-search-window">/)
  assert.doesNotMatch(src("src/napplet/WotPane.jsx"), /wot-pane-find/, "the desktop pane uses the same window, not the old corner panel")
})

test("the bar opens out of the circle and folds back before closing", () => {
  const bar = src("src/components/SearchBar.jsx"), css = src("src/styles/search-bar.css")
  assert.match(css, /\.search-bar \{[^}]*clip-path: inset\(0 0 0 calc\(100% - var\(--bar-h\)\)/, "starts as the circle on the right")
  assert.match(css, /\.search-bar\.open \{ clip-path: inset\(0 0 0 0 /, "opens to the whole capsule")
  assert.match(css, /transition: clip-path \.38s/, "Motion.expand's 0.38 s")
  assert.match(bar, /requestAnimationFrame\(\(\) => \{ r2 = requestAnimationFrame\(\(\) => setOpen\(true\)\) \}\)/, "drawn closed first")
  assert.match(bar, /setOpen\(false\)\s*\n\s*folding\.current = setTimeout\(onClose, FOLD_MS\)/, "folds, then closes")
  // The desktop Vault (the Reader napplet) draws the same bar with the same rules.
  const reader = src("napplets/reader/index.html")
  assert.match(reader, /\.search-bar \{[^}]*clip-path: inset\(0 0 0 calc\(100% - var\(--bar-h\)\)[^}]*transition: clip-path \.38s/)
  assert.match(reader, /vform\?\.classList\.remove\("open"\); vfold = setTimeout\(/)
})
