// The Relays feed's two empty states (Apple RelaysFeedView.emptyState, Android RelaysFeed): an icon, a title, a line,
// and a "Choose relays" button that opens the picker in RelaysBar (by a window event, so the bar keeps its own state),
// plus "Retry" once relays are picked.
import { openRelayPicker, relaysEmptyText } from "../net/relays-empty.js"

const RELAY_ICON = "M4 4h16v6H4zM4 14h16v6H4zM8 7h.01M8 17h.01"
const TRAY_ICON = "M22 12h-6l-2 3h-4l-2-3H2M5.45 5.11 2 12v6a2 2 0 0 0 2 2h16a2 2 0 0 0 2-2v-6l-3.45-6.89A2 2 0 0 0 16.76 4H7.24a2 2 0 0 0-1.79 1.11z"

export function RelaysEmpty({ picked, everyone, onRetry, busy = false }) {
  const { title, line } = relaysEmptyText({ picked, everyone })
  return (
    <div class="empty relays-empty">
      <svg viewBox="0 0 24 24" width="40" height="40" fill="none" stroke="currentColor" stroke-width="1.6" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d={picked ? TRAY_ICON : RELAY_ICON} /></svg>
      <p><strong>{title}</strong></p>
      <p class="muted small">{line}</p>
      <div class="relays-empty-actions">
        <button type="button" class="primary" onClick={() => openRelayPicker()}>Choose relays</button>
        {picked && onRetry && <button type="button" disabled={busy} aria-busy={busy || undefined} onClick={onRetry}>Retry</button>}
      </div>
    </div>
  )
}
