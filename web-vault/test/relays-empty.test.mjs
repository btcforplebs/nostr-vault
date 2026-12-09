// The Relays feed's empty states match Apple RelaysFeedView / Android RelaysFeed: title, line, Choose relays (+ Retry).
import { test } from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { relaysEmptyText, openRelayPicker, RELAYS_PICK_EVENT } from "../src/net/relays-empty.js"

const src = p => readFileSync(new URL(`../src/${p}`, import.meta.url), "utf8")

test("wording: nothing picked, and picked but empty (web of trust or everyone)", () => {
  assert.equal(relaysEmptyText({ picked: false }).title, "Pick relays to read")
  assert.equal(relaysEmptyText({ picked: true }).title, "No posts from these relays yet")
  assert.match(relaysEmptyText({ picked: true }).line, /web of trust/)
  assert.equal(relaysEmptyText({ picked: true, everyone: true }).line, "Nothing came back from them.")
})

test("Choose relays fires the event RelaysBar listens for", () => {
  let got = 0
  const win = new EventTarget(); win.addEventListener(RELAYS_PICK_EVENT, () => got++)
  openRelayPicker(win)
  assert.equal(got, 1)
  assert.match(src("components/RelaysBar.jsx"), /addEventListener\(RELAYS_PICK_EVENT/)
})

test("FeedScreen draws both states with Retry only once relays are picked", () => {
  const f = src("screens/FeedScreen.jsx")
  assert.match(f, /<RelaysEmpty picked=\{false\} \/>/)
  assert.match(f, /<RelaysEmpty picked everyone=\{!!choice\.everyone\} onRetry=/)
})
