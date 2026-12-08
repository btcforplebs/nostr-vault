// The page server's DNS-rebind guard (thread-page/relay-gate.js pins, thread-page/pinned-socket.js): a relay name is
// resolved once, checked, and the socket connects to that checked address with the name kept for Host and SNI. A
// second DNS answer (public, then private) is never used, and a redirect is never followed.
import { test, beforeEach } from "node:test"
import assert from "node:assert/strict"
import http from "node:http"
import tls from "node:tls"
import { WebSocketServer } from "ws"
import { checkedAddresses, clearPins, dialable, isPrivateAddress, pinAddresses, PIN_TTL_MS } from "../thread-page/relay-gate.js"
import { guardedLookup, pinnedWebSocket } from "../thread-page/pinned-socket.js"

beforeEach(() => clearPins())

/** A DNS server that answers from `answers` in turn (the last one repeats), counting the questions. */
const rebinding = (...answers) => {
  const asked = []
  const lookup = async host => {
    asked.push(host)
    const a = answers[Math.min(asked.length - 1, answers.length - 1)]
    return a.map(address => ({ address, family: address.includes(":") ? 6 : 4 }))
  }
  return { lookup, asked }
}
const ask = (fn, host, opts) => new Promise(res => fn(host, opts, (err, addr, family) => res({ err, addr, family })))

test("rebind: the address the check passed is the one connected to; the name isn't looked up again", async () => {
  const dns = rebinding(["93.184.216.34"], ["127.0.0.1"])
  assert.deepEqual(await dialable(["wss://rebind.example"], { lookup: dns.lookup }), ["wss://rebind.example"])
  const r = await ask(guardedLookup({ lookup: dns.lookup }), "rebind.example", {})
  assert.equal(r.err, null)
  assert.equal(r.addr, "93.184.216.34", "the checked answer, not the second (private) one")
  assert.equal(dns.asked.length, 1, "resolved once")
  const all = await ask(guardedLookup({ lookup: dns.lookup }), "rebind.example", { all: true })
  assert.deepEqual(all.addr, [{ address: "93.184.216.34", family: 4 }], "Happy Eyeballs' all:true shape too")
})

test("rebind: an unpinned or expired name is looked up and checked inside the connect; private is refused", async () => {
  const dns = rebinding(["10.0.0.7"])
  const r = await ask(guardedLookup({ lookup: dns.lookup }), "fresh.example", {})
  assert.equal(r.err?.code, "ENOTFOUND")
  const mixed = rebinding(["93.184.216.34", "fd00::1"])
  assert.equal((await ask(guardedLookup({ lookup: mixed.lookup }), "mixed.example", { all: true })).err?.code, "ENOTFOUND", "one private address refuses the name")
  // A pin past its time is checked again: the new private answer is refused, not trusted on the old pin's word.
  pinAddresses("old.example", [{ address: "93.184.216.34", family: 4 }], Date.now() - PIN_TTL_MS - 1)
  assert.deepEqual(await checkedAddresses("old.example", { lookup: rebinding(["192.168.1.1"]).lookup }), [])
  // A family net asks for that the check didn't pass is refused, not looked up again.
  pinAddresses("v4.example", [{ address: "93.184.216.34", family: 4 }])
  assert.equal((await ask(guardedLookup({ lookup: rebinding(["::1"]).lookup }), "v4.example", { family: 6 })).err?.code, "ENOTFOUND")
})

test("rebind: the service's own relays are looked up as they are; IP literals are judged as they are", async () => {
  assert.deepEqual(await checkedAddresses("relay.primal.net", { known: ["relay.primal.net"], lookup: rebinding(["10.1.2.3"]).lookup }), [{ address: "10.1.2.3", family: 4 }])
  assert.deepEqual(await checkedAddresses("127.0.0.1", {}), [])
  assert.deepEqual(await checkedAddresses("[::ffff:10.0.0.1]", {}), [])
  assert.deepEqual(await checkedAddresses("93.184.216.34", {}), [{ address: "93.184.216.34", family: 4 }])
  const Sock = pinnedWebSocket({ lookup: rebinding(["93.184.216.34"]).lookup })
  assert.throws(() => new Sock("ws://127.0.0.1:1"), /private/)
  assert.throws(() => new Sock("wss://[::1]/"), /private/)
})

/** A local relay. `onRequest` sees every HTTP request (the upgrade too). */
const localServer = async handler => {
  const seen = []
  const server = http.createServer((req, res) => { seen.push(req.headers.host); handler?.(req, res) ?? res.end() })
  const wss = new WebSocketServer({ noServer: true })
  server.on("upgrade", (req, socket, head) => {
    seen.push(req.headers.host)
    if (handler) { socket.end("HTTP/1.1 302 Found\r\nLocation: ws://127.0.0.1:1/\r\nContent-Length: 0\r\n\r\n"); return }
    wss.handleUpgrade(req, socket, head, ws => ws.close())
  })
  await new Promise(r => server.listen(0, "127.0.0.1", r))
  return { port: server.address().port, seen, close: () => { wss.close(); server.closeAllConnections(); server.close() } }
}
const outcome = sock => new Promise(res => {
  sock.on("open", () => res("open"))
  sock.on("error", err => res(`error: ${err.message}`))
})

test("socket: connects to the pinned address with the name in Host; DNS isn't asked at connect", async t => {
  const srv = await localServer()
  t.after(srv.close)
  const dns = rebinding(["10.9.9.9"]) // whatever DNS says now, the pin is what is dialled
  // Pinned as if `dialable` had checked it (the loopback stands in for a public host the test can reach).
  pinAddresses("relay.rebind.test", [{ address: "127.0.0.1", family: 4 }])
  const Sock = pinnedWebSocket({ lookup: dns.lookup })
  const ws = new Sock(`ws://relay.rebind.test:${srv.port}`)
  assert.equal(await outcome(ws), "open")
  ws.close()
  assert.equal(dns.asked.length, 0, "no second lookup")
  assert.deepEqual(srv.seen, [`relay.rebind.test:${srv.port}`], "Host stays the relay's name")
})

test("socket: a name that now resolves private never connects", async t => {
  const srv = await localServer()
  t.after(srv.close)
  const Sock = pinnedWebSocket({ lookup: rebinding(["127.0.0.1"]).lookup })
  assert.match(await outcome(new Sock(`ws://evil.rebind.test:${srv.port}`)), /^error: .*refused/)
  assert.deepEqual(srv.seen, [], "nothing reached the private address")
})

test("socket: a redirect is never followed", async t => {
  const srv = await localServer(() => {})
  t.after(srv.close)
  pinAddresses("hop.rebind.test", [{ address: "127.0.0.1", family: 4 }])
  const Sock = pinnedWebSocket({ lookup: rebinding(["93.184.216.34"]).lookup })
  assert.match(await outcome(new Sock(`ws://hop.rebind.test:${srv.port}`)), /^error: .*302/)
  assert.equal(srv.seen.length, 1, "one request, no second hop")
})

test("socket: TLS names the relay (SNI), not the address it connects to", async t => {
  let sni = null
  const server = tls.createServer({ SNICallback: (name, cb) => { sni = name; cb(new Error("test ends here")) } })
  await new Promise(r => server.listen(0, "127.0.0.1", r))
  t.after(() => server.close())
  pinAddresses("tls.rebind.test", [{ address: "127.0.0.1", family: 4 }])
  const Sock = pinnedWebSocket({ lookup: rebinding(["10.0.0.1"]).lookup })
  await outcome(new Sock(`wss://tls.rebind.test:${server.address().port}`))
  assert.equal(sni, "tls.rebind.test")
})

test("socket: close() mid-handshake (nostr-tools' connect timeout) doesn't throw an unheard error", async t => {
  const server = http.createServer() // accepts the TCP connection, never answers the upgrade
  await new Promise(r => server.listen(0, "127.0.0.1", r))
  t.after(() => { server.closeAllConnections(); server.close() })
  pinAddresses("slow.rebind.test", [{ address: "127.0.0.1", family: 4 }])
  const Sock = pinnedWebSocket({ lookup: rebinding(["93.184.216.34"]).lookup })
  const ws = new Sock(`ws://slow.rebind.test:${server.address().port}`)
  ws.onerror = () => {}
  ws.onerror = null // as nostr-tools' handleHardClose leaves it
  let uncaught = null
  const onUncaught = e => { uncaught = e }
  process.once("uncaughtException", onUncaught)
  t.after(() => process.off("uncaughtException", onUncaught))
  await new Promise(r => setTimeout(r, 50))
  ws.close()
  await new Promise(r => setTimeout(r, 50))
  assert.equal(uncaught, null)
})

test("socket: a relay can't hand the server a message bigger than MAX_PAYLOAD", async t => {
  const { MAX_PAYLOAD } = await import("../thread-page/pinned-socket.js")
  const server = http.createServer()
  const wss = new WebSocketServer({ server })
  wss.on("connection", ws => ws.send("x".repeat(MAX_PAYLOAD + 1)))
  await new Promise(r => server.listen(0, "127.0.0.1", r))
  t.after(() => { wss.close(); server.closeAllConnections(); server.close() })
  pinAddresses("big.rebind.test", [{ address: "127.0.0.1", family: 4 }])
  const Sock = pinnedWebSocket({ lookup: rebinding(["93.184.216.34"]).lookup })
  const ws = new Sock(`ws://big.rebind.test:${server.address().port}`)
  const got = await new Promise(res => { ws.onmessage = () => res("message"); ws.onclose = e => res(`close ${e.code}`) })
  assert.match(got, /^close/, "dropped as too big (ws closes the socket), never delivered")
})

// Tron's low on #3326: IPv6 spellings of an IPv4 address (or retired ranges) the block list let through.
test("isPrivateAddress: ::/96 IPv4-compatible is refused (::7f00:1 is 127.0.0.1)", () => {
  for (const a of ["::7f00:1", "::127.0.0.1", "::a00:1", "::808:808"]) assert.equal(isPrivateAddress(a), true, a)
})
test("isPrivateAddress: ::ffff:0:0:0/96 SIIT-translated is refused", () => {
  for (const a of ["::ffff:0:7f00:1", "::ffff:0:a00:1", "::ffff:0:808:808"]) assert.equal(isPrivateAddress(a), true, a)
})
test("isPrivateAddress: 2002::/16 6to4 is refused", () => {
  for (const a of ["2002:7f00:1::", "2002:c0a8:101::1", "2002:808:808::1"]) assert.equal(isPrivateAddress(a), true, a)
})
test("isPrivateAddress: fec0::/10 site-local is refused", () => {
  for (const a of ["fec0::1", "feff:ffff::1"]) assert.equal(isPrivateAddress(a), true, a)
})
test("isPrivateAddress: 64:ff9b:1::/48 local-use NAT64 is refused", () => {
  for (const a of ["64:ff9b:1::7f00:1", "64:ff9b:1:ffff::1"]) assert.equal(isPrivateAddress(a), true, a)
})
test("isPrivateAddress: public IPv6 next to those ranges still passes", () => {
  for (const a of ["2606:4700::1111", "2001:4860:4860::8888", "2003::1", "64:ff9b:2::1", "::1:0:0:1"]) assert.equal(isPrivateAddress(a), false, a)
})
