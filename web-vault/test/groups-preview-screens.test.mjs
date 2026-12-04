// One-tap join part 1: what a group page shows someone who isn't in the group, and which buttons it offers
// (components/GroupPreview.jsx), and the invite code riding on the page's address. Pure parts only.
import test from "node:test"
import assert from "node:assert/strict"
import { registerHooks } from "node:module"
import { readFileSync } from "node:fs"
import { fileURLToPath } from "node:url"
import { transformSync } from "rolldown/utils"
import { groupRef } from "../src/net/group-ref.js"

registerHooks({
  load(url, context, next) {
    if (url.endsWith(".css")) return { format: "module", source: "", shortCircuit: true }
    if (!url.endsWith(".jsx")) return next(url, context)
    const path = fileURLToPath(url)
    const { code, errors } = transformSync(path, readFileSync(path, "utf8"), { jsx: { runtime: "automatic", importSource: "preact" } })
    if (errors.length) throw new Error(errors.map(e => e.message).join("\n"))
    return { format: "module", source: code, shortCircuit: true }
  },
})
const { previewFacts, previewActions, FOLLOW_FACES } = await import("../src/components/GroupPreview.jsx")
const { inviteCodeOf } = await import("../src/screens/GroupChatScreen.jsx")

const ref = groupRef("wss://groups.example.com", "club").ref
const pk = n => String(n).repeat(64).slice(0, 64)

test("facts: name, about, open/closed/unknown, member count or hidden, and up to 3 follows who are in it", () => {
  const st = { metadataLoaded: true, info: { name: "Club", about: "hi", picture: "", isClosed: true, isPrivate: true }, members: [1, 2, 3, 4, 5].map(n => ({ pubkey: pk(n) })) }
  const f = previewFacts(st, ref, [pk(1), pk(2), pk(3), pk(4), pk(9)])
  assert.equal(f.name, "Club"); assert.equal(f.kind, "closed"); assert.ok(f.isPrivate)
  assert.equal(f.members, 5)
  assert.equal(f.followCount, 4)
  assert.equal(f.follows.length, FOLLOW_FACES)
  assert.ok(!f.follows.includes(pk(9)), "someone you follow who isn't in it isn't shown")
  assert.equal(previewFacts({ ...st, info: { ...st.info, isClosed: false } }, ref).kind, "open")
  const hidden = previewFacts({ metadataLoaded: true, info: null, members: null }, ref)
  assert.deepEqual([hidden.kind, hidden.members, hidden.name, hidden.loading], ["unknown", null, "club", false])
  assert.ok(previewFacts(undefined, ref).loading)
})

test("actions: open = Join; closed or unknown = Join with code + Request; waiting = Cancel only; read-only = none", () => {
  assert.deepEqual(previewActions({ kind: "open", canSign: true }), { join: true, code: false, request: false })
  assert.deepEqual(previewActions({ kind: "closed", canSign: true }), { join: false, code: true, request: true })
  assert.deepEqual(previewActions({ kind: "unknown", canSign: true }), { join: false, code: true, request: true })
  assert.ok(previewActions({ kind: "closed", canSign: true, requested: true }).waiting)
  assert.ok(!previewActions({ kind: "closed", canSign: true, requested: true }).request, "no second request while one waits")
  assert.ok(previewActions({ kind: "open", canSign: false }).readOnly)
  assert.ok(!previewActions({ kind: "open", canSign: false }).join)
})

test("the invite code comes from the address, on a phone and beside Messages", () => {
  assert.equal(inviteCodeOf("#/group/wss%3A%2F%2Fg.example.com'club?code=k3y"), "k3y")
  assert.equal(inviteCodeOf("#/messages?group=wss%3A%2F%2Fg.example.com'club&code=k3y"), "k3y")
  assert.equal(inviteCodeOf("#/group/x"), "")
})
