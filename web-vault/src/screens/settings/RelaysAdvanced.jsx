// Settings › Relays › Advanced ("#/settings/relays/advanced", RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §4): the
// edge cases, none needed for a working account. The web has no device-only list to edit and the browser checks relay
// certificates itself, so it shows the look-up relays it uses (read-only), Blocked relays (kind 10006, its own Save)
// and Start over with recommended relays (fills the Relays page's draft; Save there publishes it).
import { PROFILE_RELAYS } from "../../net/pool.js"
import { RelayUrlList } from "../RelayUrlList.jsx"
import { ADVANCED_WORDS as A, host } from "./relays-draft.js"

export const ADVANCED_HASH = "#/settings/relays/advanced"

export function RelaysAdvanced({ ctx, onStartOver, locked, readOnly, ask = q => globalThis.confirm(q) }) {
  const start = () => { if (ask(A.startOverConfirm)) onStartOver() }
  return (
    <div class="relays-advanced">
      <a class="button small relay-status-back" href="#/settings/relays">‹ Relays</a>
      <h2 class="relays-advanced-title">{A.title}</h2>
      <section class="settings-group relay-list" aria-labelledby="relays-device">
        <h3 class="section-label" id="relays-device">{A.device}</h3>
        {PROFILE_RELAYS.map(u => (
          <div key={u} class="settings-row static">
            <span class="settings-title mono" title={u}>{host(u)}</span>
            <span class="settings-value muted">{A.lookups}</span>
          </div>
        ))}
        <p class="settings-note muted small">{A.deviceFooter}</p>
      </section>
      <RelayUrlList ctx={ctx} kind={10006} title={A.blocked} removeLabel={A.unblock} note={A.blockedFooter} empty={A.blockedEmpty} />
      {!readOnly && (
        <section class="settings-group">
          <div class="settings-note row">
            <button type="button" class="danger" disabled={locked} onClick={start}>{A.startOver}</button>
          </div>
        </section>
      )}
    </div>
  )
}
