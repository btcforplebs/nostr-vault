// Settings › Privacy › Podcasts: "Share my shows" (Audio plan B6; moved here from the Podcasts page by Logen
// 2026-12-01, its only home, off by default). On: your kind 10054 subscriptions are public tags other apps and your
// followers' Podcasts pages read. Off: they sit NIP-44-encrypted to your own key (podcast-subscription-store.js).
import { useEffect, useState } from "preact/hooks"
import { Section } from "./Section.jsx"
import { canEditSubscriptions, loadSubscriptions, onSubscriptions, setShared, subscriptionsState } from "../../readers/podcasts/podcast-subscription-store.js"

export const SHARE_ON_NOTE = "Anyone can see the shows you subscribe to, and your followers' apps can suggest them."
export const SHARE_OFF_NOTE = "Your shows are encrypted to your key. Only your sign-ins can read them."

export function PodcastSharingSection({ ctx }) {
  const [s, setS] = useState(subscriptionsState)
  const [error, setError] = useState("")
  useEffect(() => { loadSubscriptions(ctx); return onSubscriptions(setS) }, [ctx?.session?.pubkey])
  const flip = async on => {
    setError("")
    try { await setShared(ctx, on) } catch (e) { setError(String(e?.message ?? e)) }
  }
  return (
    <Section label="Podcasts" note={s.shared ? SHARE_ON_NOTE : SHARE_OFF_NOTE}>
      <label class="settings-row static notify-switch">
        <span class="settings-title">Share my shows</span>
        <input type="checkbox" role="switch" checked={s.shared} disabled={!!ctx?.signer?.readOnly || s.saving || !canEditSubscriptions(ctx, s)}
          onChange={e => flip(e.currentTarget.checked)} />
      </label>
      {error && <p class="status-line small">{error}</p>}
    </Section>
  )
}
