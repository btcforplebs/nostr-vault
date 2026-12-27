// Accounts (iOS Settings › Accounts); the backup is Settings › Backup & Restore (components/BackupCard.jsx). Each account on this browser has its own relay
// stores; one is active at a time, and switching reloads into the other. Accounts sign with an extension or a bunker.
// An older account with a key kept in this browser (method "local") opens on its copy-and-sign-out screen when switched
// to (screens/LocalKeyExit.jsx); this screen never shows its key.
// An account whose key the Linux app keeps (method "app") can be backed up here, in the app's own window; the app also
// asks before its key is deleted, and a no there changes nothing.
// There is no key import here (the iPhone has one). In box mode the box's first account also sees the accounts the box
// holds (box/sections/AccountsSection.jsx).
import { useState } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { loadAccounts, rememberAccount } from "../session.js"
import { switchAccount, removeAccount, updateSignIn } from "../signer/accounts.js"
import { backUpKey } from "../signer/app.js"
import { pool } from "../net/pool.js"
import { Avatar } from "../components/Avatar.jsx"
import { useProfile } from "../components/useProfile.js"
import { SignInOptions, accountName, methodLabel } from "./SignInScreen.jsx"
import { BOX } from "../box/mode.js"
import { AccountsSection } from "../box/sections/AccountsSection.jsx"
import "../styles/accounts.css"
import { keptWords } from "../box/kept-words.js"

// "Tap" on a touch screen (as on the iPhone), "Click" with a mouse or trackpad.
const coarse = () => globalThis.matchMedia?.("(pointer: coarse)").matches ?? false

export function AccountsScreen({ ctx }) {
  const [accounts, setAccounts] = useState(loadAccounts)
  const [open, setOpen] = useState("") // the account whose actions are showing
  const [adding, setAdding] = useState(false)
  const [note, setNote] = useState("")
  const active = ctx.session.pubkey

  // Adding doesn't switch (as on the iPhone): the new account is remembered, and its sign-in signer is closed. The
  // account in use, signed in another way, does: the page reloads into its new sign-in.
  const added = async ({ signer, session }) => {
    signer?.close?.()
    if (session.pubkey === active) {
      const updated = await updateSignIn({ session, vault: ctx.vault, signer: ctx.signer })
      setAdding(false)
      return setNote(updated ? "Its sign-in is updated. Reloading…" : "That's the account you're already using. Nothing changed.")
    }
    rememberAccount(session)
    setAccounts(loadAccounts())
    setAdding(false)
    setNote("Account added. Switch to it any time.")
  }

  return (
    <main class="screen accounts">
      <header class="screen-head"><a class="button small" href="#/settings">‹ Settings</a><h2>Accounts &amp; Keys</h2><span style="width: 92px" /></header>
      <div class="section-label">Accounts</div>
      {accounts.map(a => (
        <AccountRow key={a.pubkey} account={a} active={a.pubkey === active} open={open === a.pubkey} ctx={ctx} others={accounts.length > 1}
          onToggle={() => setOpen(open === a.pubkey ? "" : a.pubkey)}
          onRemoved={msg => { setAccounts(loadAccounts()); setOpen(""); setNote(msg) }} />
      ))}
      <p class="settings-note muted small">{coarse() ? "Tap" : "Click"} an account to manage it.</p>
      {note && <p class="status-line">{note}</p>}
      {adding
        ? <section class="card add-account">
            <h3>Add Account</h3>
            <p class="muted small">Sign in with the account's own extension or bunker. Your current account stays signed in.</p>
            <SignInOptions onSignedIn={added} />
            <button onClick={() => setAdding(false)}>Cancel</button>
          </section>
        : <button class="add-account-button" onClick={() => { setAdding(true); setNote("") }}>+ Add Account</button>}
      {BOX && <AccountsSection ctx={ctx} />}
      <section class="card">
        <h3>Backup</h3>
        <p class="muted small">Your notes backup, the same .zip as the iPhone's, is in Settings › Backup &amp; Restore.</p>
        <a class="button" href="#/settings/backup">Backup &amp; Restore</a>
      </section>
      <section class="card">
        <h3>Paired vaults</h3>
        <p class="muted small">A vault you pair or add while an account is active can reach only that account's vault in this browser. Removing the account un-pairs its vaults, and signing out un-pairs them all. A vault added by an older pairing link reaches every account here.</p>
      </section>
      <section class="card">
        <h3>Your keys</h3>
        <p class="muted small">For an account that signs with an extension or bunker, Nostr Vault on the web never holds your secret key: the extension or bunker keeps it, and signs for you. Back up your key there. This web app keeps no secret key.{accounts.some(a => a.method === "app") ? " A key on this computer is kept by the app, locked with your password: back it up from its account above." : ""} A bunker's connection to this browser is stored encrypted, and removing the account or signing out asks the bunker to drop it.</p>
      </section>
    </main>
  )
}

function AccountRow({ account, active, open, ctx, others, onToggle, onRemoved }) {
  const p = useProfile(account.pubkey)
  const [busy, setBusy] = useState("")
  const [confirm, setConfirm] = useState(false)
  const [err, setErr] = useState("")
  const name = accountName(account, p)
  const words = keptWords({ method: account.method, name })
  const act = (label, fn) => async () => {
    setBusy(label); setErr("")
    try { await fn() } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy("") }
  }
  const doSwitch = act("switch", () => switchAccount({ account, vault: ctx.vault, signer: ctx.signer }))
  const doBackUp = act("backup", () => backUpKey(account.pubkey))
  const doRemove = act("remove", async () => {
    const { failed, revoked, cancelled } = await removeAccount({ account, pool })
    if (cancelled) return setConfirm(false)
    const parts = [`${name} removed from this browser.`]
    if (failed.length) parts.push(`${failed.length} of its stores weren't deleted (Nostr Vault may be open in another tab); they're deleted when it signs in here again and signs out.`)
    if (revoked === false) parts.push("Its bunker didn't confirm it dropped this browser's connection: revoke it in your bunker app.")
    onRemoved(parts.join(" "))
  })

  const backUp = account.method === "app" && <button disabled={!!busy} onClick={doBackUp} aria-busy={busy === "backup" || undefined}>{busy === "backup" ? "Waiting for the app's window…" : "Back up your key"}</button>

  return (
    <div class={open ? "account open" : "account"}>
      <button class="person-row account-row" aria-expanded={open} onClick={onToggle}>
        <Avatar pubkey={account.pubkey} size={40} ring={active} />
        <span class="person-names">
          <span class="author-name">{name}</span>
          <span class="person-sub">{methodLabel(account)}</span>
        </span>
        {active && <span class="you-badge">Active</span>}
      </button>
      {open && <div class="account-actions">
        <NpubLine pubkey={account.pubkey} />
        {active
          ? confirm
            ? <>
                <p class="muted small">{words?.signOutNote ?? <>Signing out deletes everything this browser keeps for {name}: its relay's notes, messages and files here, and its sign-in{account.method === "app" ? ", with its key on this computer. The app asks you about the key first" : ""}.{others ? " It also un-pairs this browser's paired vaults, for your other accounts too." : ""} Your notes on other relays and on your phone stay.</>}</p>
                <div class="row"><button class="danger" onClick={ctx.signOut}>Sign out</button><button onClick={() => setConfirm(false)}>Cancel</button></div>
              </>
            : <div class="row">{backUp}<button class="danger" onClick={() => setConfirm(true)}>Sign out</button></div>
          : confirm
            ? <>
                <p class="muted small">{words?.removeNote ?? <>This removes {name} from Nostr Vault in this browser, along with its relay's copy here{account.method === "nip46" ? " and its bunker connection" : account.method === "app" ? " and its key on this computer (the app asks you about the key first)" : account.method === "local" ? " and the locked key kept here, which nobody can get back for you (switch to it first to copy it)" : ""}. Nothing on the relays changes, but you will need {account.method === "app" ? "the copy of its key you saved" : "its signer"} again to sign back in.</>}</p>
                <div class="row"><button class="danger" disabled={!!busy} onClick={doRemove} aria-busy={busy === "remove" || undefined}>{busy === "remove" ? "Removing…" : "Remove Account"}</button><button disabled={!!busy} onClick={() => setConfirm(false)}>Cancel</button></div>
              </>
            : <div class="row">
                <button class="primary" disabled={!!busy} onClick={doSwitch} aria-busy={busy === "switch" || undefined}>{busy === "switch" ? "Switching…" : "Switch to This Account"}</button>
                {backUp}
                <button class="danger" disabled={!!busy} onClick={() => setConfirm(true)}>Remove Account</button>
              </div>}
        {err && <p class="error small">{err}</p>}
      </div>}
    </div>
  )
}

/** The account's full npub with Copy, as the iPhone's AccountDetailView header shows it. */
function NpubLine({ pubkey }) {
  const [copied, setCopied] = useState(false)
  const npub = npubEncode(pubkey)
  const copy = () => navigator.clipboard.writeText(npub).then(() => { setCopied(true); setTimeout(() => setCopied(false), 1500) }).catch(() => {}) // refused: the npub is still selectable
  return (
    <div class="account-npub-line">
      <div class="mono account-npub">{npub}</div>
      <button class="small" onClick={copy} aria-label="Copy npub">{copied ? "Copied" : "Copy"}</button>
    </div>
  )
}
