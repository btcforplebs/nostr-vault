// Your devices › More options (plan §2.2), folded by default: Connect to my devices (the link's on/off, which turns
// itself on with your first device), this browser's Device ID, and Add by ID for a device that can't scan. The link's
// own status lines sit under Connection details for when something needs checking.
//
// The FIPS panel (web-relay/src/fips/panel.js) drives these by id: #fipsOwners (the linked devices' IDs, kept hidden),
// #fipsSave (saves them and reloads the page), #fipsStart (starts or stops the link; it names itself "Start mesh" or
// "Stop mesh", so it stays hidden and the switch here follows it), #fipsStatus and #sfips. `panel`: a ref that gets
// { edit } so a device's page can take one out. Every edit starts from the list in storage, never from what the hidden
// box held since mount (Tron #3545 M1).
import { useEffect, useRef, useState } from "preact/hooks"
import { xOnly } from "../../../../web-relay/src/fips/owners.js"
import { ownerBoxText } from "../../net/pair-devices.js"
import { DeviceId } from "./DevicePage.jsx"

const RUNNING = "Stop mesh" // what panel.js writes on #fipsStart while the link runs

export function DevicesMoreOptions({ id, panel, account }) {
  const owners = useRef(null), save = useRef(null), start = useRef(null)
  const [on, setOn] = useState(false)
  // `change`: the current IDs -> the new IDs, or a string (an error) to leave everything as it was.
  const edit = change => {
    const box = owners.current
    box.value = ownerBoxText(account)
    const next = change(box.value.split(/\s+/).filter(Boolean))
    if (typeof next === "string") return next
    box.value = next.join("\n")
    save.current.click()
  }
  useEffect(() => {
    panel.current = { edit }
    const b = start.current
    const look = () => setOn(b.textContent === RUNNING)
    const watch = new MutationObserver(look)
    watch.observe(b, { childList: true, characterData: true, subtree: true })
    look()
    return () => watch.disconnect()
  }, [])
  return (
    <details class="devices-more">
      <summary class="section-label">More options</summary>
      <section class="settings-group">
        <div class="settings-rows">
          <label class="settings-row notify-switch">
            <span class="settings-title">Connect to my devices</span>
            <input type="checkbox" role="switch" checked={on} onChange={() => start.current.click()} />
          </label>
        </div>
        <p class="settings-note muted small">Turns on by itself when you add a device. Turn it off and this browser stops linking until you turn it on again.</p>
      </section>
      <DeviceId npub={id} label="This device's ID" />
      <AddById edit={edit} account={account} own={id} />
      <details class="devices-details">
        <summary class="muted small">Connection details</summary>
        <pre id="fipsStatus" class="devices-status" />
      </details>
      <textarea id="fipsOwners" ref={owners} hidden aria-hidden="true" />
      <button id="fipsSave" ref={save} type="button" hidden>Save</button>
      <button id="fipsStart" ref={start} type="button" hidden>Start mesh</button>
      <span id="sfips" hidden />
    </details>
  )
}

/** A device that can't scan: paste its Device ID (from its own Your devices › More options). The page reloads to add it. */
function AddById({ edit, account, own }) {
  const [text, setText] = useState("")
  const [error, setError] = useState("")
  const add = e => {
    e.preventDefault()
    const hex = xOnly(text)
    if (!hex) return setError("That isn't a Device ID. It starts with npub1.")
    if (hex === account) return setError("That's your account, not a device. Copy the ID from the other device's More options.")
    if (own && hex === xOnly(own)) return setError("That's this browser's own ID. Paste the other device's ID here.")
    const error = edit(list => (list.includes(hex) ? "That device is already one of yours." : [...list, hex]))
    if (error) setError(error)
  }
  return (
    <section class="settings-group">
      <div class="section-label">Add by ID</div>
      <form class="settings-rows" onSubmit={add}>
        <div class="settings-row">
          <input class="settings-title mono" value={text} placeholder="npub1…" aria-label="Device ID" onInput={e => { setText(e.currentTarget.value); setError("") }} />
          <button type="submit" class="small" disabled={!text.trim()}>Add</button>
        </div>
      </form>
      <p class={`settings-note small ${error ? "error" : "muted"}`} role={error ? "alert" : undefined}>{error || "Use the Device ID from the other device's Your devices › More options. It's that device's own key, never your account."}</p>
    </section>
  )
}
