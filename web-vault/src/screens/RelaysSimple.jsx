// Settings › Relays' three lists (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md §1): Where your posts go (Outbox),
// Where you read (Inbox), Where your messages arrive (DM inbox). A relay in two or three lists shows in each. Each row
// has its dot and status word and opens the relay's page (RelayStatusPage.jsx); Remove takes it out of that list only,
// and the row stays struck through with Undo until Save. Each list has its own Add. Everything edits RelaysPage's one
// draft: nothing is published until Save. Twin of iPhone/Mac RelaysSimpleView.swift and Android RelaysSimpleScreen.kt.
import { useState } from "preact/hooks"
import { relayUrl, relayUrlError, sameRelay } from "../net/list-edit.js"
import { isRecommended, relayWarnings } from "../net/relay-warnings.js"
import { rowStatus, relayPageHash } from "../net/relay-row-status.js"
import { RelayStatusName, useRelayStatusBook } from "./RelayStatusPage.jsx"
import { RELAYS_WORDS as W, HEALTH_WORDS, JOB, sectionRows, setRowJob, setMessage, host } from "./settings/relays-draft.js"

/** `rows`/`saved`: the 10002 draft and its published copy; `urls`/`savedUrls`: the same for 10050. `onFix(fix)`: an
 *  empty list's Add recommended relays (the health line's fix). */
export function RelaysSimple({ rows, saved, urls, savedUrls, setRows, setUrls, probes, locked, fixLocked = locked, readOnly, onFix }) {
  const live = useRelayStatusBook()
  const status = url => rowStatus({ probe: probes[url], live: live(url) })
  const asRows = list => list.map(url => ({ url }))
  // The thin-list warnings stay, under their own list (same words); the empty ones are the health line's.
  const warn = relayWarnings(rows, urls.length)
  const note = id => warn.find(w => w.id === id)?.text
  const lists = [
    { id: "posts", words: W.posts, entries: sectionRows(rows, saved, JOB.posts), set: (url, on) => setRows(setRowJob(rows, url, JOB.posts, on)), fix: "posts", warning: note("manyPosts") },
    { id: "read", words: W.read, entries: sectionRows(rows, saved, JOB.read), set: (url, on) => setRows(setRowJob(rows, url, JOB.read, on)), fix: "all", feedLink: true, warning: note("oneMentions") },
    { id: "messages", words: W.messages, entries: sectionRows(asRows(urls), asRows(savedUrls), null), set: (url, on) => setUrls(setMessage(urls, url, on)), fix: "messages", warning: note("oneMessages") },
  ]
  return lists.map(l => <RelayListSection key={l.id} {...l} status={status} locked={locked} fixLocked={fixLocked} readOnly={readOnly} onFix={onFix} />)
}

function RelayListSection({ id, words, entries, set, fix, feedLink, warning, status, locked, fixLocked, readOnly, onFix }) {
  const [typed, setTyped] = useState("")
  const [err, setErr] = useState("")
  const add = e => {
    e.preventDefault()
    const url = relayUrl(typed)
    if (!url) { setErr(relayUrlError(typed)); return }
    set(entries.find(x => sameRelay(x.url, url))?.url ?? url, true); setTyped(""); setErr("")
  }
  const head = `relays-${id}`
  return (
    <section class="settings-group relay-list relays-section" aria-labelledby={head}>
      <h3 class="section-label relays-head" id={head}>
        <span>{words.title}</span><span class="sr-only">, </span><span class="relays-nostr">{words.nostr}</span>
      </h3>
      {!entries.length && (
        <div class="settings-row static relays-none">
          <span class="settings-title muted">{W.none}</span>
          {!readOnly && <button type="button" class="small" disabled={fixLocked} onClick={() => onFix?.(fix)}>{HEALTH_WORDS.fix}</button>}
        </div>
      )}
      {entries.map(({ url, removed }) => {
        const s = status(url)
        return (
          <div key={url} class={`settings-row static relay-edit-row relay-simple-row${removed ? " relay-removed" : ""}`}>
            <a class="relay-simple-open" href={relayPageHash(url)} aria-label={`${host(url)}, ${removed ? "removed" : s.text}, opens relay page`}>
              <span class="relay-simple-name">
                <RelayStatusName url={url} status={s} />
                {isRecommended(url) && <span class="tag on relay-recommended">{W.recommended}</span>}
              </span>
              <span class="relay-chevron" aria-hidden="true">›</span>
            </a>
            {!readOnly && (removed
              ? <button type="button" class="small" disabled={locked} aria-label={`${W.undo}: ${host(url)}`} onClick={() => set(url, true)}>{W.undo}</button>
              : <button type="button" class="small relay-remove" disabled={locked} aria-label={`${W.remove} ${host(url)} from ${words.title.toLowerCase()}`} onClick={() => set(url, false)}>{W.remove}</button>)}
          </div>
        )
      })}
      {!readOnly && (
        <form class="settings-row static relay-add" onSubmit={add}>
          <input type="text" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck={false} placeholder="relay.example.com"
            aria-label={`${W.add}: ${words.title}`} value={typed} onInput={e => setTyped(e.currentTarget.value)} disabled={locked} />
          <button type="submit" class="small" disabled={locked || !typed.trim()}>{W.addButton}</button>
        </form>
      )}
      {err && <p class="settings-note small error">{err}</p>}
      {warning && <p class="settings-note small relays-warning">{warning}</p>}
      <p class="settings-note muted small">{words.footer}</p>
      {feedLink && <p class="settings-note muted small">{W.missingPosts} <a href="#/settings/feed">{W.feedLink}</a></p>}
    </section>
  )
}
