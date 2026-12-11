// The owner set: the vaults allowed to open TCP/FIPS streams to this relay, by each vault's mesh address (the
// npub of its own per-install FIPS key, as the native apps show it). A mesh address is never a Nostr account.
// Stored as x-only pubkey hex. FIPS reports peers as 33-byte compressed keys, so compare with xOnly().
import { decode, npubEncode } from "nostr-tools/nip19"
import { verifyEvent } from "nostr-tools/pure"

const HEX64 = /^[0-9a-f]{64}$/
const HEX66 = /^0[23][0-9a-f]{64}$/

/** x-only hex for a peer key given as x-only hex, compressed hex, or npub. Undefined if it isn't one. */
export function xOnly(key) {
  const k = String(key ?? "").trim().toLowerCase()
  if (HEX64.test(k)) return k
  if (HEX66.test(k)) return k.slice(2)
  if (k.startsWith("npub1")) {
    try {
      const d = decode(k)
      return d.type === "npub" ? d.data : undefined
    } catch {
      return undefined
    }
  }
  return undefined
}

export const ACCOUNT_NOT_MESH = "That's your Nostr account, not a vault's mesh address. In Nostr Vault, open Mesh settings and copy the vault's own mesh address."

/**
 * Parse a comma/space/newline separated list of mesh addresses (npub-encoded or hex keys). Throws on any entry that
 * isn't a key, or that is `account` (the signed-in user's pubkey): a FIPS peer is never the person's identity.
 */
export function parseOwners(text, { account } = {}) {
  const out = new Set()
  for (const part of String(text).split(/[\s,]+/).filter(Boolean)) {
    const k = xOnly(part)
    if (!k) throw new Error(`not a mesh address: ${part.slice(0, 20)}`)
    if (account && k === account) throw new Error(ACCOUNT_NOT_MESH)
    out.add(k)
  }
  return out
}

export function isOwner(owners, peerKey) {
  const k = xOnly(peerKey)
  return k !== undefined && owners.has(k)
}

const OWNERS_ITEM = "fips-owners"

/**
 * The saved owner set, after applying a pairing link (nostrvault.app/relay/#owner=npub1...; a fragment never
 * reaches the server). Haven is configured with these at start, so call this before starting it.
 * A link only ever adds owners, and only once the person at this browser confirms each new one: anyone can
 * send a link, and an owner can write to this relay and gets dialed by it.
 * `account` (the signed-in user's pubkey, where there is one) is never an owner: it's dropped from what was saved
 * and refused from a link. `storage` is the page's own (src/page-storage.js).
 */
export function loadOwners({
  account,
  storage,
  log = () => {},
  confirm = msg => globalThis.confirm(msg),
  hash = location.hash,
  scrub = () => history.replaceState(null, "", location.pathname),
} = {}) {
  const saved = storage.getItem(OWNERS_ITEM) ?? ""
  let owners = new Set()
  try {
    owners = parseOwners(saved)
  } catch {}
  if (account && owners.delete(account)) {
    saveOwners(owners, storage)
    log("fips-owner-account-dropped")
  }
  const frag = new URLSearchParams(String(hash).slice(1)).get("owner")
  if (frag) {
    try {
      // One prompt per key: Haven's owner is the first saved key, so a batch prompt would let a link put a
      // stranger's key ahead of the reader's own and have both accepted with one OK.
      const fresh = [...parseOwners(frag, { account })].filter(k => !owners.has(k))
      const added = fresh.filter(k => confirm(`This link wants to let a vault reach this browser vault over the mesh. Its mesh address:\n\n  ${npubEncode(k)}\n\n` +
        "That vault can write to this browser vault and read everything on it. Only continue if this is your own vault."))
      if (added.length) {
        owners = new Set([...owners, ...added])
        saveOwners(owners, storage)
        log("fips-owner-paired", { offered: fresh.length, added: added.length, owners: owners.size })
      } else if (fresh.length) {
        log("fips-owner-declined", { offered: fresh.length })
      }
    } catch (e) {
      log("fips-owner-error", { err: String(e) })
    }
    scrub()
  }
  return owners
}

export function saveOwners(owners, storage) {
  storage.setItem(OWNERS_ITEM, [...owners].join(" "))
}

// The owner's Nostr account (a Haven author only, never an owner or a FIPS peer) is in owner-proof.js: it is
// only ever taken from an event it signed.

/**
 * Haven's start options from the owner set: the first owner is Haven's owner, the other owners, the owner's
 * account and `extra` (the page's test key) are whitelisted authors. No other key can post.
 */
export function havenAuthors({ owners, account, extra = [] }) {
  const [owner, ...rest] = [...owners]
  const whitelist = [...new Set([...rest, ...(account ? [account] : []), ...extra])].filter(k => k !== owner)
  return { ownerNpub: npubEncode(owner), whitelist: whitelist.map(k => npubEncode(k)) }
}

// FIPS Node bindings (haven-go mesh_node_binding.go, the same rules). A vault whose device moved to FIPS Node reaches
// this page with FIPS Node's key, not its mesh key. The device signs, with its mesh key (never the account key), one
// kind-30078 event naming that node npub; the page then counts the node key as that owner.
export const NODE_BINDING_KIND = 30078
export const NODE_BINDING_D = "nostrvault/fips-node-binding"
const MAX_FUTURE_S = 600

/** The node key (x-only hex) a binding by `owner` binds, or undefined when it isn't a good binding. */
export function nodeOfBinding(ev, owner, { now = Date.now(), verify = verifyEvent } = {}) {
  if (!ev || ev.kind !== NODE_BINDING_KIND || !owner || String(ev.pubkey).toLowerCase() !== owner) return undefined
  const tag = name => (ev.tags ?? []).filter(t => Array.isArray(t) && t[0] === name && t.length >= 2).map(t => t[1])
  const d = tag("d"), nodes = tag("node")
  if (d.length !== 1 || d[0] !== NODE_BINDING_D || nodes.length !== 1 || !String(nodes[0]).startsWith("npub1")) return undefined
  const node = xOnly(nodes[0])
  if (!node || node === owner) return undefined
  if (typeof ev.created_at !== "number" || ev.created_at > now / 1000 + MAX_FUTURE_S) return undefined
  // A plain copy: nostr-tools marks an event it verified, and that mark survives a spread of a changed event.
  const { id, pubkey, created_at, kind, tags, content, sig } = ev
  if (!verify({ id, pubkey, created_at, kind, tags, content, sig })) return undefined
  return node
}

/**
 * Map<node hex, owner hex> from binding events: the newest good binding of each owner wins (a re-bound FIPS Node
 * replaces the old node at once). A node claimed by two owners, or that is itself an owner or `account`, counts for
 * none.
 */
export function boundNodes(owners, events, { account, now, verify } = {}) {
  const newest = new Map()
  for (const ev of events ?? []) {
    const owner = String(ev?.pubkey ?? "").toLowerCase()
    if (!owners.has(owner)) continue
    const node = nodeOfBinding(ev, owner, { now, verify })
    if (!node) continue
    const had = newest.get(owner)
    if (!had || ev.created_at > had.at) newest.set(owner, { node, at: ev.created_at })
  }
  const claims = new Map()
  for (const { node } of newest.values()) claims.set(node, (claims.get(node) ?? 0) + 1)
  const out = new Map()
  for (const [owner, { node }] of newest) {
    if (claims.get(node) > 1 || owners.has(node) || node === account) continue
    out.set(node, owner)
  }
  return out
}

/** The keys allowed in: the owners plus their bound FIPS Node keys. Use it where `isOwner` takes the owner set. */
export function ownersWithBoundNodes(owners, events, opts) {
  return new Set([...owners, ...boundNodes(owners, events, opts).keys()])
}
