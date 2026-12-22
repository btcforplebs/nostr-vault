// A name@host.fips (or host.fips) sign-in is refused before any lookup: the web vault has no mesh, and a NIP-05 lookup
// of a .fips host would send the name to DNS. Read-only and bunker sign-in alike.
import test from "node:test"
import assert from "node:assert/strict"
import { resolvePubkey, fipsName, FIPS_NAME_REFUSED } from "../src/signer/readonly.js"
import { bunkerPointer, FIPS_ADDRESS_REFUSED } from "../src/signer/nip46.js"

test("read-only: a .fips NIP-05 is refused and never looked up; other names still are", async () => {
  const asked = []
  const lookup = async name => { asked.push(name); return { pubkey: "a".repeat(64) } }
  for (const name of ["logen@box.fips", "box.fips", "_@Box.FIPS", "me@a.b.fips"]) {
    await assert.rejects(resolvePubkey(name, lookup), e => e.message === FIPS_NAME_REFUSED, name)
  }
  assert.deepEqual(asked, [], "no lookup went out")
  assert.equal(await resolvePubkey("you@example.com", lookup), "a".repeat(64))
  assert.equal(await resolvePubkey("you@fips.example.com", lookup), "a".repeat(64), "only a .fips host, not .fips in the middle")
  assert.deepEqual(asked, ["you@example.com", "you@fips.example.com"])
  assert.equal(fipsName("x@host.fips."), true)
  assert.equal(fipsName("fips@example.com"), false)
})

test("bunker: a name@host.fips address is refused before nostr-tools looks it up", async () => {
  const realFetch = globalThis.fetch
  let fetched = 0
  globalThis.fetch = async () => { fetched++; throw new Error("no fetch") }
  try {
    for (const text of ["logen@box.fips", "box.fips", "Logen@Box.FIPS"]) {
      await assert.rejects(bunkerPointer(text), e => e.message === FIPS_ADDRESS_REFUSED, text)
    }
    assert.equal(fetched, 0)
  } finally { globalThis.fetch = realFetch }
})
