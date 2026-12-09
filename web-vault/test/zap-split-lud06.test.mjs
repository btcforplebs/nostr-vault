// U1 (bug review 12-09): a payee whose profile names only a lud06 can take zaps; a split must not drop them and hand
// their share to the others.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { getProfile, putProfile } from "../src/net/profiles.js"
import { lightningOf } from "../src/net/zaps.js"

const LNURL = "lnurl1dp68gurn8ghj7um9wfmxjcm99e3k7mf0v9cxj0m385ekvcenxc6r2c35xvukxefcv5mkvv34x5ekzd3ev56nyd3hxqurzepexejxxepnxscrvwfnv9nxzcn9xq6xyefhvgcxxcmyxymnserxfq5fns"
const src = f => readFileSync(new URL(`../src/readers/${f}`, import.meta.url), "utf8")

test("the profile cache keeps lud06, so lightningOf finds it", () => {
  const sk = generateSecretKey(), pk = getPublicKey(sk)
  putProfile(finalizeEvent({ kind: 0, created_at: 10, tags: [], content: JSON.stringify({ name: "old-school", lud06: LNURL }) }, sk))
  assert.equal(getProfile(pk).lud06, LNURL)
  assert.deepEqual(lightningOf(getProfile(pk)), { lud06: LNURL })
})

test("the split pill and the song row decide 'can take zaps' with lightningOf, not lud16 alone", () => {
  assert.match(src("SongZapSplit.jsx"), /takes: pk => !!lightningOf\(getProfile\(pk\)\)/)
  assert.doesNotMatch(src("SongZapSplit.jsx"), /\?\.lud16/)
  assert.match(src("SongRowZap.jsx"), /if \(lightningOf\(profile\)\) return/)
})
