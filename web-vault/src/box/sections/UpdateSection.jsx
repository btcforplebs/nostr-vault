// Box screen, Update: the running version and how to update, or the app store that updates the box. `state`: the
// status call's { value } | { error }.
import { useState } from "preact/hooks"
import { Part, Row } from "./Parts.jsx"

export function UpdateSection({ api, state }) {
  const status = state?.value
  return (
    <Part title="Update" state={state}>
      {status && <Update api={api} version={status.version} store={STORES[status.update_via]} />}
    </Part>
  )
}

// linux/README.md: installing the newer package is the update (audit K2: nothing on the box runs one yet).
const RELEASES = "https://github.com/btcforplebs/nostr-vault/releases"
// NV_UPDATE_VIA: a store installed the box and updates it; the box answers update with { managed, via }.
const STORES = { startos: "the StartOS Marketplace", umbrel: "the Umbrel App Store" }

function Update({ api, version, store: given }) {
  const [busy, setBusy] = useState(false)
  const [msg, setMsg] = useState(null)
  const run = async () => {
    setBusy(true); setMsg(null)
    try {
      const r = await api.update()
      const store = r.managed ? STORES[r.via] ?? given : null
      if (!r.managed && (!r.started || r.via === "file")) setMsg({ ok: true, manual: true })
      else setMsg({ ok: true, text: r.managed ? `Update Nostr Vault from ${store ?? "the app store that installed it"}.` : r.to ? `Updating ${r.from || version} to ${r.to}.` : "Update started." })
    } catch (e) { setMsg({ ok: false, text: String(e?.message ?? e) }) }
    setBusy(false)
  }
  return (
    <div class="settings-rows">
      <Row label="Running" value={version ? `Version ${version}` : "—"} />
      {given ? <p class="muted small box-pad">Updates come from {given}: update Nostr Vault there.</p>
        : <>
          <button type="button" class="settings-row box-action" disabled={busy} aria-busy={busy || undefined} onClick={run}>{busy ? "Asking the box…" : "Update Nostr Vault"}</button>
          <p class="muted small box-pad">The box doesn't look for updates or install them by itself yet.</p>
        </>}
      {msg?.manual && <div class="small box-pad muted" role="status">
        <p>To update, open the <a href={RELEASES} target="_blank" rel="noopener noreferrer">releases page</a> and find the newest one whose name ends in -linux. If its number is higher than the version above, download the file for your system and install it on the box, the same way you installed Nostr Vault:</p>
        <ul>
          <li>Debian, Ubuntu, Raspberry Pi OS: <code>sudo apt install ./the-file.deb</code></li>
          <li>Fedora: <code>sudo dnf install ./the-file.rpm</code></li>
          <li>Arch: <code>sudo pacman -U ./the-file.pkg.tar.zst</code></li>
          <li>Alpine, as root: <code>apk add --allow-untrusted ./the-file.apk</code></li>
          <li>Flatpak: <code>flatpak install ./the-file.flatpak</code></li>
        </ul>
        <p>Your vault, its owner and its port stay as they are.</p>
      </div>}
      {msg?.text && <p class={`small box-pad ${msg.ok ? "muted" : "error"}`} role={msg.ok ? "status" : "alert"}>{msg.text}</p>}
    </div>
  )
}
