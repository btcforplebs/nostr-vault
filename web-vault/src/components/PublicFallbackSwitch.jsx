// Settings › Feed › "Also look on public relays (Primal, Snort, btcforplebs)" (net/public-fallback.js), off by default.
// The Following card's answer shows here, and changing it here answers the card. Its note is the Section's footer.
import { useEffect, useState } from "preact/hooks"
import { PUBLIC_FALLBACK_LABEL, onPublicFallback, publicFallbackOn, setPublicFallback } from "../net/public-fallback.js"

export function PublicFallbackSwitch() {
  const [on, setOn] = useState(() => publicFallbackOn())
  useEffect(() => onPublicFallback(setOn), [])
  return (
    <label class="settings-row static notify-switch public-fallback-row">
      <span class="settings-title">{PUBLIC_FALLBACK_LABEL}</span>
      <input type="checkbox" role="switch" checked={on} onChange={e => setPublicFallback(e.currentTarget.checked)} />
    </label>
  )
}
