// Lightning address (lud16) on Wallet & Zaps, opened by the top-left bolt on Profile (Logen 8064d0c2): it moved here
// from Edit Profile, so the address people zap lives with the wallet. Shown and copied here; Edit saves a kind 0 the
// way Edit Profile does (net/profile-edit.js saveProfile: the newest copy from the relays with only lud16 changed,
// every other field and tag kept). A read-only sign-in can't sign a kind 0, so it only sees and copies it.
import { useEffect, useState } from "preact/hooks"
import { useProfile } from "../components/useProfile.js"
import { formFields, refreshNewestProfile, saveProfile } from "../net/profile-edit.js"
import { toastSaveResult } from "../components/profile-save-toast.js"

/** Why an address can't be saved, or "" (empty clears it). The name@domain form LUD-16 uses. */
export function lightningAddressError(v) {
  const s = (v ?? "").trim()
  if (!s) return ""
  return /^[^\s@]+@[^\s@]+\.[^\s@]+$/.test(s) ? "" : "A lightning address looks like name@domain.com."
}

/** Save `to` as the lightning address: Edit Profile's save with only lud16 differing, so nothing else changes. */
export function saveLightningAddress(ctx, from, to, { save = saveProfile, ...opts } = {}) {
  const blank = formFields()
  return save(ctx, { ...blank, lud16: from ?? "" }, { ...blank, lud16: (to ?? "").trim() }, opts)
}

export function WalletLightningAddress({ ctx }) {
  const address = (useProfile(ctx?.session?.pubkey)?.lud16 ?? "").trim()
  const [editing, setEditing] = useState(false)
  const [value, setValue] = useState("")
  const [saving, setSaving] = useState(false)
  const [err, setErr] = useState("")
  const [copied, setCopied] = useState(false)
  const canEdit = !!ctx && !ctx.signer?.readOnly
  // The cached profile can be an older kind 0 than the relays hold: the newest lands through useProfile.
  useEffect(() => { if (ctx?.session?.pubkey) refreshNewestProfile(ctx).catch(() => {}) }, [ctx?.session?.pubkey])
  const open = () => { setValue(address); setErr(""); setEditing(true) }
  const copy = async () => {
    try { await navigator.clipboard.writeText(address); setCopied(true); setTimeout(() => setCopied(false), 2000) } catch {}
  }
  const save = async e => {
    e.preventDefault()
    const bad = lightningAddressError(value)
    if (bad) { setErr(bad); return }
    setSaving(true); setErr("")
    try { const { settled } = await saveLightningAddress(ctx, address, value); toastSaveResult(settled); setEditing(false) }
    catch (x) { setErr(String(x?.message ?? x)) } finally { setSaving(false) }
  }
  return (
    <section class="card wallet-card" aria-labelledby="wallet-lud16-head">
      <h3 id="wallet-lud16-head">Lightning Address</h3>
      {editing
        ? <form onSubmit={save}>
            <label class="wallet-row"><span>Address</span>
              <input type="email" inputmode="email" autocomplete="off" spellcheck={false} placeholder="you@walletofsatoshi.com"
                value={value} disabled={saving} onInput={e => setValue(e.currentTarget.value)} aria-label="Lightning address" /></label>
            {err && <p class="error" role="alert">{err}</p>}
            <div class="wallet-row">
              <button type="button" class="small" disabled={saving} onClick={() => setEditing(false)}>Cancel</button>
              <button class="small primary" disabled={saving || value.trim() === address} aria-busy={saving || undefined}>{saving ? "Saving…" : "Save"}</button>
            </div>
          </form>
        : <>
            <div class="wallet-row">
              {address ? <span class="muted mono">{address}</span> : <span class="muted">No lightning address yet</span>}
              {address && <button type="button" class="small" aria-label="Copy lightning address" onClick={copy}>{copied ? "Copied!" : "Copy"}</button>}
              {canEdit && <button type="button" class="small" onClick={open}>{address ? "Edit" : "Add"}</button>}
            </div>
            <p class="muted small">People zap you at this address. It's saved on your profile.</p>
          </>}
    </section>
  )
}
