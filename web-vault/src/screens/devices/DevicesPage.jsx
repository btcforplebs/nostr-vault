// Your devices (#/devices; #/relay comes here), the one page for the devices linked to this browser (RESEARCH
// NV_V35_DEVICES_DASHBOARD_FLOW_2026_12_11.md §2, web table in §3). It replaces Who Can Reach You (the old Relay screen):
// one list where every row opens that device's page (DevicePage.jsx, #/devices/<hex>), one Add a device button
// (PairDevice.jsx: one shows a code, the other scans it), and More options with the rest (DevicesMoreOptions.jsx).
// The link to your devices uses this browser's own device key, never your account's.
//
// It stays mounted once opened, as the Relay screen did: the FIPS panel (web-relay/src/fips/panel.js) finds its elements
// once, by id, and keeps the link running while you're elsewhere in the app. So one device's page is drawn here too.
import { useEffect, useMemo, useRef, useState } from "preact/hooks"
import { npubEncode } from "nostr-tools/nip19"
import { bytesToHex } from "nostr-tools/utils"
import { mountFipsPanel } from "../../../../web-relay/src/fips/panel.js"
import { loadRelayIdentity } from "../../../../web-relay/src/fips/node.js"
import { fipsStorage } from "../../haven/vault.js"
import { ownerBoxStorage, pairedDevices } from "../../net/pair-devices.js"
import { deviceStatus } from "../../desktop/space/my-devices.js"
import { PairDevice } from "../PairDevice.jsx"
import { useDevices } from "./useDevices.js"
import { DevicePage } from "./DevicePage.jsx"
import { DevicesMoreOptions } from "./DevicesMoreOptions.jsx"
import { DeviceRow } from "./DeviceRow.jsx"
import { DEVICE_DEFAULTS, deviceOf, pageRows, connectedCount } from "./device-words.js"
import "../../styles/devices.css"

/** `load`: loadMyDevices, or a stand-in (tests, stills). */
export function DevicesPage({ ctx, log, arg = "", load }) {
  const { vault, session } = ctx
  const data = useDevices(ctx, load)
  const [tick, setTick] = useState(0) // a rename or a new device: read the paired list again
  const [adding, setAdding] = useState(null) // null | "show" | "scan"
  const [id, setId] = useState("")
  const panel = useRef(null) // the panel's owner list and Save, to take a device out
  // The panel rejoins on "pageshow" (autoStart): a stand-in window lets a new device wake the link too.
  const wake = useMemo(() => new EventTarget(), [])

  useEffect(() => {
    const fwd = () => wake.dispatchEvent(new Event("pageshow"))
    globalThis.addEventListener?.("pageshow", fwd)
    // Q2 (Tidy's default): the link turns itself on when there's a device, unless you turned it off in More options.
    // The owner box saves through ownerBoxStorage: the devices other accounts linked stay (pair-devices.js).
    mountFipsPanel({
      haven: vault.haven, owners: vault.owners, log, account: session.pubkey, storage: ownerBoxStorage(session.pubkey),
      autoStart: DEVICE_DEFAULTS.autoConnect, win: { addEventListener: (t, f) => wake.addEventListener(t, f), document: globalThis.document },
    })
    return () => globalThis.removeEventListener?.("pageshow", fwd)
  }, [])
  // This browser's ID is its own mesh key (made once, kept here), never the account's.
  useEffect(() => { loadRelayIdentity(fipsStorage()).then(k => setId(npubEncode(bytesToHex(k.xOnlyPubkey)))) }, [])

  const now = Math.floor(Date.now() / 1000)
  const paired = useMemo(() => { try { return pairedDevices() } catch { return [] } }, [tick, session.pubkey])
  const rows = pageRows(data?.devices, paired).map(r => ({ ...r, s: deviceStatus(data.adverts.get(r.hex), now, { checked: data.checked }) }))
  const open = deviceOf(arg)
  const shown = open && rows.find(r => r.hex === open)

  const added = () => { setAdding(null); setTick(n => n + 1); wake.dispatchEvent(new Event("pageshow")) }
  // Taking a device out is a change to the owner list: the panel saves it, and the page reloads to restart the vault.
  const remove = hex => {
    const { owners, save } = panel.current ?? {}
    if (!owners || !save) return
    owners.value = owners.value.split(/\s+/).filter(k => k && k !== hex).join("\n")
    save.click()
  }

  return (
    <main class="screen settings devices-page">
      {shown ? <DevicePage ctx={ctx} row={shown} now={now} onRenamed={() => setTick(n => n + 1)} onRemove={remove} />
        : open ? <DeviceGone />
        : adding ? <AddDevice ctx={ctx} mode={adding} onMode={setAdding} onDone={added} />
        : <DeviceList data={data} rows={rows} now={now} onAdd={() => setAdding("show")} />}
      {/* Always in the page (the panel holds on to these), shown only under the list. */}
      <div hidden={!!(open || adding)}>
        <DevicesMoreOptions id={id} panel={panel} account={session.pubkey} />
      </div>
    </main>
  )
}

function DeviceList({ data, rows, now, onAdd }) {
  const count = connectedCount(rows.map(r => r.s))
  return (
    <>
      <header class="screen-head"><h2>Your devices</h2>{count && <span class="muted small devices-count">{count}</span>}</header>
      <section class="settings-group" aria-label="Your devices">
        {!data ? <p class="settings-note muted small">Checking…</p>
          : !rows.length ? <p class="settings-note muted small">No devices yet. Add your phone, tablet or computer, and they keep copies of each other.</p>
          : <div class="settings-rows">
            {rows.map(r => <DeviceRow key={r.hex} r={r} now={now} />)}
          </div>}
      </section>
      <section class="settings-group devices-add">
        <button type="button" class="primary" onClick={onAdd}>Add a device</button>
        <p class="settings-note muted small">One shows a code, the other scans it.</p>
      </section>
    </>
  )
}

function AddDevice({ ctx, mode, onMode, onDone }) {
  return (
    <>
      <header class="screen-head"><a class="button small" href="#/devices" onClick={e => { e.preventDefault(); onDone() }}>‹ Your devices</a><h2>Add a device</h2><span /></header>
      <section class="settings-group devices-pair">
        <PairDevice key={mode} ctx={ctx} mode={mode} onMode={onMode} onClose={onDone} />
        <p class="settings-note muted small">
          {mode === "show"
            ? <>Can't scan with the other device? <button type="button" class="devices-link" onClick={() => onMode("scan")}>Scan its code instead</button></>
            : <>Can't scan with this one? <button type="button" class="devices-link" onClick={() => onMode("show")}>Show this browser's code instead</button></>}
        </p>
      </section>
    </>
  )
}

function DeviceGone() {
  return (
    <>
      <header class="screen-head"><a class="button small" href="#/devices">‹ Your devices</a><h2>Device</h2><span /></header>
      <p class="settings-note muted small">This device isn't one of yours here any more, or it's still loading.</p>
    </>
  )
}
