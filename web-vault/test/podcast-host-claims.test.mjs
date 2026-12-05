// Audio hosting plan R0 (web): who really hosts a NIP-F4 show. Twin of iPhone PodcastHostClaimsTests / Android
// PodcastHostClaimsTest.
import { test } from "node:test"
import assert from "node:assert/strict"
import { episodeKey, hostClaims, hostLine, itemGuid, newestPerGuid, ownerLists } from "../src/readers/podcasts/podcast-host-claims.js"

const show = "4".repeat(64), host = "1".repeat(64), other = "2".repeat(64)
const list = (by, kind, at, shows, id = `${by[0]}${kind}${at}`) => ({ id, pubkey: by, kind, created_at: at, tags: shows.map(s => ["p", s]) })
const meta = (...hosts) => ({ id: "m", pubkey: show, kind: 10154, created_at: 1, tags: [["title", "X"], ...hosts.map(h => ["p", h, "host"])] })

test("a host is verified only by their own newest 10064/10164; the show can't host itself", () => {
  assert.deepEqual(hostClaims(meta(host, other, show), ownerLists([list(host, 10064, 1, [show]), list(other, 10164, 1, [])])), { hosts: [host], claimed: [other] })
  assert.deepEqual(hostClaims(meta(host), new Map()), { hosts: [], claimed: [host] })
})

test("newest across both kinds wins; same second goes to the lower id", () => {
  assert.deepEqual(hostClaims(meta(host), ownerLists([list(host, 10164, 2, [show]), list(host, 10064, 1, [])])).hosts, [host])
  assert.deepEqual(hostClaims(meta(host), ownerLists([list(host, 10164, 1, [show]), list(host, 10064, 2, [])])).hosts, [])
  assert.deepEqual(hostClaims(meta(host), ownerLists([list(host, 10164, 1, [show], "b"), list(host, 10064, 1, [], "a")])).hosts, [])
})

test("upper-case keys match; a list event of another kind is ignored", () => {
  assert.deepEqual(hostClaims(meta(host.toUpperCase()), ownerLists([list(host, 10064, 1, [show.toUpperCase()]), list(host, 10000, 9, [])])).hosts, [host])
})

test("newest 54 per show and item guid", () => {
  const ep = (id, at, guid, by = show) => ({ id, pubkey: by, kind: 54, created_at: at, tags: guid ? [["i", `podcast:item:guid:${guid}`]] : [] })
  assert.equal(itemGuid(ep("x", 1, "u")), "u")
  assert.equal(episodeKey(ep("x", 1, null)), "id:x")
  assert.deepEqual(newestPerGuid([ep("a", 1, "u"), ep("b", 2, "u"), ep("c", 1, "v"), ep("d", 1, "u", other), ep("e", 1, null)]).map(e => e.id), ["b", "c", "d", "e"])
})

test("the hosts line: verified first, then claims", () => {
  assert.deepEqual(hostLine([host], [other]), [{ pubkey: host, claimed: false }, { pubkey: other, claimed: true }])
})
