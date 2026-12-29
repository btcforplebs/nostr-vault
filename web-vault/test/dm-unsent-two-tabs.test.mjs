// Two tabs with the same conversation open. The second tab is the app's own files loaded a second time, with boxes and
// messages of its own; only localStorage is shared, and a change to it is told to the pages as a browser does.
import "./support/no-network.mjs"
import "./support/screen.mjs"
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import * as nip44 from "nostr-tools/nip44"
import { saveSession } from "../src/session.js"

const listening = [] // storage listeners
globalThis.addEventListener = (t, f) => { if (t === "storage") listening.push(f) }
globalThis.removeEventListener = (t, f) => { const i = listening.indexOf(f); if (i >= 0) listening.splice(i, 1) }
const { setItem, removeItem } = localStorage
const tell = key => setTimeout(() => { for (const f of [...listening]) f({ key }) })
localStorage.setItem = (k, v) => { setItem(k, v); tell(k) }
localStorage.removeItem = k => { removeItem(k); tell(k) }

registerHooks({ resolve(spec, ctx, next) {
  const r = next(spec, ctx), tab = /\?tab=\d+$/.exec(ctx.parentURL ?? "")?.[0]
  return tab && r.url.includes("/web-vault/src/") && !r.url.includes("?") ? { ...r, url: r.url + tab } : r
} })
const load = async n => {
  const [{ keepUnsent, unsentKey }, drafts, dms] = await Promise.all(["dm-unsent", "chat-drafts", "dms"].map(f => import(`../src/net/${f}.js?tab=${n}`)))
  return { keepUnsent, unsentKey, ...drafts, ...dms }
}
const mods = [await load(1), await load(2)]
const pause = (ms = 80) => new Promise(r => setTimeout(r, ms))
const person = () => getPublicKey(generateSecretKey())
const taken = () => [Promise.resolve("")], refused = () => [Promise.reject(new Error("blocked: test"))]

function account() {
  const sk = generateSecretKey(), me = getPublicKey(sk), conv = pk => nip44.getConversationKey(sk, pk)
  const crypto = { encrypt: async (pk, t) => nip44.encrypt(t, conv(pk)), decrypt: async (pk, t) => nip44.decrypt(t, conv(pk)) }
  const route = { query: async () => [], event: async () => ({ ok: true }) }
  const ctx = { session: { pubkey: me, method: "nip46" }, signer: { method: "nip46", crypto, signEvent: async t => finalizeEvent(t, sk) }, vault: { outbox: route, inbox: route, feed: route, chat: route }, account: { follows: [], relays: { read: [], write: ["wss://w.example"], listed: [] } } }
  saveSession({ method: "nip46", pubkey: me })
  const used = new Set()
  return { me, kept: () => localStorage.getItem(mods[0].unsentKey(me)),
    /** Tab `n` opened (again): its memory is empty. */
    async tab(n) {
      const m = mods[n], key = p => { used.add(p); return m.chatDraftKey(me, "dm", p) }
      m.resetMessages(me)
      for (const p of used) m.putChatDraft(key(p), { text: "", tokens: {}, items: [], replying: null, status: "" })
      const keeper = m.keepUnsent(me, crypto, { writeAfter: 5 }); await keeper.ready
      return { type: (p, text) => m.putChatDraft(key(p), { text }), box: p => m.chatDraft(key(p)).text, close: () => keeper.stop(),
        /** As the screen sends: the box is emptied, then the message goes. */
        send: (p, text, publish = taken) => { m.putChatDraft(key(p), { text: "" }); return m.sendMessage(ctx, p, text, { crypto, query: async () => [], publish, wait: 2000 }) } }
    } }
}

test("sent in one tab: the other tab doesn't keep it as a draft, and it isn't there next time", async () => {
  const a = account(), p = person(), q = person(), one = await a.tab(0)
  one.type(p, "see you at six"); await pause()
  const two = await a.tab(1); assert.equal(two.box(p), "see you at six", "opened with the words not sent yet")
  await one.send(p, "see you at six"); await pause()
  assert.equal(two.box(p), "", "still in the other tab's box")
  two.type(q, "to someone else"); await pause(); one.close(); two.close()
  const next = await a.tab(0); assert.equal(next.box(p), ""); assert.equal(next.box(q), "to someone else"); next.close()
})

test("sent in the tab opened second: the first one's box is emptied too", async () => {
  const a = account(), p = person(), one = await a.tab(0)
  one.type(p, "hello"); await pause()
  const two = await a.tab(1); await two.send(p, "hello"); await pause()
  assert.equal(one.box(p), ""); assert.equal(a.kept(), null); one.close(); two.close()
})

test("still being sent as the other tab opens: once it's gone out, it leaves that tab's box", async () => {
  const a = account(), p = person(), one = await a.tab(0)
  let go
  const gate = new Promise(r => { go = r })
  const sending = one.send(p, "on its way", () => [gate]); sending.catch(() => {}); await pause()
  const two = await a.tab(1); assert.equal(two.box(p), "on its way")
  go(""); await sending; await pause()
  assert.equal(two.box(p), ""); assert.equal(a.kept(), null); one.close(); two.close()
})

test("changed in the other tab since: its words stay there, and are kept", async () => {
  const a = account(), p = person(), one = await a.tab(0)
  one.type(p, "hello"); await pause()
  const two = await a.tab(1); two.type(p, "hello, and one more thing")
  await one.send(p, "hello"); await pause()
  assert.equal(two.box(p), "hello, and one more thing"); one.close(); two.close()
  const next = await a.tab(0); assert.equal(next.box(p), "hello, and one more thing"); next.close()
})

test("not sent in one tab: writing in the other keeps it, once, beside its own words", async () => {
  const a = account(), p = person(), one = await a.tab(0), two = await a.tab(1)
  await assert.rejects(one.send(p, "lost one", refused)); await pause()
  assert.equal(two.box(p), "", "the tab that has it shows it")
  two.type(p, "typed here"); await pause(); one.close(); two.close()
  const next = await a.tab(0); assert.equal(next.box(p), "lost one\ntyped here")
  next.type(p, "typed here"); await pause(); next.close()
  const last = await a.tab(1); assert.equal(last.box(p), "typed here"); last.close()
})

test("a box one tab never had isn't filled in by the other's typing", async () => {
  const a = account(), p = person(), one = await a.tab(0), two = await a.tab(1)
  one.type(p, "private thought"); await pause()
  assert.equal(two.box(p), ""); one.close(); two.close()
})

test("each tab has words of its own for the same person: neither takes the other's", async () => {
  const a = account(), p = person(), one = await a.tab(0), two = await a.tab(1)
  one.type(p, "from one"); await pause(); two.type(p, "from two"); await pause()
  assert.equal(one.box(p), "from one"); assert.equal(two.box(p), "from two")
  await two.send(p, "from two"); await pause()
  assert.equal(one.box(p), "from one"); one.close(); two.close()
  const next = await a.tab(0); assert.equal(next.box(p), "from one"); next.close()
})

test("no room left to keep one tab's words: the other tab's box stays", async () => {
  const a = account(), p = person(), q = person(), one = await a.tab(0)
  one.type(p, "still here"); await pause()
  const two = await a.tab(1), set = localStorage.setItem
  localStorage.setItem = (k, v) => { if (v.length > 400) throw new Error("full"); set(k, v) }
  two.type(q, "too much"); await pause(); localStorage.setItem = set
  assert.equal(one.box(p), "still here"); assert.equal(two.box(p), "still here"); one.close(); two.close()
})
