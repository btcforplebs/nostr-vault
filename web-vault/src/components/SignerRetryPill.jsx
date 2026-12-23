// "Still trying your signer… Cancel" (iPhone SignerWaitPill, PillLaneStack.swift): shown while a request your remote
// signer hasn't answered is being asked again (signer/signer-retry.js). It sits in the open dialog when there is one,
// since the page behind a dialog takes no taps.
import { render } from "preact"
import { useEffect, useState } from "preact/hooks"
import { cancelSignerRetries, onSignerRetries, stillTrying } from "../signer/signer-retry.js"

if (import.meta.env) import("../styles/toast.css")

export function SignerRetryPill() {
  const [on, setOn] = useState(stillTrying)
  useEffect(() => { const off = onSignerRetries(() => setOn(stillTrying())); setOn(stillTrying()); return off }, [])
  if (!on) return null
  return (
    <div class="toasts signer-retry">
      <div class="toast toast-has-action" role="status">
        <span class="signer-spin" aria-hidden="true" />
        <span aria-label="Your signer hasn't answered yet. Still trying.">Still trying your signer…</span>
        <button type="button" class="toast-action" title="Stops asking your signer. Nothing is sent." onClick={e => { e.stopPropagation(); cancelSignerRetries() }}>Cancel</button>
      </div>
    </div>
  )
}

/** Puts the pill on the page, whatever screen is open. Called once by main.jsx. */
export function mountSignerRetryPill() {
  const host = document.createElement("div")
  let timer = null
  const place = () => {
    const over = [...document.querySelectorAll("dialog:modal")].at(-1) ?? document.body
    if (host.parentNode !== over) over.appendChild(host)
  }
  place()
  render(<SignerRetryPill />, host)
  // A dialog can open or close while the signer is still being asked.
  onSignerRetries(() => {
    clearInterval(timer)
    timer = stillTrying() ? setInterval(place, 300) : null
    place()
  })
}
