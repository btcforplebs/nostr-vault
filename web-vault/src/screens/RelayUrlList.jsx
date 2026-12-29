// One plain relay list (kind 10050 your DM inbox, NIP-17; 10006 your blocked relays, NIP-51): `useUrlList` loads it and
// keeps its draft; `RelayUrlList` draws it with Remove, an Add field, and Save and publish (Settings › Relays ›
// Advanced › Blocked relays). The Relays page uses the hook alone for 10050, under its one Save bar. Draws early and
// locks editing until the newest copy is known, as RelaysPage.
import { useEffect, useRef, useState } from "preact/hooks"
import { publishList, ListNotSaved, NO_RELAY_LIST, relayUrl, relayUrlError, urlEntries, urlTags, addUrl, removeUrl, sameRows, neverConnectProblem, publishedLine } from "../net/list-edit.js"
import { SkeletonList } from "../components/Loading.jsx"
import { cachedList, keepList } from "../net/relays-open-cache.js"
import { rebased } from "./settings/relays-draft.js"

export const NEEDS_ONE = "Keep at least one relay, or nobody knows where to send your messages."

/** A list's load, draft and Save. `save({ also, urls })` publishes the draft (or `urls`) and returns the status line; it throws as
 *  publishList does, after putting a newer copy it found in the draft. */
export function useUrlList(ctx, kind, { needsOne = false } = {}) {
  const [loaded, setLoaded] = useState(null) // { event, checked, pending, noRelayList }
  const [urls, setUrls] = useState([])
  const base = useRef(undefined) // the event the draft was last put on
  const [asks, setAsks] = useState(0) // reload(): read the list again
  useEffect(() => {
    // Read again, a newer copy goes under what was changed on screen (relays-draft.js rebased).
    const arrived = r => {
      const was = urlEntries(base.current), now = urlEntries(r.event)
      base.current = r.event
      setLoaded(r); setUrls(urls => rebased(urls, was, now))
    }
    cachedList(ctx, kind, { on: ({ event }) => arrived({ event, checked: false, pending: true }) }).then(arrived).catch(() => arrived({ event: base.current, checked: false }))
  }, [kind, asks])
  const saved = urlEntries(loaded?.event)
  const dirty = !!loaded && !sameRows(urls, saved)
  const problem = needsOne && loaded && !urls.length ? NEEDS_ONE : ""
  const save = async ({ also, urls: next = urls, confirmedNoList = false } = {}) => {
    try {
      const { event, relays } = await publishList(ctx, kind, urlTags(next, loaded.event), { previous: loaded.event, also, confirmedNoList })
      base.current = event; setLoaded({ event, checked: true }); setUrls(urlEntries(event)); keepList(ctx, kind, event)
      return publishedLine(relays)
    } catch (e) {
      if (e instanceof ListNotSaved && e.checked) { base.current = e.latest; setLoaded({ event: e.latest, checked: true }); setUrls(urlEntries(e.latest)); keepList(ctx, kind, e.latest) }
      throw e
    }
  }
  return { loaded, urls, setUrls, saved, dirty, problem, save, discard: () => setUrls(saved), reload: () => setAsks(n => n + 1) }
}

export function RelayUrlList({ ctx, kind, title, note, empty, needsOne = false, removeLabel = "Remove" }) {
  const readOnly = !!ctx.signer?.readOnly
  const list = useUrlList(ctx, kind, { needsOne })
  const { loaded, urls, setUrls, dirty, problem } = list
  const [typed, setTyped] = useState("")
  const [busy, setBusy] = useState(false)
  const [status, setStatus] = useState("")
  const [err, setErr] = useState("")
  const locked = busy || !!loaded?.pending
  const add = e => {
    e.preventDefault()
    const url = relayUrl(typed)
    if (!url) { setErr(relayUrlError(typed)); return }
    const refused = kind === 10006 ? neverConnectProblem(url) : ""
    if (refused) { setErr(refused); return }
    setUrls(addUrl(urls, url)); setTyped(""); setErr(""); setStatus("")
  }
  const save = async () => {
    setBusy(true); setErr(""); setStatus("")
    try {
      setStatus(await list.save())
      if (kind === 10006) ctx.reloadAccount?.().catch(() => {}) // the pool takes the new blocked list now
    } catch (e) { setErr(String(e?.message ?? e)) } finally { setBusy(false) }
  }

  return (
    <section class="settings-group relay-list">
      <h3 class="section-label">{title}</h3>
      <p class="settings-note muted small">{note}</p>
      {!loaded ? <SkeletonList count={2} rowClass="settings-row static" avatar={0} lines={1} label="Loading your list…" /> : <>
        {loaded.pending && <p class="settings-note muted small" role="status">Checking your relays for a newer list…</p>}
        {!loaded.checked && !loaded.pending && loaded.noRelayList && <p class="settings-note small error">{NO_RELAY_LIST}</p>}
        {!loaded.checked && !loaded.pending && !loaded.noRelayList && <p class="settings-note small error">Your relays couldn't be checked, so this may not be your newest list.</p>}
        {!urls.length && <p class="settings-note muted small">{empty}</p>}
        {urls.map(u => (
          <div key={u} class="settings-row static relay-edit-row">
            <span class="settings-title mono" title={u}>{u.replace(/^wss:\/\//, "")}</span>
            {!readOnly && <span class="settings-tags"><button type="button" class="small relay-remove" disabled={locked} aria-label={`${removeLabel} ${u}`} onClick={() => setUrls(removeUrl(urls, u))}>{removeLabel}</button></span>}
          </div>
        ))}
        {!readOnly && <>
          <form class="settings-row static relay-add" onSubmit={add}>
            <input type="text" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck={false} placeholder="relay.example.com" aria-label={`Add to ${title}`} value={typed} onInput={e => setTyped(e.currentTarget.value)} disabled={locked} />
            <button type="submit" class="small" disabled={locked || !typed.trim()}>Add</button>
          </form>
          {dirty && (
            <div class="settings-note row">
              <button class="primary" disabled={busy || !!problem || !loaded.checked} onClick={save} aria-busy={busy || undefined}>{busy ? "Publishing…" : "Save and publish"}</button>
              <button disabled={busy} onClick={() => { list.discard(); setErr("") }}>Discard changes</button>
            </div>
          )}
          {dirty && problem && <p class="settings-note small error">{problem}</p>}
        </>}
        {status && <p class="settings-note muted small">{status}</p>}
        {err && <p class="settings-note small error">{err}</p>}
      </>}
    </section>
  )
}
