// Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md, Logen go 2026-12-11): the
// health line's rule, the fix that adds the recommended relays (never replacing), Start over, the Save bar's count, and
// the page's structure (one Save bar, Recommended as a section, Advanced as its own page).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { relaysHealth, HEALTH_WORDS as H, RELAYS_WORDS as W, ADVANCED_WORDS as A, addRecommended, fixProblem, startOver, changeCount, sectionRows, fixCarries } from "../src/screens/settings/relays-draft.js"
import { relayProblem, relayTags } from "../src/net/list-edit.js"
import { RECOMMENDED_RELAYS } from "../src/net/pool.js"

const row = (url, read = true, write = true) => ({ url, read, write })
const ok = { tone: "ok", online: true }, down = { tone: "down", online: false }, probing = { tone: "probing", online: null }
const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
const [PRIMAL, BTC] = RECOMMENDED_RELAYS

test("health: offline first, then no posts relay, no message inbox, none answering, else fine; checking while unknown", () => {
  const saved = [row("wss://a.example")]
  assert.equal(relaysHealth({ online: false, saved: [] }).text, H.offline)
  assert.equal(relaysHealth({ loading: true }).text, H.checking)
  assert.deepEqual(relaysHealth({ saved: [row("wss://a.example", true, false)], savedUrls: [] }), { id: "noPosts", tone: "down", text: H.noPosts, fix: "posts" })
  assert.deepEqual(relaysHealth({ saved, savedUrls: [] }), { id: "noInbox", tone: "down", text: H.noInbox, fix: "messages" })
  assert.equal(relaysHealth({ saved, savedUrls: null, statuses: [ok] }).id, "fine", "nothing said about messages until that list is loaded")
  assert.equal(relaysHealth({ saved, savedUrls: ["wss://a.example"], statuses: [down, probing] }).id, "checking")
  assert.deepEqual(relaysHealth({ saved, savedUrls: ["wss://a.example"], statuses: [down, down] }), { id: "noneAnswering", tone: "down", text: H.noneAnswering, fix: "all", check: true })
  assert.equal(relaysHealth({ saved, savedUrls: ["wss://a.example"], statuses: [down, ok] }).id, "fine", "one relay down is the row's business")
  assert.equal(relaysHealth({ saved, savedUrls: ["wss://a.example"], statuses: [{ tone: "skipped", online: null }, ok] }).id, "fine")
})

test("the fix adds the missing recommended relays to the lists it names, never replacing or duplicating", () => {
  const rows = [row("wss://mine.example", true, false), row("wss://Relay.Primal.net", true, false)]
  const posts = addRecommended(rows, ["wss://mine.example"], "posts")
  assert.deepEqual(posts.rows, [row("wss://mine.example", true, false), row("wss://Relay.Primal.net"), row(BTC, false, true)])
  assert.deepEqual(posts.urls, ["wss://mine.example"])
  assert.deepEqual(posts.added, [PRIMAL, BTC])
  const dm = addRecommended(rows, [PRIMAL], "messages")
  assert.deepEqual(dm.rows, rows)
  assert.deepEqual(dm.urls, [PRIMAL, BTC])
  assert.deepEqual(dm.added, [BTC])
  const all = addRecommended([], [], "all")
  assert.deepEqual(all.rows, [row(PRIMAL), row(BTC)])
  assert.deepEqual(all.urls, [PRIMAL, BTC])
  assert.deepEqual(addRecommended(all.rows, all.urls, "all").added, [], "nothing missing: nothing to add")
  assert.equal(H.confirmTitle(["relay.primal.net", "relay.btcforplebs.com"]), "Add relay.primal.net and relay.btcforplebs.com?")
  assert.equal(H.confirmBody(fixCarries("all")), "They'll carry your posts and messages. You can change this any time.")
})

test("Start over: the recommended relays in all three lists, first; others kept but off", () => {
  const next = startOver([row("wss://mine.example"), row("wss://Relay.Primal.net", true, false)])
  assert.deepEqual(next.rows, [row("wss://Relay.Primal.net"), row(BTC), row("wss://mine.example", false, false)])
  assert.deepEqual(next.urls, RECOMMENDED_RELAYS)
})

test("the Save bar counts one change per relay moved, and a removed row stays in its list until Save", () => {
  const saved = [row("wss://a.example"), row("wss://b.example")]
  assert.equal(changeCount(saved, saved, ["wss://a.example"], ["wss://a.example"]), 0)
  assert.equal(changeCount([row("wss://a.example", true, false), row("wss://b.example"), row("wss://c.example")], saved, ["wss://b.example"], ["wss://a.example"]), 4)
  assert.deepEqual(sectionRows([row("wss://a.example", true, false), row("wss://b.example")], saved, "write"),
    [{ url: "wss://b.example", removed: false }, { url: "wss://a.example", removed: true }])
})

test("one Save bar after one confirm; nothing else publishes but the fix; Recommended is a section; Advanced is a page", () => {
  const page = src("screens/RelaysPage.jsx")
  assert.equal((page.match(/publishList\(/g) ?? []).length, 1, "the page publishes the 10002 in one place")
  assert.match(page, /setAsking\(\{ publish: true, firstList: !checked && firstList \}\)/, "Save asks first")
  // One confirm either way: "Publish your relays?", or for a list found nowhere "No relay list found anywhere" (12-16).
  assert.match(page, /<RelaysPublishDialog[^>]*onConfirm=\{\(\) => publish\(rows, inbox\.urls, \{ confirmedNoList: !!asking\.firstList \}\)\}/)
  assert.match(page, /<RelaysFixDialog[\s\S]*publish\(asking\.rows, asking\.urls\)/)
  assert.doesNotMatch(page, /role="tablist"|nv-relays-advanced|ADVANCED_KEY/, "no tabs, no Advanced toggle")
  assert.match(page, /<RelaysRecommended /)
  assert.match(page, /openUrl === "advanced"/)
  const words = src("screens/settings/relays-draft.js")
  assert.doesNotMatch(words, /"[^"\n]*\b(10002|10050|10006|NIP-\d+)\b[^"\n]*"/, "no kind numbers in the words")
})

test("Tron #3508 2: a list that couldn't be checked asks to check again, never calls an empty copy broken", () => {
  assert.deepEqual(relaysHealth({ unchecked: true, saved: [], savedUrls: null }), { id: "unchecked", tone: "slow", text: H.unchecked, check: true })
  assert.equal(relaysHealth({ unchecked: true, saved: [] }).fix, undefined, "no fix button on an unknown list")
  const page = src("screens/RelaysPage.jsx")
  assert.match(page, /savedUrls: inboxKnown && inbox\.loaded\.checked \? inbox\.saved : null/, "an unchecked DM inbox says nothing about messages")
  // The empty list's fix waits for a checked list, or one found nowhere, which leads to that confirm (12-16).
  assert.match(page, /fixLocked=\{locked \|\| !canSave\}/, "the empty list's fix waits for a known list too")
  assert.match(page, /const canSave = checked \|\| firstList/)
})

test("Tron #3508 3: the fix keeps the Save bar's rules for the whole draft", () => {
  const needsOne = "keep one"
  const writeOnly = addRecommended([row("wss://a.example", false, true)], ["wss://a.example"], "messages")
  assert.equal(fixProblem(writeOnly, { relayProblem, needsOne }), relayProblem(writeOnly.rows), "a draft with no read relay can't go out with the fix")
  assert.equal(fixProblem(addRecommended([row("wss://a.example")], [], "messages"), { relayProblem, needsOne }), "")
  assert.equal(fixProblem({ rows: [row("wss://a.example")], urls: [] }, { relayProblem, needsOne }), needsOne)
})

test("Tron #3508 1 and 4: each list's Save is reported on its own; Start over says Save removes the others", () => {
  const page = src("screens/RelaysPage.jsx")
  assert.match(page, /failed\.push\(W\.notSaved\(W\.relayList/)
  assert.match(page, /failed\.push\(W\.notSaved\(W\.dmInbox/)
  assert.doesNotMatch(page.slice(page.indexOf("const publish = async")), /^\s*throw e$/m, "a failed relay list doesn't hide or stop the DM inbox's result")
  assert.equal(W.notSaved(W.dmInbox, "x"), "DM inbox not saved: x")
  const next = startOver([row("wss://mine.example")])
  assert.deepEqual(relayTags(next.rows).map(t => t[1]), RECOMMENDED_RELAYS, "Save drops the turned-off relay")
  assert.match(A.startOverConfirm, /Saving removes them from your list\./)
})
