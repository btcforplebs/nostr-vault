// DM Requests by Follow Distance (Tod/Logen 12-02): Messages trusts your web out to 1-5 hops (Settings › Who Can
// Reach You), default 2 = the old follows + follows-of-follows rule; 3-5 need the desktop Vault's rank copy.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { dmTrusted, reachesPastTwo, isInbox } from "../src/net/dm-trust.js"
import { followDistance, setFollowDistance, DEFAULT_FOLLOW_DISTANCE, FOLLOW_DISTANCE_RANGE } from "../src/net/trust-settings.js"
import { followDistanceNote } from "../src/screens/settings/follow-distance-note.js"

const pk = n => n.toString(16).padStart(64, "0")
const F = pk(1), FF = pk(2), H3 = pk(3), H4 = pk(4), H5 = pk(5), STRANGER = pk(9)
const web = new Set([F, FF])
const copy = { people: new Map([[H3, { hop: 3, score: 60 }], [H5, { hop: 5, score: 50 }]]), globe: new Map([[H4, { hop: 4, score: 70 }]]) }
const inbox = (who, hops, c = copy) => isInbox(who, false, dmTrusted({ follows: [F], web, hops, copy: c }), new Set())

test("1 hop: only your follows reach the inbox", () => {
  assert.equal(inbox(F, 1), true)
  assert.equal(inbox(FF, 1), false, "a follow of a follow waits under Requests")
})

test("2 hops (the default) is the old rule: follows and the people they follow", () => {
  assert.equal(DEFAULT_FOLLOW_DISTANCE, 2)
  assert.equal(dmTrusted({ follows: [F], web, hops: 2, copy }), web)
  assert.equal(inbox(FF, 2), true)
  assert.equal(inbox(H3, 2), false)
})

test("3 to 5 add the rank copy's people that many hops out or nearer; strangers never", () => {
  assert.deepEqual([3, 4, 5].map(h => [inbox(H3, h), inbox(H4, h), inbox(H5, h)]), [[true, false, false], [true, true, false], [true, true, true]])
  assert.equal(inbox(STRANGER, 5), false)
  assert.equal(inbox(FF, 5), true)
})

test("without a rank copy, 3 to 5 reach no further than 2, and the row says so", () => {
  assert.equal(inbox(H3, 5, null), false)
  assert.equal(inbox(FF, 5, null), true)
  assert.equal(reachesPastTwo(null), false)
  assert.equal(reachesPastTwo(copy), true)
  assert.match(followDistanceNote(4, false), /desktop Vault, so for now this reaches 2 hops/)
  assert.doesNotMatch(followDistanceNote(4, true), /desktop Vault/)
  assert.doesNotMatch(followDistanceNote(2, false), /desktop Vault/)
  assert.match(followDistanceNote(1, false), /anyone you don't follow/)
})

test("the setting is kept in this browser, 1 to 5, default 2", () => {
  const m = new Map(), storage = { getItem: k => m.get(k) ?? null, setItem: (k, v) => m.set(k, v) }
  assert.deepEqual(FOLLOW_DISTANCE_RANGE, [1, 5])
  assert.equal(followDistance(storage), 2)
  assert.equal(setFollowDistance(5, storage), 5)
  assert.equal(setFollowDistance(9, storage), 5)
  assert.equal(setFollowDistance(0, storage), 1)
  assert.equal(followDistance({ getItem() { throw new Error("blocked") } }), 2)
})

test("Messages, its badge and notifications use Follow Distance; the Vault list's network keeps the 2-hop web", () => {
  const src = f => readFileSync(new URL(`../src/${f}`, import.meta.url), "utf8")
  for (const f of ["screens/MessagesScreen.jsx", "components/useUnreadTotal.js", "components/useDmNotify.js", "napplet/MessagesPane.jsx", "desktop/space/MessagesPeek.jsx"]) assert.match(src(f), /useDmTrust\(ctx\)/, f)
  for (const f of ["screens/VaultScreen.jsx", "desktop/space/useVaultLines.js", "components/useNotifyWatch.js", "components/FeedDashboard.jsx"]) assert.match(src(f), /useTrustedWeb\(ctx\)/, f)
  assert.match(src("components/useDmTrust.js"), /dmTrusted\(\{ follows, web, hops, copy \}\)/)
})
