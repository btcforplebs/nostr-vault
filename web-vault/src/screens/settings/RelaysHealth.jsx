// Settings › Relays' health line (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §3): one line at the top saying in
// plain words whether it all works, with one button when it doesn't. The words and the rule are relays-draft.js
// relaysHealth. The fix asks once, then adds the recommended relays and publishes (Logen Q1, 2026-12-11): it adds,
// never replaces. A live region, so a screen reader hears a change once.
import { Dialog } from "../../components/Moderation.jsx"
import { HEALTH_WORDS as H, fixCarries, host } from "./relays-draft.js"

export function RelaysHealth({ health, onFix, onCheck, locked, readOnly }) {
  return (
    <div class={`settings-row static relay-summary relays-health ${health.tone}`} role="status" aria-live="polite">
      <span class={`relay-probe ${health.tone}`}><span class="relay-dot" aria-hidden="true" /><span class="settings-title">{health.text}</span></span>
      {(health.fix || health.check) && (
        <span class="relays-health-actions">
          {health.check && <button type="button" class="small" onClick={onCheck}>{H.checkAgain}</button>}
          {health.fix && !readOnly && <button type="button" class="small primary" disabled={locked} onClick={() => onFix(health.fix)}>{H.fix}</button>}
        </span>
      )}
    </div>
  )
}

/** The fix's one confirm: which relays, what they'll carry, and whether other unsaved changes go out with them. */
export function RelaysFixDialog({ added, fix, others, busy, onConfirm, onClose }) {
  return (
    <Dialog label={H.confirmTitle(added.map(host))} onClose={onClose}>
      <h3>{H.confirmTitle(added.map(host))}</h3>
      <p>{H.confirmBody(fixCarries(fix))}</p>
      {others > 0 && <p class="muted small">{H.confirmAlso(others)}</p>}
      <div class="mod-row">
        <button type="button" onClick={onClose} disabled={busy}>{H.cancel}</button>
        <button type="button" class="primary" onClick={onConfirm} disabled={busy} aria-busy={busy || undefined}>{H.confirm}</button>
      </div>
    </Dialog>
  )
}

/** The Save bar's confirm (§1.1): one sheet for both lists, no kind numbers. */
export function RelaysPublishDialog({ words, busy, onConfirm, onClose }) {
  return (
    <Dialog label={words.publishTitle} onClose={onClose}>
      <h3>{words.publishTitle}</h3>
      <p>{words.publishBody}</p>
      <div class="mod-row">
        <button type="button" onClick={onClose} disabled={busy}>{words.keepEditing}</button>
        <button type="button" class="primary" onClick={onConfirm} disabled={busy} aria-busy={busy || undefined}>{words.publish}</button>
      </div>
    </Dialog>
  )
}
