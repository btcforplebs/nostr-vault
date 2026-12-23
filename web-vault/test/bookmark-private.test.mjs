// Private bookmarks (kind 10003's encrypted part): what each menu item writes, and that a signer whose answer is
// blank, failed or garbled never gets a list published with bookmarks missing. The apps' cases (Android
// BookmarkPrivateEditTest.kt, iPhone BookmarkPrivateEditTests.swift). Throwaway keys; nothing leaves this process.
import test from "node:test"
import assert from "node:assert/strict"
import { readFileSync } from "node:fs"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import * as nip04 from "nostr-tools/nip04"
import * as nip44 from "nostr-tools/nip44"
import { bookmarkSaving, bookmarksState, changeBookmark, loadBookmarks } from "../src/net/bookmarks.js"
import { CANNOT_OPEN, CANNOT_SEAL, CHANGE_DONE, MENU_ITEMS } from "../src/net/bookmark-edit.js"
import { entries } from "../src/net/bookmark-entries.js"
import { partTags } from "../src/net/private-list-part.js"

const id = n => String(n).padStart(64, "0"), e = (n, ...more) => ["e", id(n), ...more]
const NOTE = `e:${id(999)}`, note = e(999)
const now = () => Math.floor(Date.now() / 1000)
const CHANGES = Object.keys(CHANGE_DONE)

/** An account whose list has `tags` and `held` encrypted with `scheme`. `signer` replaces parts of its signer. */
async function account({ tags = [], held = null, scheme = "nip44", content, signer = {} } = {}) {
  const sk = generateSecretKey(), me = getPublicKey(sk), key = nip44.getConversationKey(sk, me)
  const real = {
    encrypt: async (_p, t) => nip44.encrypt(t, key), decrypt: async (_p, c) => nip44.decrypt(c, key),
    encrypt04: async (_p, t) => nip04.encrypt(sk, me, t), decrypt04: async (_p, c) => nip04.decrypt(sk, me, c),
  }
  const seal = t => (scheme === "nip04" ? real.encrypt04(me, t) : real.encrypt(me, t))
  const first = finalizeEvent({ kind: 10003, created_at: now() - 60, tags, content: content ?? (held ? await seal(JSON.stringify(held)) : "") }, sk)
  const lists = [first], asked = []
  const crypto = {}
  for (const f of Object.keys(real)) crypto[f] = async (...a) => { asked.push(f); return (signer[f] ?? real[f])(...a, asked.filter(x => x === f).length) }
  const ctx = { session: { pubkey: me, method: "local" }, signer: { crypto, signEvent: async t => { asked.push("sign"); return finalizeEvent(t, sk) } } }
  const opts = { latest: async () => ({ event: lists.at(-1), checked: true }), publish: async (c, kind, newTags, { previous, content: sealed }) => {
    const event = await c.signer.signEvent({ kind, tags: newTags, content: sealed ?? previous.content, created_at: previous.created_at + 1 })
    lists.push(event)
    return { event }
  } }
  const open = async ev => (ev.content ? JSON.parse(/\?iv=/.test(ev.content) ? await real.decrypt04(me, ev.content) : await real.decrypt(me, ev.content)) : [])
  return { me, ctx, opts, asked, lists, first, real, last: () => lists.at(-1), held: () => open(lists.at(-1)),
    change: (c, entry = NOTE) => changeBookmark(ctx, entry, c, opts) }
}
const fifty = Array.from({ length: 50 }, (_, i) => e(i + 1, i % 2 ? "wss://hint.example" : ""))
const refused = (p, words) => assert.rejects(p, err => err.message === words)

test("each item writes one list: this entry moves, everything else stays as it was, in both encryptions", async () => {
  const other = [["t", "keep"], e(1, "wss://a.example"), ["a", "30023:x:y"]], held = [["word", "é\"\\"], e(2), ["r", "https://x.example"]]
  for (const scheme of ["nip44", "nip04"]) {
    const cases = {
      add: [other, held, [...other, note], held],
      remove: [[note, ...other, note], held, other, held],
      makePrivate: [[...other, e(999, "wss://hint.example")], held, other, [...held, e(999, "wss://hint.example")]],
      makePublic: [other, [e(999, "wss://secret.example", "why I kept it"), ...held], [...other, note], held],
      removePrivate: [other, [note, ...held], other, held],
    }
    for (const [change, [tags, priv, newTags, newHeld]] of Object.entries(cases)) {
      const acc = await account({ tags, held: priv, scheme })
      assert.equal(await acc.change(change), true, `${scheme} ${change}`)
      assert.equal(acc.lists.length, 2); assert.equal(acc.asked.filter(x => x === "sign").length, 1)
      assert.deepEqual(acc.last().tags, newTags, `${scheme} ${change}`)
      assert.deepEqual(await acc.held(), newHeld, `${scheme} ${change}`)
      assert.equal(/\?iv=/.test(acc.last().content), scheme === "nip04")
      if (newHeld === priv) assert.equal(acc.last().content, acc.first.content, "an untouched private part goes back byte for byte")
    }
  }
})

test("the first private bookmark starts a NIP-44 part; taking the last one out seals an empty list, not nothing", async () => {
  const acc = await account()
  await acc.change("makePrivate")
  assert.deepEqual(acc.last().tags, []); assert.deepEqual(await acc.held(), [note])
  assert.ok(!acc.last().content.includes(id(999)) && !acc.last().content.includes("?iv="))
  await acc.change("removePrivate")
  assert.ok(acc.last().content); assert.deepEqual(await acc.held(), [])
})

test("50 private bookmarks: a blank, failed or garbled decrypt publishes nothing, whatever the item", async () => {
  const answers = { blank: () => "", spaces: () => " \n", nothing: () => undefined, "error text": () => "error: user rejected", garbage: () => "\u0000\u0007{]", object: () => '{"e":"x"}',
    "a number in a tag": () => '[["e",1]]', "not tags": () => '["e"]', throws: () => { throw new Error("denied") } }
  for (const scheme of ["nip44", "nip04"]) for (const [what, answer] of Object.entries(answers)) for (const change of CHANGES.filter(c => c !== "remove")) {
    // Only the first answer is bad: sealed again and opened after, the new part would look fine with all 50 gone.
    const f = scheme === "nip04" ? "decrypt04" : "decrypt"
    let acc
    acc = await account({ held: fifty, scheme, signer: { [f]: (p, c, nth) => (nth === 1 ? answer() : acc.real[f](p, c)) } })
    await refused(acc.change(change), CANNOT_OPEN)
    assert.equal(acc.lists.length, 1, `${scheme} ${what} ${change}`); assert.ok(!acc.asked.includes("sign"))
  }
})

test("50 private bookmarks: an encrypt that is blank, an error text, plain text or another list publishes nothing", async () => {
  for (const scheme of ["nip44", "nip04"]) {
    const f = scheme === "nip04" ? "encrypt04" : "encrypt", other = scheme === "nip04" ? "encrypt" : "encrypt04"
    const answers = { blank: () => "", nothing: () => undefined, "error text": () => "error: user rejected", echoed: (_p, t) => t, throws: () => { throw new Error("denied") },
      "another list": (acc, p) => acc.real[f](p, "[]"), "the other encryption": (acc, p, t) => acc.real[other](p, t) }
    for (const [what, answer] of Object.entries(answers)) for (const change of ["makePrivate", "removePrivate", "makePublic"]) {
      let acc
      acc = await account({ held: change === "makePrivate" ? fifty : [...fifty, note], scheme,
        signer: { [f]: (p, t) => (answer.length === 2 && what !== "echoed" || answer.length === 3 ? answer(acc, p, t) : answer(p, t)) } })
      await refused(acc.change(change), CANNOT_SEAL)
      assert.equal(acc.lists.length, 1, `${scheme} ${what} ${change}`)
    }
  }
})

test("a signer that hands every text back as it came: the bookmark would be readable by everyone, so nothing goes out", async () => {
  const echo = async (_p, t) => t
  const acc = await account({ signer: { encrypt: echo, decrypt: echo } })
  await refused(acc.change("makePrivate"), CANNOT_SEAL)
  assert.equal(acc.lists.length, 1)
})

test("a plain Bookmark never shows a private one, and is refused while the private part can't be looked at; Remove needs no look", async () => {
  const acc = await account({ held: [note] })
  assert.equal(await acc.change("add"), false)
  assert.equal(acc.lists.length, 1)
  const shut = await account({ tags: [note], content: "unreadable" })
  await refused(shut.change("add", `e:${id(5)}`), CANNOT_OPEN)
  assert.equal(await shut.change("remove"), true)
  assert.deepEqual(shut.last().tags, []); assert.equal(shut.last().content, "unreadable")
  assert.ok(!shut.asked.includes("encrypt"))
})

test("a list that already says so is not signed again", async () => {
  for (const [change, first] of [["add", { tags: [note] }], ["remove", {}], ["makePrivate", { held: [note] }], ["removePrivate", { held: [e(1)] }], ["makePublic", { tags: [note], held: [e(1)] }]]) {
    const acc = await account(first)
    assert.equal(await acc.change(change), true); assert.equal(acc.lists.length, 1, change)
  }
})

test("changes run one after another, and never build on a list older than the last one saved here", async () => {
  const acc = await account({ held: [e(1)] })
  const [a, b, c] = [2, 3, 4].map(n => `e:${id(n)}`)
  await Promise.all([acc.change("makePrivate", a), acc.change("add", b), acc.change("makePrivate", c)])
  assert.deepEqual(entries(await acc.held()).sort(), [`e:${id(1)}`, a, c].sort()); assert.deepEqual(entries(acc.last().tags), [b])
  // The relays still give the first copy: the next change keeps all three.
  acc.opts.latest = async () => ({ event: acc.first, checked: true })
  await acc.change("makePublic", a)
  assert.deepEqual(entries(acc.last().tags).sort(), [a, b].sort()); assert.deepEqual(entries(await acc.held()).sort(), [`e:${id(1)}`, c].sort())
})

test("a list the relays couldn't confirm: nothing is asked of the signer, nothing goes out", async () => {
  const acc = await account({ held: [note] })
  acc.opts.latest = async () => ({ event: acc.first, checked: false })
  await assert.rejects(acc.change("makePublic"), /your relays didn't answer/)
  assert.deepEqual(acc.asked, []); assert.equal(acc.lists.length, 1)
})

test("the page's copy: a private part that won't open is said, not shown as empty, and is tried again when asked", async () => {
  let away = true, acc
  acc = await account({ tags: [e(1)], held: [note], signer: { decrypt: (p, c) => (away ? "" : acc.real.decrypt(p, c)) } })
  let s = await loadBookmarks(acc.ctx, acc.opts)
  assert.equal(s.privateSet.size, 0); assert.match(s.privateNote, /wasn't a list/)
  away = false
  s = await loadBookmarks(acc.ctx, acc.opts)
  assert.ok(s.privateNote, "not asked on its own")
  s = await loadBookmarks(acc.ctx, { ...acc.opts, retry: true })
  assert.equal(s.privateNote, ""); assert.ok(s.privateSet.has(NOTE))
  // A change shows at once in both parts, without asking the signer to open what it just sealed again.
  const before = acc.asked.filter(x => x === "decrypt").length, moving = acc.change("makePublic")
  assert.ok(bookmarkSaving(acc.ctx, NOTE)); await moving; assert.ok(!bookmarkSaving(acc.ctx, NOTE))
  s = bookmarksState()
  assert.equal(s.event.id, acc.last().id); assert.equal(s.privateSet.size, 0); assert.deepEqual(entries(s.event.tags), [NOTE, `e:${id(1)}`])
  assert.equal(acc.asked.filter(x => x === "decrypt").length, before + 2, "once to open, once to check the new one")
  // Known not to be private: a plain Bookmark doesn't ask the signer to open anything.
  acc.asked.length = 0
  await acc.change("add", `e:${id(7)}`)
  assert.deepEqual(acc.asked, ["sign"])
})

test("a part is a JSON array of string arrays; nothing at all isn't one", () => {
  assert.deepEqual(partTags("[]"), []); assert.deepEqual(partTags('[["e","x"],[]]'), [["e", "x"], []])
  for (const bad of ["", " ", undefined, null, "null", "{}", '"x"', '["e"]', '[["e",1]]', '[[["e"]]]']) assert.equal(partTags(bad), null, String(bad))
})

test("the items and the pills are the iPhone's, word for word and in its order", () => {
  const swift = f => readFileSync(new URL(`../../HavenApp/HavenApp/${f}`, import.meta.url), "utf8")
  const items = [...swift("Views/Bookmarks/BookmarkMenuItem.swift").matchAll(/item\("([^"]+)", "[^"]+", \.(\w+)\)/g)].map(m => [m[1], m[2]])
  assert.deepEqual([...MENU_ITEMS.add, ...MENU_ITEMS.remove, ...MENU_ITEMS.privately], items)
  const service = swift("Services/BookmarkService.swift")
  for (const [change, words] of Object.entries(CHANGE_DONE)) assert.match(service, new RegExp(`case \\.${change}: \\(icon, message\\) = \\("[^"]+", "${words}"\\)`))
  for (const words of [CANNOT_OPEN, CANNOT_SEAL, "Already bookmarked privately"]) assert.ok(service.includes(`"${words}"`), words)
  assert.ok(swift("Views/Bookmarks/BookmarksView.swift").includes("Only you can see these. They are encrypted in your bookmarks list."))
})
