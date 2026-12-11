// Opens a built-in wallet made on another device (W2): the iPhone's CashuVaultSync.restore
// (Services/Cashu/CashuVaultSync.swift), over this browser's own Vault /private. The account's 17375 holds the wallet
// key and its 7375s the proofs, each NIP-44 sealed to the account, so the signer opens them (a key, an extension with
// nip44, a bunker); the engine merges them by proof secret and asks each mint which are spent (NUT-07).
//
// The web can't read another device's /private (the in-page Haven runs no vault copy, and the mesh door never serves
// /private), so a wallet reaches this browser's Vault in a backup it imported (Settings › Restore).
//
// Fail-closed, as on the iPhone: no Vault answer is cantReachVault, never noWallet; a 17375 the signer can't open is
// cantOpen and nothing is written; a different wallet key is keyConflict. None of them ever leads to a second wallet.
import { WALLET_KIND } from "./setup.js"

export const TOKEN_KIND = 7375
export const QUOTE_KIND = 7374
export const DELETION_KIND = 5

export const RESTORE_LINES = {
  signerCant: "This signer can't open your wallet. Sign in with your key, an extension that offers NIP-44, or a bunker.",
  cantOpen: "Your signer couldn't open the wallet on your Vault.",
  badEvent: "The wallet on your Vault can't be read.",
  keyConflict: "Your Vault holds a different built-in wallet than this browser. Nothing was changed.",
  failed: "Couldn't open the wallet on your Vault. Try again in a moment.",
}

/** Whether this sign-in can open sealed wallet events. */
export const canOpen = signer => !signer?.readOnly && typeof signer?.crypto?.decrypt === "function"

const newest = evs => evs.reduce((a, b) => !a || b.created_at > a.created_at || (b.created_at === a.created_at && b.id > a.id) ? b : a, null)

/** The account's wallet events on the Vault, unopened: { wallet, tokens, quotes, deletions }, or null when it didn't answer. */
export async function readVaultWallet(vault, me) {
  let own, deletions
  try {
    ;[own, deletions] = await Promise.all([
      vault.query([{ kinds: [WALLET_KIND, TOKEN_KIND, QUOTE_KIND], authors: [me] }]),
      vault.query([{ kinds: [DELETION_KIND], authors: [me], "#k": [String(TOKEN_KIND), String(QUOTE_KIND)] }]),
    ])
  } catch { return null }
  if (!Array.isArray(own) || !Array.isArray(deletions)) return null
  const mine = own.filter(e => e?.pubkey === me)
  return {
    wallet: newest(mine.filter(e => e.kind === WALLET_KIND)),
    tokens: mine.filter(e => e.kind === TOKEN_KIND),
    quotes: mine.filter(e => e.kind === QUOTE_KIND),
    deletions: deletions.filter(e => e?.pubkey === me && e.kind === DELETION_KIND),
  }
}

/** Whether `read` holds anything of a wallet. */
export const holdsWallet = read => !!(read && (read.wallet || read.tokens.length || read.quotes.length))

/** Every wallet event id in `read` (17375s, 7375s, 7374s). */
export const walletIds = read => new Set(read ? [read.wallet, ...read.tokens, ...read.quotes].filter(Boolean).map(e => e.id) : [])

/** How many of the Vault's wallet events this browser hasn't opened or sent: each asks for a restore (Tron on #3552). */
export const unopenedOnVault = (read, seen = new Set()) => [...walletIds(read)].filter(id => !seen.has(id)).length

/** Whether to restore: a wallet on the Vault and no key here, or events on the Vault this browser hasn't opened yet. */
export const needsRestore = ({ read, hasKey, seen }) => holdsWallet(read) && (!hasKey || unopenedOnVault(read, seen) > 0)

/**
 * -> { outcome: "restored", report, opened: [ids], onVault: Set } | { outcome: "noWallet" } | { outcome: "cantReachVault" }
 *  | { outcome: "cantOpen", line } | { outcome: "keyConflict", line } | { outcome: "failed", line, code } | { outcome: "idle" }
 * `held()`: the signed-in account is still `me` (checked before the engine writes).
 */
export async function restoreWallet({ me, engine, vault, signer, held = () => true, read: given }) {
  const read = given ?? await readVaultWallet(vault, me)
  if (!read) return { outcome: "cantReachVault" }
  const key = await engine.call("wallet_pubkey").catch(() => null)
  if (!holdsWallet(read) && !key?.has_key) return { outcome: "noWallet" }
  if (holdsWallet(read) && !canOpen(signer)) return { outcome: "cantOpen", line: RESTORE_LINES.signerCant }

  const open = ev => signer.crypto.decrypt(me, ev.content)
  const input = { account: me, deletions: read.deletions, tokens: [], quotes: [] }
  if (read.wallet) {
    // The 17375 holds the wallet key: one this signer can't open stops here.
    try { input.wallet = { event: read.wallet, plaintext: await open(read.wallet) } }
    catch (e) { return { outcome: "cantOpen", line: e?.fixed ? e.message : RESTORE_LINES.cantOpen } }
  }
  let unopened = 0
  for (const [from, to] of [[read.tokens, input.tokens], [read.quotes, input.quotes]]) {
    for (const ev of from) {
      try { to.push({ event: ev, plaintext: await open(ev) }) } catch { unopened++ } // merging less never loses a proof
    }
  }
  if (!held()) return { outcome: "idle" }
  try {
    const report = await engine.call("restore", { restore: input })
    // The ids merged in, for seen.js: the unopened ones stay out, so they ask again.
    const opened = [input.wallet, ...input.tokens, ...input.quotes].filter(Boolean).map(o => o.event.id)
    return { outcome: "restored", report: { ...report, unopened }, opened, onVault: walletIds(read) }
  } catch (e) {
    if (e?.code === "key_conflict") return { outcome: "keyConflict", line: RESTORE_LINES.keyConflict }
    if (e?.code === "bad_event") return { outcome: "cantOpen", line: RESTORE_LINES.badEvent }
    return { outcome: "failed", line: RESTORE_LINES.failed, code: e?.code ?? "error" }
  }
}
