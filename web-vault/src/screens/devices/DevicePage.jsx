// One device's page (#/devices/<hex>), plan §2.3: its name (you can change it), its kind, Connected or Last seen,
// Remove this device, and its ID at the bottom. The same layout for every kind; on the web there's nothing to copy or
// send from a browser, so the Copying and Waiting to send parts aren't here (they're the phone's and the box's).
// `row`: a device-words.js pageRows row with its status `s`. `onRemove(hex)`: DevicesPage takes it out of this
// browser's list, which reloads the page.
import { useState } from "preact/hooks"
import { addPaired } from "../../net/pair-devices.js"
import { statusWords, shortId } from "./device-words.js"

export function DevicePage({ ctx, row, now, onRenamed, onRemove }) {
  const st = statusWords(row.s, now)
  return (
    <>
      <header class="screen-head"><a class="button small" href="#/devices">‹ Your devices</a><h2>{row.title}</h2><span /></header>
      <section class="settings-group">
        <div class="settings-rows">
          <div class="settings-row">
            <span class={`device-dot ${st.dot}`} aria-hidden="true" />
            <span class="settings-title device-text"><span class="device-name">{st.text}</span><span class="muted small device-sub">{row.kind}</span></span>
          </div>
          {row.paired && row.role && <Rename ctx={ctx} row={row} onRenamed={onRenamed} />}
        </div>
      </section>
      <Remove row={row} onRemove={onRemove} />
      <DeviceId npub={row.npub} />
    </>
  )
}

/** The name pairing gave it, changed here only (this browser's list); the device keeps its own. */
function Rename({ ctx, row, onRenamed }) {
  const [name, setName] = useState(row.title)
  const [said, setSaid] = useState("")
  const save = e => {
    e.preventDefault()
    try {
      addPaired({ npub: row.npub, name: name.trim(), role: row.role }, { pubkey: ctx.session.pubkey })
      setSaid("Saved")
      onRenamed?.()
    } catch (err) { setSaid(String(err?.message ?? err)) }
  }
  return (
    <form class="settings-row device-rename" onSubmit={save}>
      <label class="settings-title"><span class="muted small">Name</span>
        <input value={name} maxLength={60} onInput={e => { setName(e.currentTarget.value); setSaid("") }} aria-label="Name" />
      </label>
      <button type="submit" class="small" disabled={!name.trim() || name.trim() === row.title}>{said || "Save"}</button>
    </form>
  )
}

function Remove({ row, onRemove }) {
  if (!row.paired) {
    // In your media server list but not linked to this browser: there's nothing here to take out.
    return (
      <p class="settings-note muted small">This browser isn't linked to it. It shows here because it's in your public photo storage list,
        which you can change in <a href="#/settings/media-servers">Media Servers</a>.</p>
    )
  }
  const go = () => {
    if (!confirm(`Remove ${row.title}? It can't reach this browser any more until you add it again. The page reloads.`)) return
    onRemove(row.hex)
  }
  return (
    <section class="settings-group">
      <div class="settings-rows"><button type="button" class="settings-row device-remove" onClick={go}>Remove this device</button></div>
    </section>
  )
}

/** The device's ID, small, at the bottom (plan §2.3). */
export function DeviceId({ npub, label = "Device ID" }) {
  const [copied, setCopied] = useState(false)
  if (!npub) return null
  const copy = () => navigator.clipboard?.writeText(npub).then(() => { setCopied(true); setTimeout(() => setCopied(false), 1500) }).catch(() => {})
  return (
    <section class="settings-group device-id">
      <div class="section-label">{label}</div>
      <div class="settings-rows">
        <div class="settings-row">
          <span class="settings-title mono" title={npub}>{shortId(npub)}</span>
          <button type="button" class="small" onClick={copy}>{copied ? "Copied" : "Copy"}</button>
        </div>
      </div>
    </section>
  )
}
