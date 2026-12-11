// Settings › Media Servers › Your devices (iPhone/Mac MeshMediaServersSection): the devices of yours already on the
// account's media server list (kind 10063 `fipsmesh://` entries, NIP-F1), each named as on Your devices and opening that
// device's page. This browser can't load photos from them to test them, so there's no health line. Adding one happens on
// the phone or computer it is; Remove here goes out with the rest of the list on Save.
import { pairedDevices } from "../net/pair-devices.js"
import { meshVaultRows } from "../net/mesh-vault-rows.js"
import { deviceHash } from "./devices/device-words.js"

export function MeshVaultRows({ urls, readOnly, busy, onRemove, storage = globalThis.localStorage }) {
  let paired = []
  try { paired = pairedDevices(storage) } catch {}
  const rows = meshVaultRows(urls, paired)
  if (!rows.length) return null
  return (
    <section class="settings-group relay-list">
      <div class="section-label">Your devices</div>
      {rows.map(r => (
        <div key={r.url} class="settings-row static relay-edit-row">
          <a class="settings-title" href={deviceHash(r.hex)} title={r.npub}>{r.title}</a>
          <span class="settings-tags">
            {!readOnly && <button type="button" class="small relay-remove" disabled={busy} aria-label={`Take ${r.title} out of my media servers`} onClick={() => onRemove(r.url)}>Remove</button>}
          </span>
        </div>
      ))}
      <p class="settings-note muted small">Apps that can reach your devices load your photos from them. Your media server list is public.</p>
    </section>
  )
}
