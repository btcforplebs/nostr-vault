// Muted words and blocked people on the notes a card pulls in around another, which the feed's own filter never sees
// (muted-words check 12-07 §3-§4): a thread's root, a reply's parent, a quote and a repost's note. Also the list
// itself: its public words apply before the private part opens (§3E), and the tab coming back asks for it again (§3D).
// preact/hooks is stubbed as in vault-notes-gate-hooks (state is its first value, effects don't run).
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"

const HOOKS = "data:text/javascript," + encodeURIComponent(`
  export const useState = i => [typeof i === "function" ? i() : i, () => {}]
  export const useEffect = () => {}, useLayoutEffect = () => {}, useContext = () => undefined
  export const useRef = v => ({ current: v ?? null }), useMemo = f => f(), useCallback = f => f
  export const useReducer = (r, i) => [i, () => {}]`)
registerHooks({
  resolve(spec, context, next) {
    if (spec === "preact/hooks" && context.parentURL?.includes("/src/")) return { url: HOOKS, shortCircuit: true }
    return next(spec, context)
  },
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const blocks = await import("../src/net/blocks.js")
const { hiddenWhy, muteSet, loadBlocks, getBlocks, resetBlocks, recheckBlocks, RECHECK_MS } = blocks
const { HiddenPost, hiddenText, repostHiddenText } = await import("../src/components/HiddenPost.jsx")
const { FeedThreadCard } = await import("../src/components/FeedThreadCard.jsx")
const { FeedRows } = await import("../src/components/FeedRows.jsx")
const { ParentPreview } = await import("../src/components/ParentPreview.jsx")
const { NoteCard } = await import("../src/components/NoteCard.jsx")
const { QuotedNote } = await import("../src/components/QuotedNote.jsx")
const { CondensedNote } = await import("../src/components/CondensedNote.jsx")
const { fetchQuote } = await import("../src/net/quotes.js")
const { buildThreads } = await import("../src/net/feed-layout.js")

// Throwaway keys; nothing here is sent anywhere.
const me = generateSecretKey(), ME = getPublicKey(me)
const ak = generateSecretKey(), AUTHOR = getPublicKey(ak)
const fk = generateSecretKey(), FRIEND = getPublicKey(fk)
const bk = generateSecretKey(), BAD = getPublicKey(bk)
const note = (sk, content, tags = [], created_at = 1000) => finalizeEvent({ kind: 1, created_at, content, tags }, sk)
const muted = note(ak, "Big news about Scruples today")
const plain = note(ak, "a plain note")
const tagged = note(ak, "look", [["t", "Spam"]])
const fromBad = note(bk, "nothing muted here")
const badWord = note(bk, "scruples again")
const replyTo = (root, content = "a follow's reply") => note(fk, content, [["e", root.id, "", "root"], ["p", root.pubkey]], 1100)
const words = muteSet([BAD], [["word", "scruples"], ["t", "spam"], ["e", "f".repeat(64)]])

function find(node, pred, out = []) {
  if (!node || typeof node !== "object") return out
  if (Array.isArray(node)) { for (const n of node) find(n, pred, out); return out }
  if (typeof pred === "object" ? pred.match(node) : node.type === pred) out.push(node)
  find(node.props?.children, pred, out)
  return out
}
const where = match => ({ match }) // find by a test on the node, not by component type

test("hiddenWhy names what hid a pulled-in note; a blocked person's note is 'blocked' even when it has a muted word", () => {
  assert.equal(hiddenWhy(muted, words), "word")
  assert.equal(hiddenWhy(tagged, words), "hashtag")
  assert.equal(hiddenWhy(note(ak, "in a muted thread", [["e", "f".repeat(64), "", "root"]]), words), "thread")
  assert.equal(hiddenWhy(fromBad, words), "blocked")
  assert.equal(hiddenWhy(badWord, words), "blocked")
  assert.equal(hiddenWhy(plain, words), null)
  assert.equal(hiddenWhy(muted, muteSet()), null)
  assert.equal(hiddenWhy(undefined, words), null)
  // Whole words only, as before (Logen 11-27): "scruple" doesn't hide "scruples".
  assert.equal(hiddenWhy(muted, muteSet([], [["word", "scruple"]])), null)
  // A repost is judged on the note it carries.
  const repost = finalizeEvent({ kind: 6, created_at: 1200, content: JSON.stringify(muted), tags: [["e", muted.id], ["p", AUTHOR]] }, fk)
  assert.equal(hiddenWhy(repost, words), "word")
})

test("the placeholders say what hid it; a repost of a muted note no longer says 'someone you blocked'", () => {
  assert.equal(hiddenText("word"), "Hidden: muted word")
  assert.equal(hiddenText("word", { quote: true }), "Quote hidden (muted word)")
  assert.equal(hiddenText("blocked", { quote: true }), "Quote from someone you blocked")
  assert.equal(repostHiddenText("word"), "Hidden: muted word")
  assert.equal(repostHiddenText("blocked"), "Repost of someone you blocked")
  assert.equal(repostHiddenText(null), "Repost of someone you blocked")
  const withShow = HiddenPost({ why: "word", onShow: () => {} })
  assert.equal(find(withShow, "button").length, 1, "a muted note offers Show")
  assert.equal(find(HiddenPost({ why: "blocked", onShow: () => {} }), "button").length, 0, "a blocked person's never does")
})

test("thread card: a muted root is a 'Post hidden' line with Show, and its replies still read", () => {
  const reply = replyTo(muted)
  const [thread] = buildThreads([muted, reply])
  const card = FeedThreadCard({ thread, rootHidden: "word", openId: null, setOpenId: () => {} })
  const [ph] = find(card, HiddenPost)
  assert.ok(ph, "placeholder drawn")
  assert.equal(ph.props.why, "word")
  assert.equal(typeof ph.props.onShow, "function")
  const lines = find(card, CondensedNote).map(n => n.props.event.id)
  assert.deepEqual(lines, [reply.id], "the root's text isn't drawn; the reply is")
})

test("thread card: a blocked person's root gets no line, its direct replies go with it, and Open thread goes to what's left", () => {
  const direct = replyTo(fromBad)
  const deeper = note(fk, "an answer to the follow", [["e", fromBad.id, "", "root"], ["e", direct.id, "", "reply"]], 1200)
  const [thread] = buildThreads([fromBad, direct, deeper])
  const card = FeedThreadCard({ thread, rootHidden: "blocked", openId: null, setOpenId: () => {} })
  assert.equal(find(card, HiddenPost).length, 0)
  assert.equal(find(card, where(n => n.props?.class?.includes?.("thread-missing"))).length, 0, "no 'Loading the start…' either")
  assert.deepEqual(find(card, CondensedNote).map(n => n.props.event.id), [deeper.id], "a reply to the blocked root is hidden as the feed hides one")
  const [link] = find(card, where(n => n.props?.class === "thread-open-link"))
  assert.equal(link.props.href, `#/thread/${deeper.id}`)
  // Only direct replies: nothing is left, so no card at all.
  const [only] = buildThreads([fromBad, direct])
  assert.equal(FeedThreadCard({ thread: only, rootHidden: "blocked", openId: null, setOpenId: () => {} }), null)
  // A muted root keeps its direct replies (they are a follow's own words).
  assert.equal(find(FeedThreadCard({ thread: only, rootHidden: "word", openId: null, setOpenId: () => {} }), CondensedNote).length, 1)
})

test("thread card: a root nothing hides draws as before", () => {
  const reply = replyTo(plain)
  const [thread] = buildThreads([plain, reply])
  const card = FeedThreadCard({ thread, rootHidden: null, openId: null, setOpenId: () => {} })
  assert.deepEqual(find(card, CondensedNote).map(n => n.props.event.id), [plain.id, reply.id])
  assert.equal(find(card, HiddenPost).length, 0)
})

// The block list as the screens read it (getBlocks), loaded from a fake Haven outbox; no relay is asked.
function fakeVault(seed = []) {
  const evs = [...seed]
  return { outbox: {
    query: async f => evs.filter(e => f.kinds.includes(e.kind) && f.authors.includes(e.pubkey)),
    event: async ev => { if (evs.some(e => e.id === ev.id)) return { ok: false, message: "duplicate: have it" }; evs.push(ev); return { ok: true, message: "" } },
  } }
}
const listOf = (tags, content = "", created_at = 100) => finalizeEvent({ kind: 10000, created_at, tags, content }, me)
const session = { pubkey: ME, method: "readonly" }
async function useList(tags) {
  resetBlocks()
  await loadBlocks({ vault: fakeVault([listOf(tags)]), session }, [], { opener: { reason: "test" } })
}

test("threaded Feed: a root is checked against the loaded list, wherever it came from", async () => {
  await useList([["word", "scruples"], ["p", BAD]])
  const cards = notes => {
    const rows = FeedRows({ notes, layout: "threaded", fetchRoots: null })
    const [threads] = find(rows, where(n => n.type?.name === "Threads"))
    return find(threads.type(threads.props), where(n => n.props?.thread)).map(c => [c.props.thread.rootId, c.props.rootHidden])
  }
  // A root only a muted word hides is drawn through WordHidden (its own "Hidden: muted word" row with Show).
  assert.deepEqual(cards([muted, replyTo(muted)]), [[muted.id, null]])
  assert.deepEqual(cards([fromBad, replyTo(fromBad)]), [[fromBad.id, "blocked"]])
  assert.deepEqual(cards([plain, replyTo(plain)]), [[plain.id, null]])
})

test("WordHidden: a note only a muted word hides is the slim row with Show; Show reveals it for the page load", async () => {
  await useList([["word", "scruples"], ["p", BAD]])
  const { WordHidden } = await import("../src/components/WordHidden.jsx")
  const { forgetWordShown } = await import("../src/net/word-hidden.js")
  forgetWordShown()
  const card = { type: "div", props: {} }
  const row = WordHidden({ event: muted, children: card })
  assert.equal(row.type, HiddenPost)
  assert.equal(row.props.why, "word")
  assert.equal(hiddenText(row.props.why), "Hidden: muted word")
  assert.equal(WordHidden({ event: plain, children: card }), card)
  assert.equal(WordHidden({ event: note(bk, "scruples from a blocked person"), children: card }), card, "never offered: the feed gate drops it before here")
  row.props.onShow()
  assert.equal(WordHidden({ event: muted, children: card }), card)
  forgetWordShown()
})

test("a reply's parent preview and a quote card hide a muted note, worded for the word", async () => {
  await useList([["word", "scruples"], ["p", BAD]])
  for (const ev of [muted, fromBad, plain]) await fetchQuote({ type: "note", id: ev.id, relays: ["wss://relay.example"] }, { save: false, query: async () => [ev] })
  const [pp] = find(ParentPreview({ id: muted.id }), HiddenPost)
  assert.equal(pp?.props.why, "word")
  assert.equal(find(ParentPreview({ id: plain.id }), HiddenPost).length, 0)
  const [q] = find(QuotedNote({ q: { type: "note", id: muted.id, relays: [] }, short: "note1…" }), HiddenPost)
  assert.equal(q?.props.why, "word")
  assert.equal(q.props.quote, true)
  assert.equal(hiddenText(q.props.why, { quote: true }), "Quote hidden (muted word)")
  const [qb] = find(QuotedNote({ q: { type: "note", id: fromBad.id, relays: [] }, short: "note1…" }), HiddenPost)
  assert.equal(qb?.props.why, "blocked")
})

test("a reply whose fetched parent is a blocked person's isn't drawn at all; a muted parent's reply still is", async () => {
  await useList([["word", "scruples"], ["p", BAD]])
  for (const ev of [muted, fromBad]) await fetchQuote({ type: "note", id: ev.id, relays: [] }, { save: false, query: async () => [ev] })
  const gate = event => { const el = NoteCard({ event, showParent: true }); return el.type.name === "ParentNotBlocked" ? el.type(el.props) : el }
  assert.equal(gate(replyTo(fromBad)), null, "no 'Post from someone you blocked' line naming who it answers")
  assert.notEqual(gate(replyTo(muted)), null)
  assert.notEqual(NoteCard({ event: replyTo(fromBad) }), null, "not asked to show the parent: unchanged")
})

test("public words apply before the private part opens; the private part's entries join when it does", async () => {
  resetBlocks()
  let open
  const opener = { decrypt: () => new Promise(r => { open = r }) }
  const ev = listOf([["word", "scruples"]], "ciphertext")
  const done = loadBlocks({ vault: fakeVault([ev]), session: { pubkey: ME, method: "local" } }, [], { opener })
  for (let i = 0; i < 20 && !open; i++) await new Promise(r => setImmediate(r))
  assert.ok(open, "the private part is being opened")
  assert.deepEqual(getBlocks().blocked.words, ["scruples"], "the public word is in force while the bunker hasn't answered")
  assert.equal(getBlocks().privatePending, true)
  open(JSON.stringify([["word", "linux"], ["p", BAD]]))
  await done
  assert.deepEqual([...getBlocks().blocked.words].sort(), ["linux", "scruples"])
  assert.ok(getBlocks().blocked.has(BAD))
  assert.equal(getBlocks().privatePending, false)
})

test("a newer list keeps the private entries in force until its own private part opens", async () => {
  resetBlocks()
  const vault = fakeVault([listOf([["word", "old"]], "c1", 100)])
  await loadBlocks({ vault, session: { pubkey: ME, method: "local" } }, [], { opener: { decrypt: async () => JSON.stringify([["word", "secret"]]) } })
  assert.deepEqual([...getBlocks().blocked.words].sort(), ["old", "secret"])
  let open
  const newer = listOf([["word", "new"]], "c2", 200)
  const query = async () => [newer]
  const done = recheckBlocks({ vault, session: { pubkey: ME, method: "local" } }, ["wss://relay.example"], { opener: { decrypt: () => new Promise(r => { open = r }) }, query, now: () => Date.now() + RECHECK_MS })
  for (let i = 0; i < 20 && !open; i++) await new Promise(r => setImmediate(r))
  assert.deepEqual([...getBlocks().blocked.words].sort(), ["new", "secret"], "secret stays hidden in between")
  open(JSON.stringify([["word", "secret2"]]))
  await done
  assert.deepEqual([...getBlocks().blocked.words].sort(), ["new", "secret2"])
})

test("a private part that won't open keeps the private entries already in force, and says so", async () => {
  resetBlocks()
  const vault = fakeVault([listOf([["word", "old"]], "c1", 100)])
  const s = { pubkey: ME, method: "local" }
  await loadBlocks({ vault, session: s }, [], { opener: { decrypt: async () => JSON.stringify([["word", "secret"]]) } })
  const newer = listOf([["word", "new"]], "c2", 200)
  await recheckBlocks({ vault, session: s }, ["wss://relay.example"], { opener: { decrypt: async () => { throw new Error("the bunker didn't answer") } }, query: async () => [newer], now: () => Date.now() + RECHECK_MS })
  const b = getBlocks()
  assert.equal(b.eventId, newer.id)
  assert.deepEqual([...b.blocked.words].sort(), ["new", "secret"], "secret doesn't show again after a timeout")
  assert.equal(b.privateNote, "the bunker didn't answer")
  assert.equal(b.privateKept, true)
  assert.match(blocks.privateStatus(b), /couldn't be opened \(the bunker didn't answer\)/)
})

test("a late decrypt of a list that lost the same-second tie doesn't replace the winner", async () => {
  resetBlocks()
  const s = { pubkey: ME, method: "local" }
  const [x, y] = [listOf([["word", "x"]], "cx", 300), listOf([["word", "y"]], "cy", 300)].sort((p, q) => (p.id < q.id ? -1 : 1))
  // y (the higher id) is opened slowly; x (the tie's winner, newestBlockList) lands meanwhile.
  let open
  const slow = loadBlocks({ vault: fakeVault([y]), session: s }, [], { opener: { decrypt: () => new Promise(r => { open = r }) } })
  for (let i = 0; i < 20 && !open; i++) await new Promise(r => setImmediate(r))
  assert.equal(blocks.privateStatus(getBlocks()), "Opening the private part of your newest list. These are the entries from before it.")
  await blocks.showBlockList({ session: s, signer: { crypto: { decrypt: async () => "[]", decrypt04: async () => "[]" } } }, x)
  assert.equal(getBlocks().eventId, x.id)
  open("[]")
  await slow
  assert.equal(getBlocks().eventId, x.id, "the winner stays")
  assert.deepEqual(getBlocks().blocked.words, blocks.muteEntries(x.tags).words)
})

test("a newer list whose private part this signer can't open at all still keeps the private entries in force", async () => {
  resetBlocks()
  const vault = fakeVault([listOf([["word", "old"]], "c1", 100)])
  const s = { pubkey: ME, method: "local" }
  await loadBlocks({ vault, session: s }, [], { opener: { decrypt: async () => JSON.stringify([["word", "secret"]]) } })
  await recheckBlocks({ vault, session: s }, ["wss://relay.example"], { opener: { reason: "your Nostr extension isn't there" }, query: async () => [listOf([["word", "new"]], "c2", 200)], now: () => Date.now() + RECHECK_MS })
  assert.deepEqual([...getBlocks().blocked.words].sort(), ["new", "secret"])
  assert.equal(getBlocks().privateKept, true)
})

test("signing out stops the tab-return check", async () => {
  resetBlocks()
  const vault = fakeVault([listOf([["word", "one"]], "", 100)])
  const s = { pubkey: ME, method: "readonly" }
  await loadBlocks({ vault, session: s }, [], { opener: { reason: "test" } })
  blocks.stopBlocks()
  assert.equal(recheckBlocks({ vault, session: s }, ["wss://relay.example"], { opener: { reason: "test" }, query: async () => [], now: () => Date.now() + 10 * RECHECK_MS }), null)
  assert.match(readFileSync(new URL("../main.jsx", import.meta.url), "utf8"), /logging = false\n\s+stopBlocks\(\)/, "signOut stops it before the wipe")
})

test("coming back to the tab asks for the list again, at most once per RECHECK_MS, never offline or for another account", async () => {
  resetBlocks()
  const vault = fakeVault([listOf([["word", "one"]], "", 100)])
  const s = { pubkey: ME, method: "readonly" }
  const opener = { reason: "test" }
  let asks = 0, served = []
  const query = async () => { asks++; return served }
  await loadBlocks({ vault, session: s }, ["wss://relay.example"], { opener, query })
  assert.equal(asks, 1)
  const t0 = Date.now()
  assert.equal(recheckBlocks({ vault, session: s }, ["wss://relay.example"], { opener, query, now: () => t0 }), null, "just loaded: not asked again")
  served = [listOf([["word", "one"], ["word", "two"]], "", 300)]
  await recheckBlocks({ vault, session: s }, ["wss://relay.example"], { opener, query, now: () => t0 + RECHECK_MS })
  assert.equal(asks, 2)
  assert.deepEqual([...getBlocks().blocked.words].sort(), ["one", "two"], "a word muted on another device arrives")
  assert.equal(recheckBlocks({ vault, session: s }, ["wss://relay.example"], { opener, query, now: () => t0 + RECHECK_MS + 1000 }), null, "throttled")
  assert.equal(recheckBlocks({ vault, session: { pubkey: FRIEND, method: "readonly" } }, [], { opener, query, now: () => t0 + 10 * RECHECK_MS }), null, "not loaded for that account")
  const online = Object.getOwnPropertyDescriptor(globalThis, "navigator")
  Object.defineProperty(globalThis, "navigator", { value: { onLine: false }, configurable: true })
  try { assert.equal(recheckBlocks({ vault, session: s }, [], { opener, query, now: () => t0 + 10 * RECHECK_MS }), null, "offline") }
  finally { if (online) Object.defineProperty(globalThis, "navigator", online); else delete globalThis.navigator }
  assert.equal(asks, 2)
})
