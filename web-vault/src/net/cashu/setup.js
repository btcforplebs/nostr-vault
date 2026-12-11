// Makes a new built-in wallet in this browser (W3), with the iPhone's rules (Services/Cashu/CashuWalletSetup.swift,
// A3 #3531) so no account ever gets a second wallet:
// 1. Only a sign-in that can NIP-44 encrypt can keep a wallet: its Vault copy is sealed to the account.
// 2. The Vault (/private) is read: a 17375 there means a wallet already exists, and nothing is made: it is opened
//    instead (stage "found", restore.js, W2). No answer stops too: never "no wallet" from silence.
// 3. A browser paired with other devices that found no wallet here can't check their Vaults yet, so it stops and
//    points at the app there.
// 4. The chosen mints are added first, then the Vault is read once more, then the wallet key is made, then the
//    Vault copy is sent (engine rollover). A set-up that stops before the key takes its mints back out.
// Pure over its inputs, so the tests drive it with fakes.

import { markSeen } from "./seen.js"

export const WALLET_KIND = 17375

export const SETUP_LINES = {
  pick: "Pick at least one mint to create your wallet.",
  readOnly: "This sign-in can't encrypt, so it can't keep a wallet. Sign in with your key, an extension or a bunker.",
  cantReachVault: "Can't reach your Vault yet, so we can't check for a wallet. Try again in a moment.",
  onVault: "Your Vault already holds a built-in wallet, so no new one was made.",
  noMint: "None of the mints you picked answered, so no wallet was made.",
  copyLater: "Your wallet is made, but its copy on your Vault didn't save yet. It tries again the next time you open Wallet.",
}

/** Why this browser can't check for a wallet on its paired devices, or null when it has none. */
export function pairedLine(devices = []) {
  const others = devices.filter(d => d.role !== "browser")
  if (!others.length) return null
  const names = others.map(d => d.name || "your other device").join(", ")
  return `This browser is paired with ${names}, and it can't check their Vaults for a wallet yet. Set up the built-in wallet in the Nostr Vault app there.`
}

/** Whether the Vault holds the account's 17375: true, false, or null when it didn't answer. */
export async function vaultHoldsWallet(vault, me) {
  let found
  try { found = await vault.query([{ kinds: [WALLET_KIND], authors: [me] }]) } catch { return null }
  if (!Array.isArray(found)) return null
  return found.some(e => e?.pubkey === me && e?.kind === WALLET_KIND)
}

/**
 * Sends what the engine plans (rollover) to the Vault: sealed to self when it holds secrets, signed by the account,
 * kept by the Vault, and only then committed. Stops at the first failure; the rest goes out on the next call.
 * -> { published: [ids], failure? }
 */
export async function publishWallet({ engine, vault, signer, me, held = () => true, rounds = 6 }) {
  const out = { published: [] }
  for (let i = 0; i < rounds; i++) {
    let plan
    try { plan = await engine.call("rollover") } catch { out.failure = "rollover"; return out }
    const templates = plan?.events ?? []
    if (!templates.length) return out
    for (const t of templates) {
      if (t.where !== "private") continue // rollover only plans the Vault's events
      if (!held()) { out.failure = "account"; return out }
      let content = t.content
      if (t.encrypt) {
        try { content = await signer.crypto.encrypt(me, t.content) } catch { out.failure = "encrypt"; return out }
        // NIP-44 is base64, never JSON or the plaintext.
        if (!content || content === t.content || /^[[{]/.test(content)) { out.failure = "encrypt"; return out }
      }
      let ev
      try { ev = await signer.signEvent({ kind: t.kind, created_at: t.created_at, tags: t.tags ?? [], content }) } catch { out.failure = "sign"; return out }
      if (ev?.pubkey !== me || ev.kind !== t.kind || ev.content !== content) { out.failure = "sign"; return out }
      let r
      try { r = await vault.event(ev) } catch { r = null }
      if (!r?.ok) { out.failure = "vault"; return out }
      try { await engine.call("commit_published", { template: t, event_id: ev.id }) } catch { out.failure = "commit"; return out }
      out.published.push(ev.id)
      markSeen(me, [ev.id]) // this browser's own event: never a reason to restore
    }
  }
  return out
}

/**
 * -> { stage: "created", mints, copyFailed? } | { stage: "found" } (open the Vault's wallet instead, restore.js)
 *  | { stage: "stopped", line } | { stage: "idle" } (the account changed).
 * `onStage(stage)`: "reading" | "creating" as it goes. `held()`: the signed-in account is still `me`.
 */
export async function createWallet({ me, mints, engine, vault, signer, paired = [], held = () => true, onStage = () => {} }) {
  if (!mints?.length) return { stage: "stopped", line: SETUP_LINES.pick }
  if (signer?.readOnly || typeof signer?.crypto?.encrypt !== "function") return { stage: "stopped", line: SETUP_LINES.readOnly }

  onStage("reading")
  const there = await vaultHoldsWallet(vault, me)
  if (there === null) return { stage: "stopped", line: SETUP_LINES.cantReachVault }
  if (!held()) return { stage: "idle" }
  if (there) return { stage: "found" }
  // Only with no wallet here: the paired devices' Vaults could still hold one.
  const why = pairedLine(paired)
  if (why) return { stage: "stopped", line: why }
  const key = await engine.call("wallet_pubkey")
  if (key?.has_key) return { stage: "stopped", line: SETUP_LINES.onVault }

  // Mints first, then the key: a set-up that stops leaves no wallet.
  onStage("creating")
  const before = new Set((await engine.call("mints")) ?? [])
  const added = []
  let lastError = null
  for (const mint of mints) {
    try { added.push((await engine.call("add_mint", { mint }))?.url ?? mint) } catch (e) { lastError = e }
  }
  // The engine saves a mint before loading its keysets: take out any this set-up brought in that didn't add cleanly.
  const takeBack = async keep => {
    const now = (await engine.call("mints").catch(() => null)) ?? []
    for (const url of now) if (!before.has(url) && !keep.includes(url)) await engine.call("remove_mint", { mint: url }).catch(() => {})
  }
  await takeBack(added)
  if (!added.length) return { stage: "stopped", line: `${SETUP_LINES.noMint}${lastError?.message ? ` ${lastError.message}` : ""}` }

  // Ask the Vault once more right before the key: adding mints takes seconds.
  const again = await vaultHoldsWallet(vault, me)
  if (again !== false || !held()) {
    await takeBack([])
    if (!held()) return { stage: "idle" }
    return again ? { stage: "found" } : { stage: "stopped", line: SETUP_LINES.cantReachVault }
  }
  await engine.call("create_wallet_key")
  const sent = await publishWallet({ engine, vault, signer, me, held })
  return { stage: "created", mints: added, ...(sent.failure ? { copyFailed: sent.failure } : {}) }
}
