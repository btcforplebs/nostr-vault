// Vault › Media: server lists merged by hash, a server that wants authorisation asked again with one signed "list"
// auth, delete and mirror scoped to the file's hash, and the kinds and day groups the grid shows. Throwaway keys and
// a fake fetch: no server is contacted.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent, verifyEvent } from "nostr-tools/pure"
import { listBlobs, deleteBlob, deleteTargets, isHomeNetworkHost, vaultCheckVerdict, mirrorBlob, mediaType, byDay, outcome, skippedLine, blossomAuthTemplate, TYPE_FILTERS, resetListAuth } from "../src/net/blossom-gallery.js"

const SK = generateSecretKey(), ME = getPublicKey(SK)
const signs = []
const ctx = { session: { pubkey: ME }, signer: { signEvent: async t => { signs.push(t); return finalizeEvent(t, SK) } } }
const H = c => c.repeat(64)
const A = "https://a.example", B = "https://b.example", C = "https://c.example", D = "https://d.example"
const res = (status, body, reason) => ({ ok: status >= 200 && status < 300, status, json: async () => body, text: async () => JSON.stringify(body ?? null), headers: { get: k => k === "X-Reason" ? reason : null } })
const authOf = h => JSON.parse(atob(h.replace(/^Nostr /, "")))

test("lists merge by hash with the servers that hold each, newest first; bad entries and servers are reported", async () => {
  signs.length = 0
  const calls = []
  const fetch = async (url, opt = {}) => {
    calls.push([url, opt.headers?.Authorization ? "auth" : "none"])
    if (url.startsWith(A)) return res(200, [{ sha256: H("1"), url: `${A}/${H("1")}.jpg`, type: "image/jpeg", size: 10, uploaded: 100 }, { sha256: "nothex", url: "x" }])
    if (url.startsWith(B)) return opt.headers?.Authorization ? res(200, [{ sha256: H("1"), url: `${B}/${H("1")}.jpg`, uploaded: 100 }, { sha256: H("2"), url: `${B}/${H("2")}.mp4`, uploaded: 300 }]) : res(400, null, "missing auth event")
    // A refusal without CORS headers: the page sees only a failed fetch.
    if (url.startsWith(D)) { if (!opt.headers?.Authorization) throw new TypeError("Failed to fetch"); return res(200, [{ sha256: H("3"), url: `${D}/${H("3")}.gif`, uploaded: 200 }]) }
    return res(500, null, "boom")
  }
  const { blobs, status } = await listBlobs([A, B, C, D], ME, { ctx, fetch })
  assert.deepEqual(blobs.map(b => [b.sha256[0], b.kind, b.servers]), [["2", "video", [B]], ["3", "gif", [D]], ["1", "photo", [A, B]]])
  assert.equal(blobs[2].url, `${A}/${H("1")}.jpg`, "the first server's URL")
  assert.deepEqual(status, { [A]: "ok", [B]: "ok", [C]: "boom", [D]: "ok" })
  assert.equal(calls.filter(c => c[0] === `${A}/list/${ME}`).length, 1)
  assert.deepEqual(calls.filter(c => c[0].startsWith(B)).map(c => c[1]), ["none", "auth"])
  assert.equal(signs.length, 1, "one list auth, only because a server asked")
  assert.deepEqual(signs[0].tags.filter(t => t[0] !== "expiration"), [["t", "list"], ...[A, B, C, D].map(s => ["server", new URL(s).hostname])], "and it names every server it may go to")
  // Opening Media again within the auth's life doesn't ask the signer again.
  await listBlobs([B], ME, { ctx, fetch })
  assert.equal(signs.length, 1)
})

test("each server's list draws as it answers, without waiting for the slowest", async () => {
  resetListAuth()
  let release
  const slow = new Promise(r => { release = r })
  const parts = []
  const fetch = async url => url.startsWith(A) ? res(200, [{ sha256: H("1"), url: `${A}/${H("1")}`, uploaded: 1 }]) : (await slow, res(200, [{ sha256: H("2"), url: `${B}/${H("2")}`, uploaded: 2 }]))
  const done = listBlobs([A, B], ME, { ctx, fetch, on: p => parts.push(p) })
  await new Promise(r => setTimeout(r, 10))
  assert.deepEqual(parts.map(p => [p.blobs.map(b => b.sha256[0]), p.status]), [[["1"], { [A]: "ok" }]], "A's files show while B is still being asked")
  release()
  const r = await done
  assert.deepEqual(r.blobs.map(b => b.sha256[0]), ["2", "1"])
  assert.equal(parts.length, 2)
})

test("a server that wanted a signed list is asked signed straight away next time", async () => {
  resetListAuth()
  const calls = []
  const fetch = async (url, opt = {}) => { calls.push(opt.headers?.Authorization ? "auth" : "none"); if (!opt.headers?.Authorization) throw new TypeError("Failed to fetch"); return res(200, []) }
  await listBlobs([B], ME, { ctx, fetch })
  assert.deepEqual(calls, ["none", "auth"])
  calls.length = 0
  await listBlobs([B], ME, { ctx, fetch })
  assert.deepEqual(calls, ["auth"], "no unsigned try first")
  // A read-only account still asks unsigned: it can't sign.
  calls.length = 0
  await listBlobs([B], ME, { ctx: { ...ctx, signer: { readOnly: true } }, fetch })
  assert.deepEqual(calls, ["none"])
})

test("a read-only account isn't asked to sign; the server just shows as refusing", async () => {
  signs.length = 0
  const { status } = await listBlobs([A, B], ME, { ctx: { ...ctx, signer: { readOnly: true } }, fetch: async url => { if (url.startsWith(B)) throw new TypeError("Failed to fetch"); return res(401, null, "auth required") } })
  assert.deepEqual(status, { [A]: "auth required", [B]: "Failed to fetch" })
  assert.equal(signs.length, 0)
})

test("delete goes to every server holding the file with a delete auth for its hash; 404 counts as gone", async () => {
  const seen = []
  const blob = { sha256: H("a"), url: `${A}/${H("a")}`, servers: [A, B] }
  const r = await deleteBlob(blob, { ctx, fetch: async (url, opt) => { if (!opt.method) return res(200, { name: "public media" }); seen.push([url, opt.method, authOf(opt.headers.Authorization)]); return url.startsWith(A) ? res(200) : res(404) } })
  assert.deepEqual(seen.map(s => [s[0], s[1]]), [[`${A}/${H("a")}`, "DELETE"], [`${B}/${H("a")}`, "DELETE"]])
  const auth = seen[0][2]
  assert.ok(verifyEvent(auth) && auth.kind === 24242 && auth.pubkey === ME)
  assert.deepEqual(auth.tags.slice(0, 2), [["t", "delete"], ["x", H("a")]])
  // Each server gets its own token naming it, so none can be replayed against another (the home vault refuses that).
  assert.deepEqual(seen.map(s => s[2].tags.find(t => t[0] === "server")?.[1]), [A, B].map(s => new URL(s).hostname))
  const exp = Number(auth.tags.find(t => t[0] === "expiration")[1])
  assert.equal(exp - auth.created_at, 300, "a delete token lasts five minutes")
  assert.ok(r.every(x => x.ok))
})

test("mirror asks only the servers missing the file, and counts a copy only when the hash comes back", async () => {
  const blob = { sha256: H("b"), url: `${A}/${H("b")}`, servers: [A] }
  const asked = []
  const r = await mirrorBlob(blob, [A, B, C], { ctx, fetch: async (url, opt) => { if (opt.method === "GET") return res(200); asked.push(url); assert.deepEqual(JSON.parse(opt.body), { url: blob.url }); assert.deepEqual(authOf(opt.headers.Authorization).tags.slice(0, 2), [["t", "upload"], ["x", H("b")]]); assert.deepEqual(authOf(opt.headers.Authorization).tags.find(t => t[0] === "server"), ["server", new URL(url).hostname]); return url.startsWith(B) ? res(200, { sha256: H("b") }) : res(200, { sha256: H("c") }) } })
  assert.deepEqual(asked, [`${B}/mirror`, `${C}/mirror`])
  assert.deepEqual(r.map(x => [x.server, x.ok]), [[B, true], [C, false]])
  assert.match(outcome(r, "Copied"), /^Copied on 1 of 2 servers\. c\.example: didn't confirm/)
  assert.deepEqual(await mirrorBlob({ ...blob, servers: [A, B] }, [A, B], { ctx, fetch: () => assert.fail("asked") }), [])
})

test("a copy counts only if the server has it when asked: a 404 that stays is a failure, no telling keeps its word", async () => {
  const sha = H("b"), blob = { sha256: sha, url: `${A}/${sha}.png`, servers: [A] }
  const waits = []
  // Each server's answer to PUT /mirror, and what it says when asked for the file (n: how many times so far).
  const run = async (servers, link, get) => {
    const gets = {}
    const fetch = async (url, opt) => {
      const { origin } = new URL(url)
      if (opt.method === "PUT") return res(200, { sha256: sha, url: link(origin) })
      assert.equal(opt.method, "GET")
      assert.equal(opt.headers, undefined, "no sign-in on the check")
      ;(gets[origin] ??= []).push(url)
      return get(origin, gets[origin].length)
    }
    const r = await mirrorBlob(blob, servers, { ctx, fetch, wait: async ms => { waits.push(ms) } })
    return { r, gets }
  }
  const own = o => `${o}/${sha}.png`

  const lost = await run([A, B, C], own, o => res(o === B ? 404 : 200))
  assert.deepEqual(lost.r.map(x => [x.server, x.ok]), [[B, false], [C, true]])
  assert.equal(outcome(lost.r, "Copied"), "Copied on 1 of 2 servers. b.example: said it copied the file, but the file isn't there")
  assert.equal(lost.gets[C].length, 1, "one that has it is asked once")

  const late = await run([B], own, (_, n) => res(n < 3 ? 404 : 200))
  assert.equal(late.r[0].ok, true, "there a moment later")

  for (const get of [() => res(401), () => res(503), () => { throw new TypeError("Failed to fetch") }]) {
    waits.length = 0
    assert.equal((await run([B], own, get)).r[0].ok, true)
    assert.deepEqual(waits, [], "no telling: not asked again")
  }

  // No link, or one back to the source (which loads): the server itself is asked for the hash.
  for (const link of [() => undefined, () => blob.url]) {
    const r = await run([B], link, o => res(o === A ? 200 : 404))
    assert.equal(r.r[0].ok, false)
    assert.equal(r.gets[A], undefined)
    assert.equal(r.gets[B].at(-1), `${B}/${sha}`)
  }
})

test("copies are checked side by side: a server that lost the file doesn't hold up the others", async () => {
  const sha = H("b"), order = []
  let release
  const held = new Promise(r => { release = r })
  const fetch = async (url, opt) => {
    const { origin } = new URL(url)
    if (opt.method === "PUT") return res(200, { sha256: sha, url: `${origin}/${sha}` })
    order.push(origin)
    if (origin === C) release()
    return res(origin === B ? 404 : 200)
  }
  // B's first wait ends only once C has been asked, so one after another would never finish.
  const r = await mirrorBlob({ sha256: sha, url: `${A}/${sha}`, servers: [A] }, [B, C], { ctx, fetch, wait: () => held })
  assert.deepEqual(r.map(x => x.ok), [false, true])
  assert.ok(order.includes(C))
})

test("kinds from the type or the extension; filters; day groups keep order", () => {
  assert.equal(mediaType({ type: "image/gif" }), "gif")
  assert.equal(mediaType({ url: "https://x/y.GIF" }), "gif")
  assert.equal(mediaType({ type: "image/png" }), "photo")
  assert.equal(mediaType({ url: "https://x/y.mov?x=1" }), "video")
  assert.equal(mediaType({ type: "application/pdf", url: "https://x/y" }), "other")
  assert.equal(mediaType({ type: "audio/mpeg" }), "audio")
  assert.equal(mediaType({ type: "AUDIO/ogg" }), "audio")
  for (const ext of ["mp3", "m4a", "aac", "wav", "ogg", "opus", "FLAC"]) assert.equal(mediaType({ url: `https://x/song.${ext}?v=1` }), "audio", ext)
  assert.equal(mediaType({ type: "image/gif", url: "https://x/y.mp3" }), "gif")
  assert.ok(TYPE_FILTERS.audio({ kind: "audio" }) && !TYPE_FILTERS.audio({ kind: "other" }) && !TYPE_FILTERS.photos({ kind: "audio" }))
  assert.ok(TYPE_FILTERS.photos({ kind: "photo" }) && !TYPE_FILTERS.photos({ kind: "gif" }) && TYPE_FILTERS.all({ kind: "other" }))
  // The phone's headings (MediaDateGrouping): Today, This Week (the calendar week), This Month, month, month and year.
  const now = new Date(2026, 9, 22, 15) // Thursday 22 October 2026
  const at = (m, d, y = 2026) => new Date(y, m, d, 12).getTime() / 1000
  const g = byDay([{ uploaded: at(9, 22) }, { uploaded: at(9, 22) - 3600 }, { uploaded: at(9, 19) }, { uploaded: at(9, 18) }, { uploaded: at(9, 2) }, { uploaded: at(8, 30) }, { uploaded: at(11, 25, 2025) }, { uploaded: 0 }], "en-US", now)
  assert.deepEqual(g.map(x => [x.day, x.blobs.length]), [["Today", 2], ["This Week", 2], ["This Month", 1], ["September", 1], ["December 2025", 1], ["Undated", 1]])
  // A week that starts on Monday leaves Sunday the 18th in This Month.
  assert.deepEqual(byDay([{ uploaded: at(9, 19) }, { uploaded: at(9, 18) }], "en-GB", now).map(x => x.day), ["This Week", "This Month"])
  assert.deepEqual(blossomAuthTemplate("delete", H("d"), 1000, ["https://vault.example"]).tags, [["t", "delete"], ["x", H("d")], ["server", "vault.example"], ["expiration", "1300"]])
  assert.deepEqual(blossomAuthTemplate("upload", H("d"), 1000).tags, [["t", "upload"], ["x", H("d")], ["expiration", "1600"]])
})

test("Test: a file of yours the server still serves proves it works; gone, empty, or silent say so", async () => {
  const { testServer, SERVER_STATES } = await import("../src/net/blossom-gallery.js")
  const list = [{ sha256: H("9"), url: `${A}/${H("9")}`, uploaded: 5 }]
  const make = ({ listed = list, head = 200, listFails = false, front = true }) => async (url, opt = {}) => {
    if (url.includes("/list/")) { if (listFails) throw new TypeError("Failed to fetch"); return res(200, listed) }
    if (opt.method === "HEAD") { assert.equal(url, `${A}/${H("9")}`); return res(head) }
    if (!front) throw new TypeError("Failed to fetch")
    assert.equal(opt.mode, "no-cors"); return { ok: false, status: 0, type: "opaque" }
  }
  const ro = { ...ctx, signer: { readOnly: true } }
  assert.equal((await testServer(A, ME, { ctx: ro, fetch: make({}) })).state, "working")
  assert.equal((await testServer(A, ME, { ctx: ro, fetch: make({ head: 404 }) })).state, "lostFile")
  assert.equal((await testServer(A, ME, { ctx: ro, fetch: make({ listed: [] }) })).state, "answers")
  assert.deepEqual(await testServer(A, ME, { ctx: ro, fetch: make({ listFails: true }) }), { state: "answers", reason: "Failed to fetch" })
  assert.equal((await testServer(A, ME, { ctx: ro, fetch: make({ listFails: true, front: false }) })).state, "offline")
  assert.deepEqual(Object.keys(SERVER_STATES), ["working", "answers", "lostFile", "offline"])
})

test("Delete from mirrors goes to every media server, any other that listed the file and the host in its link, once each", async () => {
  // The file's list showed it only on B; A and C are the account's servers (C's list missed it); D is in its link.
  const blob = { sha256: H("e"), url: `${D}/${H("e")}.jpg`, servers: [B] }
  assert.deepEqual(deleteTargets(blob, [A, C, `${B}/`]), [A, C, B, D])
  assert.deepEqual(deleteTargets({ ...blob, url: `${A}/${H("e")}` }, [A, C]), [A, C, B], "the link's host isn't asked twice")
  assert.deepEqual(deleteTargets({ ...blob, url: `http://evil.example/${H("e")}` }, [A]), [A, B], "only https (or this machine) hosts")
  assert.deepEqual(deleteTargets({ ...blob, url: "not a url" }, [A]), [A, B])
  const seen = []
  const r = await deleteBlob(blob, { ctx, servers: [A, C], fetch: async (url, opt) => { if (!opt.method) return res(200, { name: "public media" }); seen.push([url, opt.method, authOf(opt.headers.Authorization).tags[1]]); return url.startsWith(C) ? res(500, null, "busy") : res(url.startsWith(D) ? 404 : 200) } })
  assert.deepEqual(seen.map(x => x[0]), [A, C, B, D].map(s => `${s}/${H("e")}`))
  assert.ok(seen.every(x => x[1] === "DELETE" && x[2][1] === H("e")), "each delete auth is scoped to the file")
  assert.deepEqual(r.map(x => [x.server, x.ok]), [[A, true], [C, false], [B, true], [D, true]])
  assert.match(outcome(r, "Deleted"), /^Deleted on 3 of 4 servers\. c\.example: busy/)
})

// Tron's release check (10-31): "Delete from mirrors" must never reach the owner's own vault. The apps' fix is
// #1403/#1404; this is the web's.
test("Delete from mirrors never targets a home-network or mesh server", () => {
  const home = ["http://localhost:3355", "http://127.0.0.1:3355", "http://[::1]:3355", "https://studio-mac.local:3355",
    "https://mac.tail1234.ts.net", "https://192.168.1.20:3355", "https://10.44.194.35", "https://100.105.71.2",
    "https://172.20.0.5", "https://[fd00::20]:3355", "https://[fe80::1]", "https://box.lan", "https://vault.home.arpa",
    "http://npub1abc.fips:3355", "fipsmesh://npub1abc/"]
  const blob = { sha256: H("f"), url: `https://192.168.1.20:3355/${H("f")}`, servers: ["https://mac.tail1234.ts.net"] }
  assert.deepEqual(deleteTargets(blob, [...home, A]), [A])
  for (const h of ["localhost", "127.0.0.1", "::1", "[::1]", "::ffff:192.168.1.2", "x.local", "x.local.", "x.ts.net", "10.1.2.3", "172.31.0.1", "192.168.0.1", "169.254.1.1", "100.64.0.1", "fd12::1", "fe80::1"])
    assert.ok(isHomeNetworkHost(h), h)
  for (const h of ["blossom.primal.net", "172.32.0.1", "100.128.0.1", "8.8.8.8", "2606:4700::1", "localhost.example.com", "fdroid.org"])
    assert.ok(!isHomeNetworkHost(h), h)
})

test("the vault check: the owner's key is a vault, anything else a mirror, no answer is unknown", () => {
  assert.equal(vaultCheckVerdict(JSON.stringify({ pubkey: ME.toUpperCase() + " " }), ME), "ownVault")
  assert.equal(vaultCheckVerdict(JSON.stringify({ pubkey: H("9") }), ME), "mirror")
  assert.equal(vaultCheckVerdict("<html>Welcome</html>", ME), "mirror")
  assert.equal(vaultCheckVerdict(JSON.stringify({ name: "no key" }), ME), "mirror")
  assert.equal(vaultCheckVerdict(null, ME), "unknown")
  assert.equal(vaultCheckVerdict(JSON.stringify({ pubkey: ME }), ""), "unknown", "no owner to compare with")
})

test("a skipped own vault is named in the apps' words", () => {
  assert.equal(skippedLine([]), "")
  assert.equal(skippedLine(["b.example"]), "Skipped: b.example (your own vault)")
  assert.equal(skippedLine(["a.example", "b.example", "c.example"]), "Skipped: a.example, b.example and c.example (your own vaults)")
})

test("Delete from mirrors asks each server first: the owner's vault under a public name keeps its copy, a silent one gets nothing", async () => {
  // A is a public mirror, B is the owner's Mac reached through its public https name (in the 10063), C doesn't answer
  // the check, D answers with a server error (a tunnel whose vault is down).
  const blob = { sha256: H("e"), url: `${A}/${H("e")}`, servers: [A, B, C, D] }
  const asked = [], deleted = []
  const fetch = async (url, opt = {}) => {
    if (opt.method === "DELETE") { deleted.push(url); return res(200) }
    asked.push([url, opt.headers?.Accept])
    if (url === A) return { ...res(200), text: async () => "Welcome to a Blossom server" }
    if (url === B) return res(200, { name: "Haven", pubkey: ME })
    if (url === C) throw new TypeError("Failed to fetch")
    return res(502)
  }
  const r = await deleteBlob(blob, { ctx, fetch })
  assert.deepEqual(asked, [A, B, C, D].map(s => [s, "application/nostr+json"]))
  assert.deepEqual(deleted, [`${A}/${H("e")}`], "only the public mirror gets a DELETE")
  assert.deepEqual(r.map(x => [x.server, x.ok, !!x.kept]), [[A, true, false], [B, false, true], [C, false, false], [D, false, false]])
  assert.match(outcome(r, "Deleted"), /^Deleted on 1 of 3 servers\. c\.example: couldn't check it isn't your vault.* · d\.example: .* Skipped: b\.example \(your own vault\)\.$/)
  // Nothing is signed for a server that isn't sent a delete.
  signs.length = 0
  await deleteBlob({ ...blob, servers: [B] , url: `${B}/${H("e")}` }, { ctx, fetch })
  assert.equal(signs.filter(t => t.tags[0][1] === "delete").length, 0)
})
