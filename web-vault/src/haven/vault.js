// The in-page Haven, started for the signed-in user. The UI talks to it in process: one NIP-01 stream per
// route (havenConn, no socket). Its owner is the user and the page's device key is whitelisted. Paired FIPS vaults
// are not: their mesh keys are network identities, gated by the FIPS layer (web-relay/src/fips), and never go
// into Haven as Nostr identities. /feed reads need NIP-42 AUTH from a whitelisted key, answered with the device key, so
// reading the local cache never asks the user's signer and works offline.
import { generateSecretKey, getPublicKey, finalizeEvent } from "nostr-tools/pure"
import { bytesToHex, hexToBytes } from "nostr-tools/utils"
import { npubEncode } from "nostr-tools/nip19"
import { makeAuthEvent } from "nostr-tools/nip42"
import { loadHaven } from "../../../web-relay/src/haven/haven.js"
import { HavenClient } from "../../../web-relay/src/haven/client.js"
import { loadOwners } from "../../../web-relay/src/fips/owners.js"
import { ownersForAccount, pairedDevices } from "../net/pair-devices.js"
import { ownMeshHex } from "../net/pair-hello.js"
import { meshDevicesConfig } from "../net/file-notes-live.js"
import { clearMediaCache } from "../net/media-engine.js"
import { VAULT_NS, RELAY_NS, pageStorage } from "../../../web-relay/src/page-storage.js"
import { clearSession } from "../session.js"
import { forgetSynced } from "../net/feed-synced.js"
import { closeShownNotices } from "../net/notify-show.js"
import { savedOne } from "../net/vault-saved.js"

// Haven's ServiceURL is https://RELAY_HOST/<route>; NIP-42 compares the AUTH relay tag against it as wss.
const RELAY_HOST = "vault.local"
const DEVICE_KEY = "nv-device-sk"
const WASM = new URL("../../../web-relay/public/haven.wasm", import.meta.url)
// FIPS keys (this browser's mesh key, paired vaults) under VAULT_NS: /relay/ is the same origin and keeps its own.
const FIPS_ITEMS = ["fips-relay-key", "fips-owners", "fips-owner-meta"] // fips-owner-meta: paired devices' names and roles (net/pair-devices.js)
/** Starts haven.wasm downloading beside the app's own script, before startVault asks for it, unless index.html's boot
 *  script (nv-preload.js) already did: a fetch whose response loadHaven takes (web-relay haven.js wasmResponse), not a
 *  <link rel=preload>, which Safari's engine never handed to that fetch (two downloads, Tidy's audit 11-20 W5).
 *  Added by main.jsx for someone signed in only, so a guest (src/guest) never downloads it. */
export function preloadHaven(g = globalThis) {
  if (g.__nvHavenWasm) return
  g.__nvHavenWasm = { href: WASM.href, res: g.fetch(WASM.href, { credentials: "same-origin" }).catch(() => null) }
}

export const fipsStorage = (storage = localStorage) => pageStorage(storage, VAULT_NS)

/** This browser's own key: answers Haven's AUTH. Not a user key, and it never signs anything public. */
export function deviceKey(storage = localStorage) {
  let hex = storage.getItem(DEVICE_KEY)
  if (!hex) storage.setItem(DEVICE_KEY, (hex = bytesToHex(generateSecretKey())))
  return hexToBytes(hex)
}

export async function startVault({ pubkey, log = () => {} }) {
  // Only this account's paired devices, and those paired by link: never one another account here paired (Tron 20).
  const owners = ownersForAccount(loadOwners({ log, account: pubkey, storage: fipsStorage() }), pubkey)
  const sk = deviceKey()
  const t0 = Date.now()
  const haven = await loadHaven(WASM)
  const loadMs = Date.now() - t0
  const selfHex = await ownMeshHex(localStorage)
  await haven.start({
    ownerNpub: npubEncode(pubkey),
    whitelist: [npubEncode(getPublicKey(sk))],
    // HAVEN_MESH_NPUB: the mesh address a paired device's AUTH names over the mesh door (haven-go meshAuthURL,
    // ws://<this npub>.fips/files). Without it every AUTH over the mesh fails (Tron, PR 1996).
    env: { RELAY_URL: RELAY_HOST, HAVEN_MESH_NPUB: npubEncode(selfHex) },
    // One set of stores per account, so a second account on this browser never opens the first one's data.
    storePrefix: pubkey,
    // Who writes and reads /files (net/file-notes-live.js): this browser's mesh key and this account's paired devices.
    // Read at start: a device paired later writes there after the next start.
    meshDevices: meshDevicesConfig({ selfHex, owners, devices: pairedDevices(localStorage, pubkey) }),
  })
  const open = route => routeClient(haven, route, sk)
  // /inbox holds what others sent the user (replies, likes, zaps…): the Vault tab reads it and fills it from the relays.
  // /lists: every version of the user's lists Haven kept (Settings › Recover a List). Its one write is an older
  // version the import found on the relays, filed in history only (net/list-history-import.js).
  return { haven, owners, outbox: open("/"), feed: open("/feed"), inbox: open("/inbox"), lists: open("/lists"), loadMs, startMs: Date.now() - t0 - loadMs }
}

/** One route's client for the page: event, query and count like a HavenClient. Its stream can close under it (Safari
 *  in the background, a locked phone), so a call that finds it closed opens a new one, under a new id since Haven
 *  refuses one still open, and a call cut off by "haven stream closed" is sent once more on the new stream. An event
 *  sent twice is the same event (same id), and a read is safe to repeat. `name`: the stream id, "ui-feed" for /feed. */
export function routeClient(haven, route, sk, name = `ui${route.replace("/", "-")}`) {
  const auth = challenge => finalizeEvent(makeAuthEvent(`wss://${RELAY_HOST}${route}`, challenge), sk)
  let n = 0, client
  const live = () => {
    if (!client || client.closed) client = new HavenClient(haven.conn(n++ ? `${name}-${n}` : name, { mode: "nip01", route, owner: true }), { auth })
    return client
  }
  const call = async (method, arg) => {
    try {
      return await live()[method](arg)
    } catch (e) {
      if (!streamClosed(e)) throw e
      return live()[method](arg)
    }
  }
  return {
    // Each event Haven accepts is news for whoever reads that route (net/vault-saved.js); a duplicate isn't.
    event: async ev => { const r = await call("event", ev); if (r?.ok) savedOne(route, ev); return r },
    query: filters => call("query", filters),
    count: filters => call("count", filters),
    close: () => client?.close(),
  }
}
export const streamClosed = e => e?.message === "haven stream closed"

// Haven's route databases (haven-go/store_wasm.go) for this account: "haven:<pubkey>:<route>" (storePrefix).
// Sign-out deletes every database the browser lists under that prefix, so a route added in Go is wiped too, and
// the unprefixed "haven:<route>" ones from before storePrefix: nothing opens those any more (the vault uses the
// pubkey, /relay/ uses "relay"), and they may still hold old notes, DMs and files. Never "haven:relay:<route>":
// /relay/ is the same origin, so its stores are in this IndexedDB too. Never another account's either:
// "haven:<other pubkey>:<route>". The list is the fallback for browsers without indexedDB.databases() (Firefox < 126).
// "listsimport" is not a route either: it holds the list versions an import filed, served through /lists
// (haven-go list_history_import.go). "blobs" is not a route: it holds Blossom's files themselves (haven-go/blobfs_wasm.go). Nor is "drafts": Compose's
// unsent notes (ComposeScreen idbDrafts), nor "wallet": the NWC connection (net/wallet.js). Both only ever under the
// pubkey, named like the routes so this wipe takes them.
const ROUTES = ["private", "chat", "outbox", "inbox", "blossom", "feed", "lists", "listsimport", "blobs"]
const PAGE_STORES = ["drafts", "wallet", "deleted", "followbackup", "wotlists", "people"]
export async function storeNames(pubkey, idb = indexedDB) {
  const known = [...ROUTES.flatMap(r => [`haven:${pubkey}:${r}`, `haven:${r}`]), ...PAGE_STORES.map(s => `haven:${pubkey}:${s}`)]
  const mine = new RegExp(`^haven:(${pubkey}:)?[0-9A-Za-z_-]+$`) // pubkey is 64 lowercase hex: nothing to escape
  const listed = idb.databases ? (await idb.databases().catch(() => [])).map(d => d.name).filter(n => mine.test(n ?? "")) : []
  return [...new Set([...known, ...listed])]
}
// Everything else this page keeps: the device key, its FIPS key and paired vaults, the activity log, and which
// accounts the first sign-in's steps screen has filled (net/vault-ready.js READY_KEY). The bare
// FIPS keys are from before the page prefixes: a vault that paired through its Relay screen left them, and nothing
// reads them now unless /relay/ is opened again (src/page-storage.js migrateRelayKeys), which would then re-pair.
const LOCAL_KEYS = [DEVICE_KEY, ...FIPS_ITEMS.map(k => VAULT_NS + k), ...FIPS_ITEMS, "nv-log", "nv-ready"]
const SESSION_KEY = "nv-session"

/**
 * The localStorage keys this page names for one account, "<name>:<pubkey>": the Vault list's seen marks and history,
 * notification and DM-notification marks, DM read state, follower lists, gallery servers, Never Connect. Found by
 * their ending, so a key added later goes too. Never /relay/'s (RELAY_NS), which is the same origin.
 */
export function accountKeys(pubkey, storage = localStorage) {
  const out = []
  try {
    for (let i = 0; i < storage.length; i++) {
      const k = storage.key(i)
      if (k && k.endsWith(`:${pubkey}`) && !k.startsWith(RELAY_NS)) out.push(k)
    }
  } catch {}
  return out
}
/** Drops an account's leftovers in this browser (iPhone ResetLeftovers): its named keys and its feed-sync mark. */
export function forgetAccountKeys(pubkey, { storage = localStorage, session = globalThis.sessionStorage } = {}) {
  for (const k of accountKeys(pubkey, storage)) storage.removeItem(k)
  forgetSynced(pubkey, { storage: session })
}

/** Sign-out: stop Haven, delete its stores, and drop the session, the device and FIPS keys, the log, the account's own
 *  keys, the notifications it has showing and the kept media. -> { failed } */
export async function forgetThisBrowser({ vault, pubkey, storage = localStorage, idb = indexedDB, waitMs = 5000, session = globalThis.sessionStorage, sw = globalThis.navigator?.serviceWorker }) {
  await vault?.haven.stop().catch(() => {})
  // Removing the session is also what tells this page's other tabs to stop (see onSignedOutElsewhere).
  clearSession(storage)
  for (const k of LOCAL_KEYS) storage.removeItem(k)
  forgetAccountKeys(pubkey, { storage, session })
  await closeShownNotices(sw)
  await clearMediaCache() // the photos this browser kept on disk (net/media-engine.js, Logen Q4)
  const failed = []
  await Promise.all((await storeNames(pubkey, idb)).map(name => new Promise(resolve => {
    // "blocked" means a connection is still open (another tab still stopping); the delete finishes when it closes.
    const timer = setTimeout(() => { failed.push(name); resolve() }, waitMs)
    const req = idb.deleteDatabase(name)
    req.onsuccess = () => { clearTimeout(timer); resolve() }
    req.onerror = () => { clearTimeout(timer); failed.push(name); resolve() }
  })))
  // Another tab that was still running while the stores were deleted may have written a key back; drop it again.
  for (const k of LOCAL_KEYS) storage.removeItem(k)
  forgetAccountKeys(pubkey, { storage, session })
  return { failed: failed.sort() }
}

/**
 * Calls `onGone` once when another tab of this page signs out, or signs in as someone else, so this tab can stop
 * Haven (letting that tab's deletes finish) and reload instead of re-creating what was deleted. -> unsubscribe
 */
export function onSignedOutElsewhere(pubkey, onGone, target = globalThis) {
  let fired = false
  const f = e => {
    if (fired || (e.key !== SESSION_KEY && e.key !== null)) return // key null: storage.clear()
    let next = null
    try { next = JSON.parse(e.newValue ?? "null")?.pubkey ?? null } catch {}
    if (next === pubkey) return
    fired = true
    onGone()
  }
  target.addEventListener("storage", f)
  return () => target.removeEventListener("storage", f)
}
