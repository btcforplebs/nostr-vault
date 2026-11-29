// Settings › Relays W2-W5 (Tidy's relays review, 2026-11-28): one relay however it is spelled, no probe socket to a
// relay on Never Connect, unsaved DM and Never Connect edits kept across the Recommended tab, and Never Connect
// refusing addresses the app never blocks. Throwaway keys and fake sockets: nothing goes out.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, finalizeEvent } from "nostr-tools/pure"
import { pool } from "../src/net/pool.js"
import { relayUrl, relayEntries, addRelay, relayTags, urlEntries, addUrl, sameRelay, neverConnectProblem } from "../src/net/list-edit.js"
import { probeRelay, probeLine, NEVER_CONNECT, GONE } from "../src/net/relay-probe.js"
import { blocklist } from "../src/net/never-connect.js"
import { starterList } from "../src/net/new-account.js"

const SK = generateSecretKey()
const list = (tags, kind = 10002) => finalizeEvent({ kind, content: "", tags, created_at: 100 }, SK)
const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")

test("W2: a relay already on the list in another spelling (capitals, :443, trailing slash) isn't added again", () => {
  const ev = list([["r", "wss://Relay.Example.com"], ["r", "wss://other.example:443", "read"], ["r", "wss://slash.example/"]])
  let rows = relayEntries(ev)
  for (const typed of ["relay.example.com", "other.example", "wss://SLASH.example"]) rows = addRelay(rows, relayUrl(typed))
  assert.deepEqual(rows.map(r => r.url), ["wss://Relay.Example.com", "wss://other.example:443", "wss://slash.example"], "kept as the list spells them")
  assert.equal(rows[1].write, true, "adding it again turns both jobs on, as for an exact match")
  assert.equal(relayTags(rows, ev).length, 3)
  // A list that already holds two spellings of one relay shows one row with both marks.
  assert.deepEqual(relayEntries(list([["r", "wss://a.example", "read"], ["r", "wss://A.example:443/", "write"]])), [{ url: "wss://a.example", read: true, write: true }])
  // Different relays stay different: another port, path or scheme.
  assert.equal(sameRelay("wss://a.example", "wss://a.example:8443"), false)
  assert.equal(sameRelay("wss://a.example", "wss://a.example/inbox"), false)
  assert.equal(sameRelay("wss://a.example", "ws://a.example"), false)
})

test("W2: the DM inbox, Never Connect and the new-account starter list compare the same way", () => {
  const dm = urlEntries(list([["relay", "wss://Inbox.Example.com"], ["relay", "wss://inbox.example.com:443/"]], 10050))
  assert.deepEqual(dm, ["wss://Inbox.Example.com"])
  assert.deepEqual(addUrl(dm, relayUrl("inbox.example.com")), ["wss://Inbox.Example.com"])
  assert.deepEqual(addUrl(dm, "wss://other.example"), ["wss://Inbox.Example.com", "wss://other.example"])
  assert.deepEqual(starterList(["wss://relay.damus.io", "wss://Relay.Damus.io", "wss://relay.damus.io:443/", "wss://nos.lol"]), ["wss://relay.damus.io", "wss://nos.lol"])
  // RelaysPage's Recommended Add uses the same rule.
  assert.match(src("screens/RelaysPage.jsx"), /rows\.some\(r => sameRelay\(r\.url, url\)\)/)
})

test("W3: a relay on Never Connect, or a gone host, is never dialed by the probe; others still are", async () => {
  const opened = []
  class FakeWS { constructor(url) { opened.push(url); queueMicrotask(() => this.onmessage?.({})) } send() {} close() {} }
  const opts = { WS: FakeWS, timeoutMs: 50, retryMs: 0, sleep: async () => {} }
  pool.setNeverConnect(["wss://blocked.example.com"])
  try {
    const blocked = await probeRelay("wss://blocked.example.com/", opts)
    assert.deepEqual(blocked, { why: NEVER_CONNECT, skipped: true })
    assert.deepEqual(probeLine(blocked), { text: NEVER_CONNECT, tone: "skipped" })
    assert.deepEqual(await probeRelay("wss://nos.lol", opts), { why: GONE, skipped: true })
    assert.deepEqual(opened, [])
    assert.ok((await probeRelay("wss://fine.example.com", opts)).ms >= 0)
    assert.deepEqual(opened, ["wss://fine.example.com"])
  } finally { pool.setNeverConnect([]) }
})

test("W4: Your Relays stays mounted (hidden) behind Recommended, so its lists' unsaved edits survive the switch", () => {
  const page = src("screens/RelaysPage.jsx")
  assert.match(page, /<div class="relays-yours" hidden=\{tab !== "relays"\}>/)
  assert.doesNotMatch(page, /tab === "recommended" \? </, "no either/or that unmounts Your Relays")
  const yours = page.slice(page.indexOf('<div class="relays-yours"'))
  for (const kind of ["10050", "10006"]) assert.ok(yours.indexOf(`kind={${kind}}`) > 0 && yours.indexOf(`kind={${kind}}`) < yours.indexOf("</div>\n    </>"), `${kind} inside the kept block`)
})

test("W5: Never Connect takes only what the app really blocks, and says why it refuses the rest", () => {
  for (const typed of ["ws://spam.example.com", "192.168.1.50", "wss://spamrelay", "spam.onion", "box.local"]) {
    const url = relayUrl(typed)
    assert.ok(url, typed)
    assert.equal(blocklist([url])(url), false, `${url}: the pool never blocks it`)
    assert.match(neverConnectProblem(url), /Only public relays/, typed)
  }
  for (const ok of ["spam.example.com", "wss://spam.example.com/inbox"]) {
    const url = relayUrl(ok)
    assert.equal(neverConnectProblem(url), "", ok)
    assert.equal(blocklist([url])(url), true, `${url} is blocked once listed`)
  }
  const add = src("screens/RelayUrlList.jsx")
  assert.match(add, /const refused = kind === 10006 \? neverConnectProblem\(url\) : ""\n\s*if \(refused\) \{ setErr\(refused\); return \}\n\s*setUrls\(addUrl/)
})
