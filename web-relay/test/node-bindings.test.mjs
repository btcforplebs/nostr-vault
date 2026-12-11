// FIPS Node bindings: a vault's device on FIPS Node is let in by the node key its mesh key bound (owners.js).
import { test } from "node:test"
import assert from "node:assert/strict"
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { npubEncode } from "nostr-tools/nip19"
import { NODE_BINDING_KIND, NODE_BINDING_D, nodeOfBinding, boundNodes, ownersWithBoundNodes, isOwner } from "../src/fips/owners.js"
import { watchNodeBindings } from "../src/fips/node-bindings.js"

const keypair = () => { const sk = generateSecretKey(); return { sk, pk: getPublicKey(sk) } }
const now = () => Math.floor(Date.now() / 1000)
const bind = (mesh, nodePk, at = now(), tags) => finalizeEvent({
  kind: NODE_BINDING_KIND, created_at: at, content: "",
  tags: tags ?? [["d", NODE_BINDING_D], ["node", npubEncode(nodePk)]],
}, mesh.sk)

test("a binding signed by the vault's mesh key gives its node key; anything else gives nothing", () => {
  const mesh = keypair(), node = keypair(), other = keypair()
  assert.equal(nodeOfBinding(bind(mesh, node.pk), mesh.pk), node.pk)
  const tampered = { ...bind(mesh, node.pk), tags: [["d", NODE_BINDING_D], ["node", npubEncode(other.pk)]] }
  assert.equal(nodeOfBinding(tampered, mesh.pk), undefined, "tampered")
  assert.equal(nodeOfBinding(bind(other, node.pk), mesh.pk), undefined, "signed by another key")
  assert.equal(nodeOfBinding(bind(mesh, mesh.pk), mesh.pk), undefined, "binds itself")
  assert.equal(nodeOfBinding(bind(mesh, node.pk, now() + 3600), mesh.pk), undefined, "from the future")
  assert.equal(nodeOfBinding(bind(mesh, node.pk, now(), [["d", "x"], ["node", npubEncode(node.pk)]]), mesh.pk), undefined, "wrong d")
  assert.equal(nodeOfBinding(bind(mesh, node.pk, now(), [["d", NODE_BINDING_D], ["node", node.pk]]), mesh.pk), undefined, "hex node")
  assert.equal(nodeOfBinding(bind(mesh, node.pk, now(), [["d", NODE_BINDING_D], ["node", npubEncode(node.pk)], ["node", npubEncode(other.pk)]]), mesh.pk), undefined, "two nodes")
})

test("mixed pair: the owner's FIPS Node key is let in as the owner, a stranger is not", () => {
  const vault = keypair(), node = keypair(), stranger = keypair()
  const owners = new Set([vault.pk])
  const allowed = ownersWithBoundNodes(owners, [bind(vault, node.pk), bind(stranger, keypair().pk)])
  assert.ok(isOwner(allowed, node.pk) && isOwner(allowed, "02" + node.pk) && isOwner(allowed, vault.pk))
  assert.ok(!isOwner(allowed, stranger.pk))
  assert.equal(allowed.size, 2, "a stranger's binding adds nothing")
})

test("re-binding: the newest binding wins, the old node is out", () => {
  const vault = keypair(), oldNode = keypair(), newNode = keypair()
  const owners = new Set([vault.pk])
  const t = now() - 100
  const nodes = boundNodes(owners, [bind(vault, newNode.pk, t + 50), bind(vault, oldNode.pk, t)])
  assert.deepEqual([...nodes], [[newNode.pk, vault.pk]])
})

test("a node claimed by two owners, an owner's own key or the account counts for nobody", () => {
  const a = keypair(), b = keypair(), shared = keypair(), account = keypair()
  const owners = new Set([a.pk, b.pk])
  assert.equal(boundNodes(owners, [bind(a, shared.pk), bind(b, shared.pk)]).size, 0)
  assert.equal(boundNodes(owners, [bind(a, b.pk)]).size, 0)
  assert.equal(boundNodes(owners, [bind(a, account.pk)], { account: account.pk }).size, 0)
})

test("watchNodeBindings asks for the owners' bindings and reports the grown set", () => {
  const vault = keypair(), node = keypair()
  let filter, handlers, changes = []
  const pool = { subscribeMany: (_r, f, h) => { filter = f; handlers = h; return { close() {} } } }
  const w = watchNodeBindings({ owners: new Set([vault.pk]), pool, onChange: a => changes.push(a) })
  assert.deepEqual(filter, { kinds: [NODE_BINDING_KIND], authors: [vault.pk], "#d": [NODE_BINDING_D] })
  assert.deepEqual([...w.allowed()], [vault.pk])
  handlers.onevent(bind(vault, node.pk))
  assert.ok(w.allowed().has(node.pk))
  assert.equal(changes.length, 1)
  handlers.onevent(bind(vault, node.pk)) // a relay's duplicate
  assert.equal(changes.length, 1)
})
