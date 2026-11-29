// Settings › Relays, simple view (the default; outbox model W-O6, words §2 approved by Logen 2026-11-29, the same on
// every platform): your relays with one switch each (My posts and Mentions together) and a Recommended badge, the
// warnings, Add a relay, and Use recommended relays. The grid is under Advanced (RelaysPage.jsx). It edits RelaysPage's
// draft: nothing is published until Save. Twin of iPhone/Mac RelaysSimpleView.swift and Android RelaysSimpleScreen.kt.
import { relayWarnings, isRecommended, recommendedRows } from "../net/relay-warnings.js"

export const SIMPLE_WORDS = {
  intro: "Relays carry your posts and messages. Nostr Vault picks good ones for you.",
  yours: "Your relays",
  yoursFooter: "Your posts go here, and people reach you here. Other apps find you through this list.",
  badge: "Recommended",
  add: "Add a relay",
  reset: "Use recommended relays",
  resetConfirm: "Replace your relays with the recommended set? Relays you added are turned off, not deleted.",
  advanced: "Advanced",
}

/** One switch per relay: on = My posts + Mentions (both jobs), off = neither (kept here until Save drops it). */
export const setBoth = (rows, url, on) => rows.map(r => (r.url === url ? { ...r, read: on, write: on } : r))

export function RelaysSimple({ rows, setRows, probes, RelayName, locked, readOnly, typed, setTyped, add, messages, onReset,
  ask = q => globalThis.confirm(q) }) {
  const warnings = relayWarnings(rows, messages)
  const reset = () => { if (ask(SIMPLE_WORDS.resetConfirm)) { setRows(recommendedRows(rows)); onReset?.() } }
  return (
    <>
      <p class="settings-note muted small">{SIMPLE_WORDS.intro}</p>
      {warnings.length > 0 && (
        <ul class="settings-note small relay-warnings" role="status">
          {warnings.map(w => <li key={w.id} class="error">{w.text}</li>)}
        </ul>
      )}
      <div class="section-label">{SIMPLE_WORDS.yours}</div>
      {rows.map(r => (
        <label key={r.url} class="settings-row static relay-edit-row relay-simple-row">
          <span class="relay-simple-name">
            <RelayName url={r.url} result={probes[r.url]} />
            {isRecommended(r.url) && <span class="tag on relay-recommended">{SIMPLE_WORDS.badge}</span>}
          </span>
          <input type="checkbox" role="switch" aria-label={r.url.replace(/^wss:\/\//, "")} checked={r.read || r.write} disabled={locked}
            onChange={e => setRows(setBoth(rows, r.url, e.currentTarget.checked))} />
        </label>
      ))}
      <p class="settings-note muted small">{SIMPLE_WORDS.yoursFooter}</p>
      {!readOnly && (
        <>
          <form class="settings-row static relay-add" onSubmit={add}>
            <input type="text" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck={false} placeholder="relay.example.com" aria-label="Relay address" value={typed} onInput={e => setTyped(e.currentTarget.value)} disabled={locked} />
            <button type="submit" class="small" disabled={locked || !typed.trim()}>{SIMPLE_WORDS.add}</button>
          </form>
          <div class="settings-note row">
            <button type="button" disabled={locked} onClick={reset}>{SIMPLE_WORDS.reset}</button>
          </div>
        </>
      )}
    </>
  )
}
