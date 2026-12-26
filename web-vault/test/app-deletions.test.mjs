// Every deletion by id hands its signer the whole events it deletes, so the Linux app can see they are yours and what
// they are instead of asking about each (src/signer/APP_SIGNER.md, `deleted`). Throwaway keys, no relay reached.
import "./support/no-network.mjs"
import test, { afterEach, beforeEach } from "node:test"
import assert from "node:assert/strict"
import { finalizeEvent, generateSecretKey, getPublicKey } from "nostr-tools/pure"
import { standInApp } from "./support/app-signer.mjs"
import { setAppChannel } from "../src/signer/app-channel.js"
import { appSigner } from "../src/signer/app.js"
import { pool } from "../src/net/pool.js"
import { act, actionState, deleteNote, loadSent, reactionTemplate, unlike } from "../src/net/actions.js"
import { setInboxLookup } from "../src/net/inbox-targets.js"
setInboxLookup(async () => new Map())

const sk = generateSecretKey(), me = getPublicKey(sk), author = generateSecretKey()
const at = Math.floor(Date.now() / 1000)
let n = 0, app
const note = (by = author) => finalizeEvent({ kind: 1, created_at: at - 60, tags: [], content: `note ${++n}` }, by)
const four = ({ kind, created_at, tags, content }) => ({ kind, created_at, tags, content })
const deletions = () => app.asked.filter(q => q.op === "sign" && q.event.kind === 5)

beforeEach(t => {
  app = standInApp({ keys: [sk] })
  globalThis.location = { hostname: "127.0.0.1", hash: "" }
})
afterEach(() => { setAppChannel(null); delete globalThis.location })

function ctxFor(kept = []) {
  return {
    session: { method: "app", pubkey: me }, signer: appSigner(me),
    account: { relays: { read: ["wss://r.example"], write: ["wss://r.example"] } },
    vault: { feed: { query: async () => [] }, outbox: { event: async ev => { kept.push(ev); return { ok: true, message: "" } },
      query: async f => kept.filter(e => f.kinds?.includes(e.kind) && (!f["#e"] || e.tags.some(t => t[0] === "e" && f["#e"].includes(t[1])))) } },
  }
}
const relays = t => t.mock.method(pool, "publish", urls => urls.map(() => Promise.resolve("")))

test("undoing a like just made", async t => {
  relays(t)
  const c = ctxFor(), post = note()
  await act(c, "like", post, "🔥")
  await unlike(c, post)
  assert.equal(deletions().length, 1)
  assert.equal(deletions()[0].deleted[0].kind, 7); assert.equal(deletions()[0].deleted[0].content, "🔥")
  assert.equal(actionState(post.id).like, undefined)
})

test("undoing a like from before a reload, kept in the vault", async t => {
  relays(t)
  const post = note(), like = finalizeEvent(reactionTemplate(post), sk), c = ctxFor([like])
  await loadSent(c, post.id)
  await unlike(c, post)
  assert.deepEqual(deletions().map(q => q.deleted), [[four(like)]])
})

test("undoing a like made elsewhere: it is fetched first; each deletion carries its own like", async t => {
  relays(t)
  const post = note(), likes = ["+", "❤️"].map(content => finalizeEvent({ ...reactionTemplate(post), content }, sk))
  t.mock.method(pool, "querySync", async () => likes)
  await unlike(ctxFor(), post)
  assert.deepEqual(deletions().map(q => q.deleted), likes.map(l => [four(l)]))
  assert.deepEqual(deletions().map(q => q.event.tags[0][1]), likes.map(l => l.id))
})

test("deleting your own post", async t => {
  relays(t)
  const mine = note(sk)
  await deleteNote(ctxFor(), mine)
  assert.deepEqual(deletions().map(q => q.deleted), [[four(mine)]])
})
