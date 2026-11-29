// Settings › Relays, simple view (the default; outbox model W-O6, words §2 approved by Logen 2026-11-29, the same on
// every platform): your relays with one switch each (My posts and Mentions together) and a Recommended badge, the
// warnings, Add a relay, and Use recommended relays. The grid is under Advanced (RelaysPage.jsx). It edits RelaysPage's
// draft: nothing is published until Save. Twin of iPhone/Mac RelaysSimpleView.swift and Android RelaysSimpleScreen.kt.
// Each row has a dot, a status line and a Signed in badge, and opens the relay's page (RelayStatusPage.jsx); "N of M
// relays online" is at the top (W-O10, RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3).
import { relayWarnings, isRecommended, recommendedRows } from "../net/relay-warnings.js"
import { rowStatus, onlineSummary, relayPageHash } from "../net/relay-row-status.js"
import { RelayStatusName, useRelayStatusBook } from "./RelayStatusPage.jsx"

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

export function RelaysSimple({ rows, setRows, probes, locked, readOnly, typed, setTyped, add, messages, onReset,
  ask = q => globalThis.confirm(q) }) {
  const warnings = relayWarnings(rows, messages)
  const live = useRelayStatusBook()
  const statuses = rows.map(r => rowStatus({ on: r.read || r.write, probe: probes[r.url], live: live(r.url) }))
  const summary = onlineSummary(statuses)
  const reset = () => { if (ask(SIMPLE_WORDS.resetConfirm)) { setRows(recommendedRows(rows)); onReset?.() } }
  return (
    <>
      {summary && (
        <div class="settings-row static relay-summary" role="status">
          <span class={`relay-probe ${summary.tone}`}><span class="relay-dot" aria-hidden="true" /><span class="settings-title">{summary.text}</span></span>
        </div>
      )}
      <p class="settings-note muted small">{SIMPLE_WORDS.intro}</p>
      {warnings.length > 0 && (
        <ul class="settings-note small relay-warnings" role="status">
          {warnings.map(w => <li key={w.id} class="error">{w.text}</li>)}
        </ul>
      )}
      <div class="section-label">{SIMPLE_WORDS.yours}</div>
      {rows.map((r, i) => (
        <div key={r.url} class="settings-row static relay-edit-row relay-simple-row">
          <a class="relay-simple-open" href={relayPageHash(r.url)} aria-label={`${r.url.replace(/^wss:\/\//, "")}: ${statuses[i].text}`}>
            <span class="relay-simple-name">
              <RelayStatusName url={r.url} status={statuses[i]} />
              {isRecommended(r.url) && <span class="tag on relay-recommended">{SIMPLE_WORDS.badge}</span>}
            </span>
            <span class="relay-chevron" aria-hidden="true">›</span>
          </a>
          <input type="checkbox" role="switch" aria-label={r.url.replace(/^wss:\/\//, "")} checked={r.read || r.write} disabled={locked}
            onChange={e => setRows(setBoth(rows, r.url, e.currentTarget.checked))} />
        </div>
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
