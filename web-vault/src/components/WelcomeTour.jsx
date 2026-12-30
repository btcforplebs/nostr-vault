// The short tour a new account sees once, after it's in (net/first-run.js TOUR). Next, then Done; Skip or Escape
// closes it at any card. Any way out marks it done for the account, and it never shows again. The notification
// question waits until it's closed.
import { useEffect, useState } from "preact/hooks"
import { TOUR } from "../net/first-run.js"
import "../styles/first-run.css"

export function WelcomeTour({ onDone }) {
  const [i, setI] = useState(0)
  // Escape closes it as Skip does: a card over the whole app must never need the mouse to leave.
  useEffect(() => {
    const esc = e => { if (e.key === "Escape") onDone() }
    addEventListener("keydown", esc)
    return () => removeEventListener("keydown", esc)
  }, [onDone])
  const card = TOUR[i], last = i === TOUR.length - 1
  return (
    <div class="tour" role="dialog" aria-modal="true" aria-labelledby="tour-title">
      <div class="tour-card">
        <p class="tour-step muted small">{i + 1} of {TOUR.length}</p>
        <h2 id="tour-title">{card.title}</h2>
        <p>{card.body}</p>
        <div class="tour-actions">
          <button type="button" class="tour-skip" onClick={onDone}>Skip</button>
          <button type="button" class="primary" autofocus onClick={() => (last ? onDone() : setI(i + 1))}>{last ? "Done" : "Next"}</button>
        </div>
      </div>
    </div>
  )
}
