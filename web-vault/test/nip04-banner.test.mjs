// The NIP-04 banner's ✕ (net/nip04-banner.js): shown until closed, then hidden on this device for every conversation.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { dismissNip04Banner, nip04BannerDismissed } from "../src/net/nip04-banner.js"

const store = () => { const m = new Map(); return { m, getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, String(v)), removeItem: k => m.delete(k) } }

test("shown until closed, then remembered in this browser's storage", () => {
  const s = store()
  assert.equal(nip04BannerDismissed(s), false)
  dismissNip04Banner(s)
  assert.equal(nip04BannerDismissed(s), true)
  assert.deepEqual([...s.m.keys()], ["nv-nip04-banner-dismissed"], "one local key, nothing else")
})

test("storage that throws (private mode) leaves the banner shown", () => {
  const bad = { getItem() { throw new Error("no") }, setItem() { throw new Error("no") } }
  assert.doesNotThrow(() => dismissNip04Banner(bad))
  assert.equal(nip04BannerDismissed(bad), false)
})

test("the conversation's banner has an ✕ labelled Dismiss that uses the setting", () => {
  const src = readFileSync(new URL("../src/screens/ConversationScreen.jsx", import.meta.url), "utf8")
  assert.match(src, /hasLegacy\(rows\) && !legacyClosed/)
  assert.match(src, /aria-label="Dismiss"[^>]*onClick=\{closeLegacy\}/)
})
