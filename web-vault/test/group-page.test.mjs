// The public group page (thread-page/group-page.js), nostrvault.app/g/…: the address, what it shows and trusts, its
// buttons, and its CSP. Throwaway keys, a fake relay query.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { groupFields, loadGroup, parseGroupTarget, renderGroup, renderGroupMissing, withRelayKey } from "../thread-page/group-page.js"
import { groupNaddr } from "../src/net/group-link.js"
import { groupRef } from "../src/net/group-ref.js"

const relaySk = generateSecretKey(), RELAY = getPublicKey(relaySk), stranger = generateSecretKey()
const ref = groupRef("wss://gang.nostrvault.app", "pals").ref
const na = groupNaddr(ref, RELAY)
const meta = (sk, name, extra = []) => finalizeEvent({ kind: 39000, created_at: 1_760_000_000, content: "", tags: [["d", "pals"], ["name", name], ["about", "We <3 pals"], ["picture", "https://img.example.com/p.jpg"], ...extra] }, sk)

test("the address: naddr (key known) or host'id, with or without encoding; a code only if it looks like one", () => {
  const t = parseGroupTarget(na, "k7m2")
  assert.deepEqual([t.ref, t.relayPk, t.code, t.relay], [ref, RELAY, "k7m2", "wss://gang.nostrvault.app"])
  assert.equal(parseGroupTarget("gang.nostrvault.app%27pals").relayPk, "")
  assert.deepEqual(parseGroupTarget("gang.nostrvault.app'pals").ref, ref)
  assert.equal(parseGroupTarget(na, "<script>").code, "")
  assert.equal(parseGroupTarget("npub1xyz"), null)
  assert.equal(parseGroupTarget("127.0.0.1'x"), null)
  assert.equal(parseGroupTarget("10.0.0.5'x").relay, null, "an IP literal is never dialled by the server")
})

test("trust: only the 39000 signed by the key the link names", () => {
  const t = parseGroupTarget(na)
  assert.equal(groupFields(meta(relaySk, "Pals"), t).name, "Pals")
  assert.equal(groupFields(meta(stranger, "Fake"), t), null)
  assert.equal(groupFields(meta(relaySk, "Pals"), parseGroupTarget("gang.nostrvault.app'pals")), null, "no key, nothing believed")
})

test("the read asks only the group's own relay, for the relay's 39000, and drops a stranger's", async () => {
  const asked = []
  const query = async (relays, filter) => { asked.push([relays, filter]); return [meta(stranger, "Fake"), meta(relaySk, "Pals")] }
  const ev = await loadGroup(parseGroupTarget(na), query)
  assert.equal(groupFields(ev, parseGroupTarget(na)).name, "Pals")
  assert.deepEqual(asked[0][0], ["wss://gang.nostrvault.app"])
  assert.deepEqual(asked[0][1].authors, [RELAY])
  assert.equal(await loadGroup(parseGroupTarget("gang.nostrvault.app'pals"), query), null)
  assert.equal(asked.length, 1, "no key: nothing read")
})

test("the page: name, about escaped, code, and three plain links; nothing that joins", () => {
  const html = renderGroup({ target: parseGroupTarget(na, "k7m2"), metadata: meta(relaySk, "Pals", [["closed"]]) })
  assert.match(html, /<h1>Pals<\/h1>/)
  assert.match(html, /We &lt;3 pals/)
  assert.match(html, /Closed group/)
  assert.match(html, /Invite code: <strong>k7m2<\/strong>/)
  assert.ok(html.includes(`href="nostrvault://group?ref=${na}&amp;code=k7m2"`))
  assert.ok(html.includes(`href="/vault/#/group/${encodeURIComponent("wss://gang.nostrvault.app'pals").replace("'", "&#39;")}?code=k7m2"`))
  assert.match(html, /og:image" content="https:\/\/img\.example\.com\/p\.jpg"/)
  assert.ok(!/<script/i.test(html), "no script")
  assert.match(html, /noindex/, "an invite page isn't indexed")
  const plain = renderGroup({ target: parseGroupTarget("gang.nostrvault.app'pals"), metadata: null })
  assert.match(plain, /<h1>pals<\/h1>/)
  assert.match(renderGroupMissing({ code: "x" }), /isn't a group link/)
})

test("the /g/ CSP: no script, connects to nothing; nginx proxies /g/ to the thread service", () => {
  const conf = readFileSync(new URL("../../website/nginx.conf", import.meta.url), "utf8")
  const csp = /~\^\/g\/\s+"([^"]+)"/.exec(conf)[1]
  const dir = name => csp.split(";").map(d => d.trim().split(/\s+/)).find(d => d[0] === name)?.slice(1)
  assert.deepEqual(dir("default-src"), ["'none'"])
  assert.equal(dir("script-src"), undefined)
  assert.match(conf, /location \^~ \/g\/ \{[\s\S]*?proxy_pass \$nv_thread;/)
})

test("host'id: the key comes from the relay's NIP-11 (self before pubkey), so the page believes its 39000", async () => {
  const OPERATOR = getPublicKey(stranger)
  const asked = []
  const nip11 = info => async (url, opts) => { asked.push([url, opts.headers.Accept]); return new Response(JSON.stringify(info), { headers: { "content-type": "application/nostr+json" } }) }
  const plain = parseGroupTarget("gang.nostrvault.app%27pals")
  const t = await withRelayKey(plain, nip11({ self: RELAY.toUpperCase(), pubkey: OPERATOR }))
  assert.deepEqual(asked[0], ["https://gang.nostrvault.app", "application/nostr+json"])
  assert.equal(t.relayPk, RELAY, "self, not the operator's pubkey")
  assert.equal(plain.relayPk, "", "the parsed target is left alone")
  assert.equal(groupFields(meta(relaySk, "Pals"), t).name, "Pals")
  assert.equal(groupFields(meta(stranger, "Fake"), t), null, "the operator's (or anyone else's) 39000 isn't believed")
  const html = renderGroup({ target: t, metadata: meta(relaySk, "Pals") })
  assert.match(html, /<h1>Pals<\/h1>/)
  assert.ok(html.includes(`og:url" content="https://nostrvault.app/g/${na}"`), "the page's own link becomes the naddr (no ' to cut)")
  assert.equal((await withRelayKey(plain, nip11({ pubkey: RELAY }))).relayPk, RELAY, "no self: pubkey")
  assert.equal((await withRelayKey(plain, nip11({ self: "nope" }))).relayPk, "")
  assert.equal((await withRelayKey(plain, async () => { throw new Error("down") })).relayPk, "", "no answer: no key")
  assert.equal((await withRelayKey(plain, async () => ({ ok: false, json: async () => ({ self: RELAY }) }))).relayPk, "", "an error page isn't believed")
  const n = asked.length
  assert.equal((await withRelayKey(parseGroupTarget(na), nip11({ self: OPERATOR }))).relayPk, RELAY, "the naddr's key wins; NIP-11 not asked")
  assert.equal(await withRelayKey(parseGroupTarget("10.0.0.5'x"), nip11({ self: RELAY })).then(x => x.relayPk), "", "an undialable relay isn't asked")
  assert.equal(asked.length, n)
})

test("a curly quote (phone smart punctuation) reads as the '; a link cut at the ' says so", () => {
  for (const q of ["%E2%80%99", "%E2%80%98", "%CA%BC", "%60", "’"]) assert.deepEqual(parseGroupTarget(`gang.nostrvault.app${q}pals`)?.ref, ref, q)
  assert.equal(parseGroupTarget("gang.nostrvault.app"), null)
  assert.match(renderGroupMissing({ code: "gang.nostrvault.app" }), /This group link was cut off[\s\S]*It stops at gang\.nostrvault\.app,/)
  assert.match(renderGroupMissing({ code: "npub1xyz" }), /isn't a group link/)
})
