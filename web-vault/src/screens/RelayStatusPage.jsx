// One relay's page (RESEARCH/NV_RELAYS_PAGE_PLAN_2026_11_29.md §3, W-O10), opened by tapping a row on Settings ›
// Relays ("#/settings/relays/<url>"): Status, Sign-in, Use it for and Log, then Remove from all lists. The words are
// net/relay-row-status.js's and the one-page plan's (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §2). Use it for
// edits RelaysPage's draft (all three lists): nothing is published until Save. `Sign in now`
// (W-O9, net/relay-auth.js) shows on one of your own relays that asked to sign in when the app won't sign by itself:
// a bunker account, or a sign-in the signer declined. A tap signs in once and re-sends the reads it refused. Twin of iPhone/Mac RelayStatusPage.swift and Android RelayStatusScreen.kt.
import { useEffect, useState } from "preact/hooks"
import { getRelayStatus, subscribe } from "../net/relay-status.js"
import { isRecommended } from "../net/relay-warnings.js"
import { STATUS_WORDS as W, rowStatus, signInLine, logLines, logText, clock } from "../net/relay-row-status.js"
import { canSignInNow, signInNow } from "../net/relay-auth.js"
import { pool } from "../net/pool.js"

/** The Sign-in section's button (plan §4 question 1, Logen 2026-11-29). */
export const SIGN_IN_NOW = "Sign in now"
/** §2's words for the parts this page says differently from relay-row-status.js. */
export const PAGE_WORDS = {
  speed: "Speed from here",
  useFor: "Use it for",
  posts: "My posts go here",
  read: "I read here",
  messages: "My messages arrive here",
  useForFooter: "Changes wait for Save on the Relays page.",
  remove: "Remove from all lists",
}
const ASKED = new Set(["asked", "declined", "refused"])

/** Re-render when any relay's live status changes (relay-status.js batches them per tick). */
export function useRelayStatusBook() {
  const [, setTick] = useState(0)
  useEffect(() => subscribe(() => setTick(t => t + 1)), [])
  return getRelayStatus
}

const host = url => url.replace(/^wss:\/\//, "")

/** The row's host with its dot and line, and the Signed in badge (RelaysSimple's rows and this page's head). */
export function RelayStatusName({ url, status }) {
  return (
    <span class="settings-title relay-name" title={url}>
      <span class="relay-name-head">
        <span class="mono">{host(url)}</span>
        {status.badge && <span class="tag on relay-signed-in">{status.badge}</span>}
      </span>
      <span class={`relay-probe ${status.tone}`} role="status"><span class="relay-dot" aria-hidden="true" />{status.text}</span>
    </span>
  )
}

/**
 * `row`: the relay's draft row ({ url, read, write }) when it's in your relay list, else null; `inMessages`: it's in
 * your messages list; `probe`: its probe result; `onCheck()`: probe it again; `setJob(job, on)` ("write" | "read" |
 * "messages"), `onRemove()`: edit the draft (absent when read-only).
 */
export function RelayStatusPage({ url, row, inMessages, probe, onCheck, setJob, onRemove, locked, checking, net = pool }) {
  const get = useRelayStatusBook()
  const live = get(url)
  const [signing, setSigning] = useState(false)
  const offerSignIn = ASKED.has(live.signIn) && canSignInNow(url)
  const signInTap = async () => {
    if (signing) return
    setSigning(true)
    try { await signInNow(url, net) } finally { setSigning(false) }
  }
  const status = rowStatus({ on: true, probe, live })
  const signIn = signInLine(live)
  const lines = logLines(live.log)
  const [copied, setCopied] = useState(false)
  useEffect(() => { globalThis.scrollTo?.(0, 0) }, [url])
  const copy = async () => {
    try { await navigator.clipboard.writeText(logText(url, live.log)); setCopied(true); setTimeout(() => setCopied(false), 1500) } catch {}
  }
  const speed = probe?.ms != null ? `${probe.ms} ms` : probe?.why ?? (live.speedMs != null ? `${live.speedMs} ms` : "…")
  return (
    <div class="relay-status-page">
      <a class="button small relay-status-back" href="#/settings/relays">‹ Relays</a>
      <div class="settings-row static relay-status-head">
        <RelayStatusName url={url} status={status} />
        {isRecommended(url) && <span class="tag on relay-recommended">Recommended</span>}
      </div>

      <section class="settings-group">
        <div class="section-label">{W.status}</div>
        <div class="settings-row static"><span class="settings-title">{status.online === false ? W.down : status.online ? W.online : W.connecting}</span></div>
        <div class="settings-row static"><span class="settings-title">{PAGE_WORDS.speed}</span><span class="settings-value muted">{speed}</span></div>
        {live.state === "online" && live.since
          ? <div class="settings-row static"><span class="settings-title">{W.since(clock(live.since))}</span></div>
          : live.lastError && <div class="settings-row static"><span class="settings-title">{W.lastError}</span><span class="settings-value muted relay-status-error">{live.lastError}</span></div>}
      </section>

      <section class="settings-group">
        <div class="section-label">{W.signIn}</div>
        <div class="settings-row static"><span class={`relay-probe ${signIn.tone}`}><span class="relay-dot" aria-hidden="true" />{signIn.text}</span></div>
        {offerSignIn && <div class="settings-note row"><button type="button" disabled={signing} aria-busy={signing || undefined} onClick={signInTap}>{SIGN_IN_NOW}</button></div>}
        <p class="settings-note muted small">{W.signInFooter}</p>
      </section>

      <section class="settings-group">
        <div class="section-label">{PAGE_WORDS.useFor}</div>
        <JobRow label={PAGE_WORDS.posts} on={!!row?.write} disabled={locked || !setJob} onChange={on => setJob("write", on)} />
        <JobRow label={PAGE_WORDS.read} on={!!row?.read} disabled={locked || !setJob} onChange={on => setJob("read", on)} />
        <JobRow label={PAGE_WORDS.messages} on={!!inMessages} disabled={locked || !setJob} onChange={on => setJob("messages", on)} />
        <p class="settings-note muted small">{PAGE_WORDS.useForFooter}</p>
      </section>

      <section class="settings-group relay-log">
        <div class="section-label">{W.log}</div>
        {lines.length ? <ol class="relay-log-lines mono">{lines.map((l, i) => <li key={i}>{l}</li>)}</ol>
          : <p class="settings-note muted small">{W.noLog}</p>}
        <div class="settings-note row">
          <button type="button" disabled={!lines.length} onClick={copy}>{copied ? W.copied : W.copy}</button>
          <button type="button" disabled={checking} aria-busy={checking || undefined} onClick={onCheck}>{W.check}</button>
        </div>
        <p class="settings-note muted small">{W.logFooter}</p>
      </section>

      {(row?.read || row?.write || inMessages) && onRemove && <div class="settings-note row"><button type="button" class="danger" disabled={locked} onClick={onRemove}>{PAGE_WORDS.remove}</button></div>}
    </div>
  )
}

const JobRow = ({ label, on, disabled, onChange }) => (
  <label class="settings-row static relay-job-row">
    <span class="settings-title">{label}</span>
    <input type="checkbox" role="switch" aria-label={label} checked={on} disabled={disabled} onChange={e => onChange(e.currentTarget.checked)} />
  </label>
)
