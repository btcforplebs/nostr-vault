// A signer's bad answer never damages a private list: block list and muted words (kind 10000), groups (10009) and
// Recover a List's merge. An encrypt that is blank, an error text, cut off, another list, another encryption or the
// text itself signs and sends nothing, and an unusable decrypt is never taken for a shorter list (Tron, PR 4199 review
// point 5). Throwaway keys; relays, vault and signer are in this process, so nothing leaves it.
import test from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import * as nip04 from "nostr-tools/nip04"
import { resetBlocks, setBlock } from "../src/net/blocks.js"
import { setMutedWord } from "../src/net/muted-words.js"
import { groupStore, writeGroupList } from "../src/net/groups-list.js"
import { saveMerged } from "../src/net/list-merge-save.js"

const RELAYS = ["wss://one.example", "wss://two.example"], R = "wss://groups.example.com"
const now = () => Math.floor(Date.now() / 1000), pk = () => getPublicKey(generateSecretKey())
const ref = id => ({ relay: R, id })
const NEW = pk(), PUBLIC = pk(), HELD = Array.from({ length: 50 }, pk)
const PEOPLE = [...HELD.map(p => ["p", p]), ["word", "spoiler"]]
const GROUPS = Array.from({ length: 50 }, (_, i) => ["group", `g${i}`, R])

/** An account holding one list; `answers` replace its signer's crypto calls. */
function account(kind, { tags = [], held = [], scheme = "nip44", answers = {} } = {}) {
  const sk = generateSecretKey(), me = getPublicKey(sk), key = nip44.getConversationKey(sk, me)
  const real = { encrypt: t => nip44.encrypt(t, key), decrypt: c => nip44.decrypt(c, key), encrypt04: t => nip04.encrypt(sk, me, t), decrypt04: c => nip04.decrypt(sk, me, c) }
  const content = held.length ? real[scheme === "nip04" ? "encrypt04" : "encrypt"](JSON.stringify(held)) : ""
  const base = finalizeEvent({ kind, created_at: now() - 60, tags, content }, sk)
  const relayList = finalizeEvent({ kind: 10002, created_at: now() - 60, tags: RELAYS.map(r => ["r", r]), content: "" }, sk)
  const signed = [], sent = [], stored = [base], crypto = {}
  for (const f of Object.keys(real)) crypto[f] = async (_peer, text) => (answers[f] ? answers[f](text, real) : real[f](text))
  const publish = (urls, ev) => { sent.push(ev); return urls.map(() => Promise.resolve("")) }
  return { me, base, signed, sent, real, publish,
    ctx: { session: { pubkey: me, method: "local" }, account: { relays: { read: RELAYS, write: RELAYS, listed: RELAYS } },
      signer: { crypto, signEvent: async t => { const e = finalizeEvent({ ...t }, sk); signed.push(e); return e } },
      vault: { outbox: { query: async f => stored.filter(e => f.kinds.includes(e.kind)), event: async e => { stored.push(e); return { ok: true, message: "" } } },
        lists: { query: async f => stored.filter(e => f.ids.includes(e.id)) } } },
    ask: async (_url, f) => ({ events: f.kinds.includes(10002) ? [relayList] : [base], answered: true }),
    open: ev => JSON.parse(/\?iv=/.test(ev.content) ? real.decrypt04(ev.content) : real.decrypt(ev.content)) }
}

const mute = (acc, f, arg, o) => { resetBlocks(); return f(acc.ctx, arg, { ...o, ask: acc.ask, publish: acc.publish }) }
const groups = (acc, edit, hidden) => {
  const store = groupStore({}, {}); edit(store)
  return writeGroupList({ ctx: acc.ctx, me: acc.me, published: acc.base, checked: true, store, hidden,
    publish: async (ctx, kind, tags, { content }) => { const event = await ctx.signer.signEvent({ kind, tags, content, created_at: now() }); acc.sent.push(event); return { event } } })
}
const merge = acc => saveMerged(acc.ctx, 10000, { base: acc.base, baseOpened: true, tags: [["p", PUBLIC]], privateTags: [...PEOPLE, ["p", NEW]],
  latest: async () => ({ event: acc.base, checked: true }), publish: acc.publish })

/** Every change that writes a private part: [the list, the change, the private part it must leave]. */
const CHANGES = {
  "private block": [10000, { held: PEOPLE }, a => mute(a, setBlock, NEW, { isPrivate: true }), [...PEOPLE, ["p", NEW]]],
  "first private block": [10000, {}, a => mute(a, setBlock, NEW, { isPrivate: true }), [["p", NEW]]],
  "private unblock": [10000, { held: PEOPLE }, a => mute(a, setBlock, HELD[0], { block: false }), PEOPLE.slice(1)],
  "private block made public": [10000, { held: PEOPLE }, a => mute(a, setBlock, HELD[0], { block: true }), PEOPLE.slice(1)],
  "private muted word": [10000, { held: PEOPLE }, a => mute(a, setMutedWord, "finale", {}), [...PEOPLE, ["word", "finale"]]],
  "word unmuted": [10000, { held: PEOPLE }, a => mute(a, setMutedWord, "spoiler", { mute: false }), PEOPLE.slice(0, -1)],
  "private group joined": [10009, { held: GROUPS }, a => groups(a, s => s.joined({ ref: ref("new"), name: "New" }), () => true), [...GROUPS, ["group", "new", R, "New"]]],
  "private group left": [10009, { held: GROUPS }, a => groups(a, s => s.left(ref("g0")), () => false), GROUPS.slice(1)],
  "public group gone private": [10009, { held: GROUPS, tags: [["group", "open", R]] }, a => groups(a, () => {}, r => r.id === "open"), [...GROUPS, ["group", "open", R]]],
  "merge": [10000, { held: PEOPLE, tags: [["p", PUBLIC]] }, merge, [...PEOPLE, ["p", NEW]]],
}
const BAD_ENCRYPT = {
  blank: () => "", spaces: () => " \n", nothing: () => undefined, "an error text": () => "error: user rejected", "the text back": t => t,
  "cut off": (t, real) => real.encrypt(t).slice(0, 80), "another list": (_t, real) => real.encrypt("[]"), "the other encryption": (t, real) => real.encrypt04(t),
  "an error": () => { throw new Error("denied") }, "an error that is only an object": () => { throw { message: "denied" } }, "an error that is only text": () => { throw "denied" },
}
const said = p => p.then(() => "saved", e => String(e.message))

for (const [name, [kind, list, change, after]] of Object.entries(CHANGES)) {
  test(`${name}: a good signer's answer is published and opens to every entry, also over a NIP-04 list`, async () => {
    for (const scheme of ["nip44", "nip04"]) {
      const acc = account(kind, { ...list, scheme })
      await change(acc)
      assert.equal(acc.sent.length, 1, scheme)
      assert.ok(!/\?iv=/.test(acc.sent[0].content), "written as NIP-44")
      assert.deepEqual(acc.open(acc.sent[0]), after, scheme)
    }
  })

  test(`${name}: a bad encrypt signs and sends nothing, and says nothing was changed`, async () => {
    for (const [what, encrypt] of Object.entries(BAD_ENCRYPT)) {
      const acc = account(kind, { ...list, answers: { encrypt } })
      assert.match(await said(change(acc)), /nothing was changed/i, what)
      assert.deepEqual([acc.signed.length, acc.sent.length], [0, 0], what)
    }
  })

  test(`${name}: a signer that hands every text back as it came never gets the entries sent in the open`, async () => {
    const acc = account(kind, { ...list, answers: { encrypt: t => t, decrypt: (c, real) => (c.startsWith("[") ? c : real.decrypt(c)) } })
    assert.match(await said(change(acc)), /nothing was changed/i)
    assert.deepEqual([acc.signed.length, acc.sent.length], [0, 0])
  })
}

test("an unusable decrypt is never taken for a shorter list", async () => {
  for (const name of ["private block", "private unblock", "private muted word", "word unmuted", "private group joined", "public group gone private"])
    for (const answer of ["", " ", "{}", "null", "[1]", '["p"]', '[["p",1]]', "error: denied"]) {
      const [kind, list, change] = CHANGES[name]
      const acc = account(kind, { ...list, answers: { decrypt: () => answer } })
      assert.match(await said(change(acc)), /couldn't be opened/, `${name} ${answer}`)
      assert.equal(acc.signed.length, 0, `${name} ${answer}`)
    }
})

test("the signer's own reason and marks are kept", async () => {
  const acc = account(10000, { held: PEOPLE, answers: { encrypt: () => { throw Object.assign(new Error("Your signer didn't answer."), { unreachable: true }) } } })
  await assert.rejects(CHANGES["private block"][2](acc), e => e.unreachable === true && /Couldn't block privately: .*\(Your signer didn't answer\), so nothing was changed\.$/.test(e.message))
})
