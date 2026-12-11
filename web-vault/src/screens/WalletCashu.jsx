// The built-in wallet on Wallet & Zaps (W3): set it up, or show it once it exists. The iPhone's WalletCashuSetupCard +
// WalletCashuSetupView (A3 #3531), same words and checks: nothing is ever pre-picked, each mint shows how many people
// you follow recommend it (NIP-87), the vetted few carry "Suggested", a pasted mint is checked (NUT-06 + a sat keyset)
// before it joins the list, and Create stays off until a mint is ticked. Only where this page runs its own Haven (the
// engine is in haven.wasm): box mode and guest pages show nothing here.
import { useEffect, useState } from "preact/hooks"
import { actionContext } from "../net/actions.js"
import { pairedDevices } from "../net/pair-devices.js"
import { cashuAvailable, cashuEngine } from "../net/cashu/engine.js"
import { canCreate, displayHost, mintRows, SUGGESTED, trustLine } from "../net/cashu/mints.js"
import { loadMintCounts } from "../net/cashu/mint-recs.js"
import { checkMint, NO_SATS, PROBE_LINES } from "../net/cashu/mint-probe.js"
import { createWallet, SETUP_LINES } from "../net/cashu/setup.js"
import { privateRoute, walletChanged } from "../net/cashu/vault-route.js"
import { setCashuPresent } from "../net/wallet.js"
import { canOpen, needsRestore, readVaultWallet, restoreWallet, RESTORE_LINES, unopenedOnVault } from "../net/cashu/restore.js"
import { loadSeen, markSeen } from "../net/cashu/seen.js"
import { asksOnTap } from "../net/nwc-backup.js"
import { Spinner } from "../components/Loading.jsx"


// This browser can't see a wallet on the phone's Vault (W2): say how to bring it here rather than make a second one.
export const ELSEWHERE = "Already made a built-in wallet in the Nostr Vault app? Don't make another here: import that device's backup instead, and it opens here."

/** Whether this signed-in page can have a built-in wallet. */
export const builtInOffered = ctx => cashuAvailable() && !!ctx?.vault?.haven && !!ctx?.session?.pubkey

export function BuiltInWallet() {
  const ctx = actionContext()
  const me = ctx?.session?.pubkey
  const [state, setState] = useState({ status: "loading" })
  const [setup, setSetup] = useState(false)
  // `open`: the user tapped Open (a signer that asks on each use is never asked without a tap).
  const refresh = async ({ open = false } = {}) => {
    try {
      const engine = await cashuEngine(me)
      let key = await engine.call("wallet_pubkey")
      // A wallet made on another device on this browser's Vault (W2), or wallet events here not opened yet (a refused
      // prompt, a newer backup imported): open them, never make a second wallet. The engine merges by proof secret.
      const vault = privateRoute(ctx.vault)
      const read = await readVaultWallet(vault, me)
      let rest = 0, restLine = ""
      if (needsRestore({ read, hasKey: !!key?.has_key, seen: loadSeen(me) })) {
        const ask = canOpen(ctx.signer) && (open || !asksOnTap(ctx.session))
        if (!key?.has_key) {
          if (!canOpen(ctx.signer)) return setState({ status: "found", line: RESTORE_LINES.signerCant, cant: true })
          setState({ status: "found", opening: ask })
          if (!ask) return
        }
        if (ask) {
          const held = () => actionContext()?.session?.pubkey === me
          const r = await restoreWallet({ me, engine, vault, signer: ctx.signer, held, read })
          if (r.outcome === "idle") return
          if (r.outcome === "restored") {
            markSeen(me, r.opened, { onVault: r.onVault })
            rest = r.report.unopened
          } else if (!key?.has_key) {
            // Open stays for what a retry can fix (the Vault, a refused prompt); not for a wallet that can't be read here.
            return setState({ status: "found", line: r.line ?? SETUP_LINES.cantReachVault,
              cant: r.outcome === "keyConflict" || r.line === RESTORE_LINES.badEvent })
          } else restLine = r.line ?? SETUP_LINES.cantReachVault
          key = await engine.call("wallet_pubkey")
        } else rest = unopenedOnVault(read, loadSeen(me))
      }
      setCashuPresent(me, !!key?.has_key)
      if (!key?.has_key) return setState({ status: "none" })
      setState({ status: "ready", balance: await engine.call("balance"), mints: (await engine.call("mints")) ?? [], rest, restLine })
    } catch (e) { setState({ status: "error", line: String(e?.message ?? e) }) }
  }
  useEffect(() => { if (builtInOffered(ctx)) refresh() }, [me])
  if (!builtInOffered(ctx) || state.status === "loading") return null
  if (state.status === "error") return <section class="card wallet-card"><h3>Built-in wallet</h3><p class="error" role="alert">{state.line}</p></section>
  if (state.status === "ready") return <BuiltInCard ctx={ctx} state={state} onOpenRest={() => refresh({ open: true })} />
  if (state.status === "found") return <FoundCard state={state} onOpen={() => refresh({ open: true })} />
  if (setup) return <SetupView ctx={ctx} onClose={() => setSetup(false)} onDone={() => { setSetup(false); refresh() }} />
  return (
    <section class="card wallet-card cashu-card" aria-labelledby="cashu-head">
      <div class="wallet-hero-head"><span class="cashu-icon" aria-hidden="true">●</span><span class="wallet-hero-label">BUILT-IN WALLET</span></div>
      <h3 id="cashu-head">Built-in wallet</h3>
      <p class="muted small">Keep small amounts of bitcoin in the app, held by a mint you pick.</p>
      <button type="button" class="cashu-setup" onClick={() => setSetup(true)} aria-describedby="cashu-head">Set up</button>
    </section>
  )
}

/** Wallet events on the Vault this browser hasn't opened (their sats aren't in the balance yet). */
export const restLine = n => `${n === 1 ? "1 part" : `${n} parts`} of your wallet on your Vault ${n === 1 ? "isn't" : "aren't"} open here yet, so the balance may be short.`

/** A wallet on this browser's Vault that isn't open here yet: Open (asks the signer), or why it can't be. */
function FoundCard({ state, onOpen }) {
  return (
    <section class="card wallet-card cashu-card" aria-labelledby="cashu-found-head">
      <div class="wallet-hero-head"><span class="cashu-icon" aria-hidden="true">●</span><span class="wallet-hero-label">BUILT-IN WALLET</span></div>
      <h3 id="cashu-found-head">Your built-in wallet</h3>
      <p class="muted small">Your Vault holds the built-in wallet you made on another device. Open it to use it here.</p>
      {!state.cant && <button type="button" class="cashu-setup" onClick={onOpen} disabled={state.opening} aria-busy={state.opening || undefined}
        aria-describedby="cashu-found-head">{state.opening ? <Spinner label="Opening" /> : "Open wallet"}</button>}
      {state.line && <p class="error" role="alert">{state.line}</p>}
    </section>
  )
}

/** The wallet once made: its balance and mints. Sends its Vault copy again, quietly, if that hadn't saved. */
function BuiltInCard({ ctx, state, onOpenRest }) {
  const [opening, setOpening] = useState(false)
  const openRest = async () => { setOpening(true); try { await onOpenRest() } finally { setOpening(false) } }
  const me = ctx.session.pubkey
  const [copy, setCopy] = useState("")
  useEffect(() => {
    let gone = false
    walletChanged(ctx).then(r => { if (!gone && r?.failure && r.failure !== "rollover") setCopy(SETUP_LINES.copyLater) }, () => {})
    return () => { gone = true }
  }, [me])
  return (
    <section class="card wallet-card wallet-hero cashu-card" aria-label="Built-in wallet">
      <div class="wallet-hero-head"><span class="cashu-icon" aria-hidden="true">●</span><span class="wallet-hero-label">BUILT-IN WALLET</span></div>
      <p class="wallet-balance"><span class="wallet-sats-big">{Number(state.balance?.total ?? 0).toLocaleString()}</span> <span class="muted">sats</span></p>
      <ul class="cashu-mints">{state.mints.map(url => <li key={url}><span>{displayHost(url)}</span>
        <span class="muted">{Number(state.balance?.per_mint?.[url] ?? 0).toLocaleString()} sats</span></li>)}</ul>
      {state.rest > 0 && <p class="muted small" role="status">{restLine(state.rest)}</p>}
      {state.rest > 0 && <button type="button" class="small" onClick={openRest} disabled={opening} aria-busy={opening || undefined}>
        {opening ? <Spinner label="Opening" /> : "Open the rest"}</button>}
      {state.restLine && <p class="error small" role="alert">{state.restLine}</p>}
      {copy && <p class="muted small" role="status">{copy}</p>}
    </section>
  )
}

function SetupView({ ctx, onClose, onDone }) {
  const me = ctx.session.pubkey, signer = ctx.signer
  const [counts, setCounts] = useState({})
  const [names, setNames] = useState({})
  const [extra, setExtra] = useState([]) // pasted mints, newest first
  const [loading, setLoading] = useState(true)
  const [chosen, setChosen] = useState(() => new Set()) // never pre-picked
  const [pasted, setPasted] = useState("")
  const [checking, setChecking] = useState(false)
  const [pasteLine, setPasteLine] = useState("")
  const [stage, setStage] = useState({ stage: "idle" })
  useEffect(() => {
    let gone = false
    loadMintCounts({ follows: ctx.account?.follows ?? [], relays: [...(ctx.account?.relays?.read ?? []), ...(ctx.account?.relays?.write ?? [])] })
      .then(c => { if (!gone) setCounts(c) }, () => {}).finally(() => { if (!gone) setLoading(false) })
    return () => { gone = true }
  }, [me])
  const listed = mintRows(counts, names)
  const rows = [...extra.filter(r => !listed.some(l => l.url === r.url)), ...listed]
  const toggle = url => setChosen(s => { const n = new Set(s); n.has(url) ? n.delete(url) : n.add(url); return n })
  const busy = stage.stage === "reading" || stage.stage === "creating"

  const check = async e => {
    e.preventDefault()
    if (!pasted.trim() || checking) return
    setChecking(true); setPasteLine("")
    const r = await checkMint(pasted)
    setChecking(false)
    if (!r.ok) return setPasteLine(PROBE_LINES[r.why])
    if (!r.info.takesSats) return setPasteLine(NO_SATS)
    setNames(n => ({ ...n, [r.info.url]: r.info.name }))
    setExtra(x => [{ url: r.info.url, name: r.info.name, recommenders: 0, suggested: SUGGESTED.includes(r.info.url) }, ...x.filter(m => m.url !== r.info.url)])
    setChosen(s => new Set(s).add(r.info.url)) // the user's own pick
    setPasteLine(r.info.name); setPasted("")
  }
  const create = async () => {
    if (busy || !canCreate(chosen)) return
    const engine = await cashuEngine(me)
    const held = () => { const now = actionContext(); return now?.session?.pubkey === me && now?.signer === signer }
    const order = rows.map(r => r.url).filter(u => chosen.has(u))
    const done = await createWallet({ me, mints: order, engine, vault: privateRoute(ctx.vault), signer,
      paired: pairedDevices(localStorage, me), held, onStage: s => setStage({ stage: s }) })
    // The wallet added last pays (WalletState.walletAdded), and zap buttons turn on with the first wallet.
    if (done.stage === "created") setCashuPresent(me, true, { added: true })
    if (done.stage === "found") return onDone() // a wallet is on the Vault: open that one instead
    setStage(done)
  }

  if (stage.stage === "created") {
    const n = stage.mints.length
    return (
      <section class="card wallet-card cashu-card" role="status">
        <h3>Built-in wallet</h3>
        <p class="cashu-done">✓ Your built-in wallet is ready, with {n === 1 ? "1 mint" : `${n} mints`}.</p>
        {stage.copyFailed && <p class="muted small">{SETUP_LINES.copyLater}</p>}
        <button type="button" class="primary" onClick={onDone}>Done</button>
      </section>
    )
  }
  const failed = stage.stage === "stopped"
  const line = failed ? stage.line
    : stage.stage === "reading" ? "Looking for a wallet on your Vault…"
    : stage.stage === "creating" ? "Making your wallet…"
    : !canCreate(chosen) ? SETUP_LINES.pick : ""
  return (
    <section class="card wallet-card cashu-setup-view" aria-labelledby="cashu-setup-head">
      <div class="cashu-setup-top"><h3 id="cashu-setup-head">Set up your built-in wallet</h3>
        <button type="button" class="small" onClick={onClose} disabled={busy}>Cancel</button></div>
      <p class="muted small">A mint holds your sats. Pick one or two you trust. You can add or move mints later.</p>
      <p class="muted small">{ELSEWHERE} <a href="#/settings/backup">Backup &amp; Restore</a></p>
      {loading && <p class="muted small cashu-looking"><Spinner label="Loading" /> Looking for mints people you follow recommend…</p>}
      <ul class="cashu-choices" role="group" aria-label="Mints">
        {rows.map(row => <MintChoice key={row.url} row={row} ticked={chosen.has(row.url)} disabled={busy} toggle={() => toggle(row.url)} />)}
      </ul>
      <form class="cashu-paste" onSubmit={check}>
        <input type="text" inputmode="url" autocomplete="off" autocapitalize="off" spellcheck={false} placeholder="Paste a mint URL"
          aria-label="Paste a mint URL" value={pasted} disabled={busy} onInput={e => setPasted(e.currentTarget.value)} />
        <button type="submit" disabled={busy || checking || !pasted.trim()} aria-busy={checking || undefined}>{checking ? <Spinner label="Checking" /> : "Check"}</button>
      </form>
      {pasteLine && <p class="muted small" role="status">{pasteLine}</p>}
      <button type="button" class="primary" disabled={busy || !canCreate(chosen)} aria-busy={busy || undefined} onClick={create}>Create wallet</button>
      {line && <p class={failed ? "error" : "muted small"} role={failed ? "alert" : "status"}>{line}</p>}
    </section>
  )
}

/** One mint: tick, name, Suggested badge, URL, trust line. */
function MintChoice({ row, ticked, disabled, toggle }) {
  const trust = trustLine(row.recommenders)
  return (
    <li>
      <label class={`cashu-choice${ticked ? " on" : ""}`}>
        <input type="checkbox" checked={ticked} disabled={disabled} onChange={toggle} />
        <span class="cashu-choice-main">
          <span class="cashu-choice-name">{row.name}{row.suggested && <span class="cashu-badge">Suggested</span>}</span>
          <span class="muted small mono">{displayHost(row.url)}</span>
          {trust && <span class="cashu-trust small">👥 {trust}</span>}
        </span>
      </label>
    </li>
  )
}
