// A post from the Relays feed (net/relays-feed.js), sent to exactly the relays that feed reads and nowhere else
// (Logen 2026-12-08, RESEARCH/NV_RELAYS_FEED_PLAN_2026_12_08.md §2e). Unlike sync.js publishKind it doesn't keep a
// copy in this browser's vault (§2f Q3, default no), doesn't fall back to the recommended relays when the list is
// empty, doesn't add this machine's relay, and sends no copies to tagged people's inboxes. Relay hints are still filled
// in (a read, not a publish). -> publishKind's shape: { event, local, inbox, relays: [{ url, ok, message, local }] }
import { pool } from "./pool.js"
import { appendClientTag } from "./client-tag.js"
import { untilCancelled } from "../signer/signer-retry.js"
import { checkSigned } from "./sync.js"
import { withRelayHints } from "./relay-hints.js"
import { cleanRelays, MAX_RELAYS } from "./relays-feed.js"

// The mark the iPhone and Android add too (PickedOnlyMark.swift / .kt): the owner's vaults keep a post that carries it
// to themselves (haven-go/picked_only.go). Without it their two-way sync uploads the post to the owner's other relays.
export const PICKED_ONLY_TAG = Object.freeze(["nostr-vault", "picked-relays-only"])

export const isPickedOnly = tags => (tags ?? []).some(t => t[0] === PICKED_ONLY_TAG[0] && t[1] === PICKED_ONLY_TAG[1])

/** `tags` with the mark, never twice. */
export const markPickedOnly = tags => isPickedOnly(tags) ? tags : [...tags, [...PICKED_ONLY_TAG]]

const now = () => Math.floor(Date.now() / 1000)
const NOT_KEPT = { ok: true, message: "", skipped: true }

/** Sign `kind` and send it to `urls` only. Throws when `urls` holds no relay address: nothing is signed then. */
export async function publishOnly(vault, signer, pubkey, kind, content, urls, tags = [], { publish = (u, e) => pool.publish(u, e) } = {}) {
  signer = untilCancelled(signer) // Cancel during the lookup stops it too
  const to = cleanRelays(urls, MAX_RELAYS)
  if (!to.length) throw new Error("No relays picked for this post, so it wasn't sent.")
  const hinted = await withRelayHints(tags, kind, { vault, relays: to })
  const template = { kind, created_at: now(), tags: appendClientTag(markPickedOnly(hinted), kind), content }
  const event = checkSigned(await signer.signEvent(template), template, pubkey)
  return sendOnly(event, to, publish)
}

/** A signed event no relay took, sent again to `urls` only (sync.js republish without the fan-out). */
export const republishOnly = (event, urls, { publish = (u, e) => pool.publish(u, e) } = {}) => sendOnly(event, cleanRelays(urls, MAX_RELAYS), publish)

async function sendOnly(event, urls, publish) {
  const results = await Promise.allSettled(publish(urls, event))
  return {
    event, local: NOT_KEPT, inbox: Promise.resolve([]),
    relays: results.map((r, i) => ({ url: urls[i], ok: r.status === "fulfilled", message: r.status === "fulfilled" ? r.value : String(r.reason?.message ?? r.reason), local: false })),
  }
}
