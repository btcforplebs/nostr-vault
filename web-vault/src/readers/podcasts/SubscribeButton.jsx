// Subscribe / Subscribed on a show page (Audio plan B6). A read-only sign-in sees why it can't, and a list whose
// private part this sign-in can't open is never written over.
import { useEffect, useState } from "preact/hooks"
import { canEditSubscriptions, loadSubscriptions, onSubscriptions, subscribe, subscriptionsState, unsubscribe } from "./podcast-subscription-store.js"
import { hasSub } from "./podcast-subscriptions.js"

export function SubscribeButton({ ctx, sub }) {
  const [s, setS] = useState(subscriptionsState)
  const [error, setError] = useState("")
  useEffect(() => { loadSubscriptions(ctx); return onSubscriptions(setS) }, [ctx?.session?.pubkey])
  const on = hasSub(s.list, sub)
  if (ctx?.signer?.readOnly) return <p class="muted small">Sign in with your key to subscribe.</p>
  const tap = async () => {
    setError("")
    try { await (on ? unsubscribe(ctx, sub) : subscribe(ctx, sub)) } catch (e) { setError(String(e?.message ?? e)) }
  }
  return (
    <div class="podcast-subscribe">
      <button type="button" class={on ? "secondary" : "primary"} disabled={s.saving || !canEditSubscriptions(ctx, s)} onClick={tap}>
        {s.saving ? "Saving…" : on ? "Subscribed" : "Subscribe"}
      </button>
      {error && <p class="status-line small">{error}</p>}
    </div>
  )
}
