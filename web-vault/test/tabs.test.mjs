// tabOf(route, otherProfile) picks the tab the bar lights: the phone's five tabs, with every other screen under
// the tab whose floating button opens it. Logen 12-02: Messages took Search's place; someone else's profile lights WoT.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { tabOf } from "../src/components/tabs.js"

const TABS = ["feed", "messages", "profile", "wot", "vault"]

test("the five tabs light themselves", () => {
  for (const t of TABS) assert.equal(tabOf(t), t)
})

test("a conversation sits under Messages; Notifications and the Vault Dashboard under Vault", () => {
  assert.equal(tabOf("dm"), "messages")
  for (const r of ["notifications", "relay", "bookmarks", "emoji"]) assert.equal(tabOf(r), "vault")
})

test("Settings, Accounts and the Wallet sit under Profile", () => {
  for (const r of ["settings", "accounts", "wallet"]) assert.equal(tabOf(r), "profile")
})

test("someone else's profile sits under WoT", () => assert.equal(tabOf("profile", true), "wot"))

test("a thread or Compose lights no tab", () => {
  for (const r of ["thread", "compose"]) assert.ok(!TABS.includes(tabOf(r)))
})

test("the bar draws Messages where Search was, and no Search tab is left", () => {
  const bar = readFileSync(new URL("../src/components/TabBar.jsx", import.meta.url), "utf8")
  const ids = [...bar.match(/const TABS = (\[.*\])/)[1].matchAll(/\["([a-z]+)", /g)].map(m => m[1])
  assert.deepEqual(ids, TABS)
  assert.doesNotMatch(bar, /"search"/)
  assert.match(bar, /id === "messages" \? unread > 0/, "the unread dot moved onto Messages")
})
