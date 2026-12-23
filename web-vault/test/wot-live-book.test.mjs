// What the Web of Trust tab's live rings know between rounds (net/wot-live-book.js): Apple's WotLiveBookTests. Made-up keys.
import test from "node:test"
import assert from "node:assert/strict"
import { ROOM_FRESH, WotLiveBook, isLiveNow } from "../src/net/wot-live-book.js"

const NOW = 1_900_000_000, A = "a".repeat(64), B = "b".repeat(64), S = "5".repeat(64)
let n = 0
const stream = (o = {}) => ({ id: (++n).toString(16).padStart(64, "0"), kind: 30311, pubkey: o.by ?? S, created_at: o.at ?? NOW - 60,
  tags: [["d", o.d ?? "show"], ["status", o.status ?? "live"], ...(o.host ? [["p", o.host, "", "Host"]] : []), ...(o.tags ?? [])] })
const onAir = (book, web = new Set([A]), now = NOW) => book.onAir(web, now).map(e => e.tags[0][1])

test("an ended stream beats an older live one, in either order", () => {
  const live = stream({ host: A, at: NOW - 100 }), ended = stream({ host: A, at: NOW - 10, status: "ended" })
  for (const order of [[live, ended], [ended, live]]) {
    const book = new WotLiveBook()
    for (const ev of order) book.take(ev, NOW)
    assert.deepEqual(onAir(book), [])
  }
})

test("only a host on your web is on air, and only while it runs", () => {
  const book = new WotLiveBook()
  book.take(stream({ d: "friend", host: A }), NOW)
  book.take(stream({ d: "stranger", host: B }), NOW)
  book.take(stream({ d: "own", by: A }), NOW)
  book.take(stream({ d: "over", host: A, tags: [["ends", String(NOW - 1)]] }), NOW)
  assert.deepEqual(onAir(book), ["friend", "own"])
  assert.deepEqual(onAir(book, new Set([A]), NOW + 3700), [], "an hour with no news ends them")
})

test("the apps' rule for live", () => {
  assert.ok(isLiveNow(stream(), NOW))
  assert.ok(isLiveNow(stream({ tags: [["ends", String(NOW + 5)]] }), NOW))
  assert.equal(isLiveNow({ ...stream(), tags: [["d", "x"]] }, NOW), false, "no status isn't live")
  assert.equal(isLiveNow(stream({ status: "planned" }), NOW), false)
  assert.equal(isLiveNow(stream({ at: NOW - 3601 }), NOW), false)
  assert.equal(isLiveNow(stream({ at: NOW + 601 }), NOW), false)
})

test("a stream goes only when every relay answered without it", () => {
  const book = new WotLiveBook()
  book.take(stream({ host: A }), NOW)
  book.beginRound(NOW); book.endRound(false)
  assert.deepEqual(onAir(book), ["show"])
  book.beginRound(NOW); book.endRound(true)
  assert.deepEqual(onAir(book), [])
})

test("an event dated ahead, or with no name, isn't taken", () => {
  const book = new WotLiveBook()
  assert.equal(book.take(stream({ at: NOW + 700 }), NOW), false)
  assert.equal(book.take({ ...stream(), tags: [["status", "live"]] }, NOW), false)
  const ev = stream()
  assert.equal(book.take(ev, NOW), true)
  assert.equal(book.take(ev, NOW), false, "the same event is no news")
})

test("rooms go when empty, off HiveTalk's list, or too long without an answer; fullest first", () => {
  const book = new WotLiveBook()
  book.setRoom("small", ["aaaaaaaa"], NOW); book.setRoom("big", ["aaaaaaaa", "bbbbbbbb"], NOW); book.setRoom("gone", ["cccccccc"], NOW)
  assert.deepEqual(book.freshRooms(NOW).map(r => r.name), ["big", "gone", "small"])
  book.setRoom("big", [], NOW); book.keepRooms(new Set(["small", "big"]))
  assert.deepEqual(book.freshRooms(NOW).map(r => r.name), ["small"])
  assert.deepEqual(book.freshRooms(NOW + ROOM_FRESH + 1), [])
})

test("the browser keeps who on your web is live, and a bad copy is an empty book", () => {
  const book = new WotLiveBook()
  book.take(stream({ d: "friend", host: A }), NOW); book.take(stream({ d: "stranger", host: B }), NOW)
  book.setRoom("room", ["aaaaaaaa"], NOW)
  const back = WotLiveBook.load(book.save(new Set([A]), NOW), NOW)
  assert.deepEqual([...back.streams.values()].map(e => e.tags[0][1]), ["friend"])
  assert.deepEqual(back.freshRooms(NOW), [{ name: "room", people: ["aaaaaaaa"] }])
  for (const bad of ["", "null", "{}", '{"streams":[{}],"rooms":[]}']) assert.equal(WotLiveBook.load(bad, NOW).streams.size, 0)
})
