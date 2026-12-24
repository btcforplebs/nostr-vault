// A key with its Copy button: the locked key on the copy-and-sign-out screen (screens/LocalKeyExit.jsx).
import { useRef, useState } from "preact/hooks"
import { copyText } from "../net/copy-text.js"
if (import.meta.env) import("../styles/onboarding.css")

export { painted } from "./painted.js"

export function KeyCard({ title, caption, value, secret = false }) {
  const [said, setSaid] = useState("Copy")
  const shown = useRef(null)
  const copy = async () => {
    // Not copied: the key is left selected, so it can still be copied by hand (the line under it says so).
    const ok = await copyText(value, shown.current)
    setSaid(ok ? "Copied" : "Not copied")
    if (ok) setTimeout(() => setSaid("Copy"), 1500)
  }
  return (
    <section class={secret ? "onboard-card onboard-key secret" : "onboard-card onboard-key"}>
      <div class="onboard-key-head">
        <h2>{title}</h2>
        <button type="button" class="small" onClick={copy} aria-label={`Copy ${title.toLowerCase()}`}>{said}</button>
      </div>
      <p>{caption}</p>
      {/* The npub only needs recognising; the nsec has to be readable in full to write it down. */}
      <code class={secret ? "onboard-key-value full" : "onboard-key-value"} ref={shown} translate="no" spellcheck={false}>{value}</code>
      {said === "Not copied" && <p class="error small" role="alert">This browser didn't allow the copy. The key is selected: copy it with Ctrl+C, or press and hold it.</p>}
      {secret && <p class="onboard-warn">Nobody can recover it for you, not even us.</p>}
    </section>
  )
}
