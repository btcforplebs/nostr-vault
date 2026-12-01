// "Share my shows" (Audio plan B6, moved into the Podcasts filter menu by the Podcasts page plan 2026-12-01): your
// kind 10054 public or encrypted to your key, off by default (Logen 2026-12-01, call C).
import { useState } from "preact/hooks"
import { canEditSubscriptions, setShared } from "./podcast-subscription-store.js"

export function PodcastShareSwitch({ ctx, s }) {
  const [error, setError] = useState("")
  const readOnly = !!ctx?.signer?.readOnly
  const flip = async on => {
    setError("")
    try { await setShared(ctx, on) } catch (e) { setError(String(e?.message ?? e)) }
  }
  return (
    <div class="podcast-share">
      <label class="podcast-share-row">
        <span>Share my shows</span>
        <input type="checkbox" role="switch" checked={s.shared} disabled={readOnly || s.saving || !canEditSubscriptions(ctx, s)} onChange={e => flip(e.currentTarget.checked)} />
      </label>
      <p class="muted small">{s.shared ? "Anyone can see the shows you subscribe to, and your followers' apps can suggest them."
        : "Your shows are encrypted to your key. Only your sign-ins can read them."}</p>
      {error && <p class="status-line small">{error}</p>}
    </div>
  )
}
