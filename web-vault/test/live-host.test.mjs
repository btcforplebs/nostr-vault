// Who a live stream shows as live (src/readers/live-host.js), over the cases the apps share (live-host-cases.json, live-service-cases.json).
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { LIVE_SERVICES, hostOf, liveHost, provenGuest } from "../src/readers/live-host.js"
import { isBlockedStream, liveStream, parseStream, pickStreams } from "../src/readers/live.js"
import { person, proofBy, signAs } from "./live-people.mjs"

const cases = ["live-host-cases.json", "live-service-cases.json"].flatMap(f => JSON.parse(readFileSync(new URL(`./${f}`, import.meta.url), "utf8")).cases)
const A = person("a"), B = person("b"), C = person("c"), NOW = 1_900_000_000
const stream = (by, ...ps) => signAs(by, { at: NOW - 60, tags: [["d", "show"], ["status", "live"], ["streaming", "https://cdn.example/live.m3u8"], ...ps] })

for (const { name, event, host } of cases) test(`who is live: ${name}`, () => {
  assert.equal(liveHost(event), host)
  assert.equal(liveHost(event), host, "asked again")
})

test("the known services, by key", () => {
  assert.deepEqual([...LIVE_SERVICES.values()], ["zap.stream", "shosho.live", "streamroad.money", "letsfo.com"])
})

test("the lists show the stream under who counts, and keep who it names for blocking", () => {
  const s = liveStream(stream(C, ["p", A, "", "Host"]))
  assert.deepEqual([s.author, s.host, s.named], [C, C, A])
  for (const who of [A, C]) assert.ok(isBlockedStream(s, new Set([who])))
  assert.ok(!isBlockedStream(s, new Set([B])))
  assert.equal(liveStream({ ...stream(A), sig: "0".repeat(128) }), null)
})

test("Following and your web: someone else's stream brings nobody in; their proof does", () => {
  const claim = stream(C, ["p", A, "", "Host"]), agreed = stream(C, ["p", A, "", "Host", proofBy(A, C, "show")])
  for (const scope of ["following", "global"]) {
    const pick = (ev, blocked) => pickStreams([ev], { scope, follows: [A], trust: new Set([A]), blocked, now: NOW }).map(s => s.host)
    assert.deepEqual(pick(claim), [])
    assert.deepEqual(pick(agreed), [A])
    assert.deepEqual(pick(agreed, new Set([C])), [])
  }
  assert.deepEqual(pickStreams([claim], { scope: "following", follows: [C], now: NOW }).map(s => s.host), [C], "you follow who signed it")
})

test("an embedded stream still says who it names", () => {
  const ev = stream(C, ["p", A, "", "Host"])
  assert.deepEqual([parseStream(ev).host, hostOf(C, ev.tags)], [A, A])
})

test("guests: ten proofs checked per event", () => {
  const guests = Array.from({ length: 11 }, (_, i) => person((i + 1).toString(16)))
  const ev = stream(C, ...guests.map(g => ["p", g, "", "Speaker", proofBy(g, C, "show")]))
  assert.equal(guests.filter(g => provenGuest(ev, g)).length, 10)
  assert.equal(provenGuest(ev, guests[0]), true, "one already checked still stands")
  assert.equal(provenGuest(ev, person("d")), false, "not named")
})
