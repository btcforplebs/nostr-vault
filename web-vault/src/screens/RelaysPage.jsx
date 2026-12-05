// Settings › Relays (iPhone RelayMatrixView, Read and Write columns): the account's relay list (NIP-65, kind 10002)
// with read and write switches per relay, Remove, and Add. Saving signs and publishes the new list. The list draws
// from Haven's copy or the first relay to answer; editing waits until the newest copy is known (`pending`, list-edit.js
// latestList: most of your relays answered, not the slowest one). Each
// relay shows whether it answers from this browser and, if not, why (net/relay-probe.js, the iPhone's RelayProbe).
// Two tabs, as the phone's: Your Relays, and Recommended (RelaysRecommended.jsx), whose Add puts a relay in the draft.
import { useEffect, useRef, useState } from "preact/hooks"
import { READ_ONLY } from "../signer/readonly.js"
import { probeLine } from "../net/relay-probe.js"
import { cachedList, keepList, cachedProbe, forgetProbe } from "../net/relays-open-cache.js"
import { RelayUrlList } from "./RelayUrlList.jsx"
import { RelaysRecommended } from "./RelaysRecommended.jsx"
import { RelaysSimple, SIMPLE_WORDS } from "./RelaysSimple.jsx"
import { RelayStatusPage, RelayStatusName, useRelayStatusBook } from "./RelayStatusPage.jsx"
import { rowStatus, relayFromHash, relayPageHash } from "../net/relay-row-status.js"
import { RECOMMENDED_RELAYS } from "../net/pool.js"
import { publishList, ListNotSaved, relayUrl, relayUrlError, relayEntries, addRelay, setJob, removeRelay, relayTags, relayProblem, sameRows, sameRelay, publishedLine } from "../net/list-edit.js"
import { SkeletonList } from "../components/Loading.jsx"

export function RelaysPage({ ctx }) {
  const readOnly = !!ctx.signer?.readOnly
  const [loaded, setLoaded] = useState(null) // { event, checked, pending }
  const [rows, setRows] = useState([])
  const [typed, setTyped] = useState("")
  const [busy, setBusy] = useState(false)
  const [status, setStatus] = useState("")
  const [err, setErr] = useState("")
  const [probes, setProbes] = useState({}) // url -> { ms } | { why }, absent while probing
  const asked = useRef(new Set())
  const [tab, setTab] = useState("relays") // "relays" | "recommended" (RelayMatrixView.Page)
  // The simple view by default; Advanced (the grid) is remembered in this browser, as the apps remember it.
  const [advanced, setAdvancedState] = useState(() => globalThis.localStorage?.getItem(ADVANCED_KEY) === "1")
  const setAdvanced = on => { setAdvancedState(on); try { globalThis.localStorage?.setItem(ADVANCED_KEY, on ? "1" : "0") } catch {} }
  const [messages, setMessages] = useState(null) // how many message relays the 10050 draft holds (warnings)
  const [messagesReset, setMessagesReset] = useState(null) // { urls, at }: Use recommended relays, for the 10050 too
  const [messageUrls, setMessageUrls] = useState([]) // the 10050 draft's relays (their rows open a relay page too)
  // "#/settings/relays/<url>" opens that relay's page (W-O10) over this one, which stays mounted so a draft survives.
  const [openUrl, setOpenUrl] = useState(() => relayFromHash(globalThis.location?.hash))
  useEffect(() => { const f = () => setOpenUrl(relayFromHash(location.hash)); addEventListener("hashchange", f); return () => removeEventListener("hashchange", f) }, [])
  const live = useRelayStatusBook()

  const early = ({ event }) => { setLoaded({ event, checked: false, pending: true }); setRows(relayEntries(event)) }
  const load = () => cachedList(ctx, 10002, { on: early }).then(r => { setLoaded(r); setRows(relayEntries(r.event)) }).catch(e => { setLoaded({ event: undefined, checked: false }); setErr(String(e?.message ?? e)) })
  useEffect(() => { load() }, [])
  // Each relay on the page probed once (an added one as it's added), all at once. The list and the probes are kept
  // 5 minutes across opens (relays-open-cache.js, P4): a second open within them asks no relay.
  const urls = rows.map(r => r.url).join(" ")
  const mounted = useRef(true)
  useEffect(() => () => { mounted.current = false }, [])
  const probe = list => {
    for (const url of list) {
      if (asked.current.has(url)) continue
      asked.current.add(url)
      cachedProbe(url).then(r => { if (mounted.current) setProbes(p => ({ ...p, [url]: r })) })
    }
  }
  useEffect(() => { probe(rows.map(r => r.url)) }, [urls])
  useEffect(() => { probe(messageUrls) }, [messageUrls.join(" ")])
  useEffect(() => { if (openUrl) probe([openUrl]) }, [openUrl])
  // Check now: forget the last answer and ask again.
  const [checking, setChecking] = useState(false)
  const checkNow = url => {
    asked.current.delete(url); setChecking(true)
    setProbes(p => { const { [url]: _, ...rest } = p; return rest })
    asked.current.add(url)
    forgetProbe(url)
    cachedProbe(url).then(r => { if (mounted.current) { setProbes(p => ({ ...p, [url]: r })); setChecking(false) } })
  }

  const saved = relayEntries(loaded?.event)
  const dirty = !sameRows(rows, saved)
  const problem = relayProblem(rows)
  const locked = readOnly || busy || !!loaded?.pending

  const add = e => {
    e.preventDefault()
    const url = relayUrl(typed)
    if (!url) { setErr(relayUrlError(typed)); return }
    setRows(addRelay(rows, url)); setTyped(""); setErr(""); setStatus("")
  }
  /** Recommended's Add: follows' relays with Read, the fastest with Read and Write (RelayMatrixView). */
  const addSuggested = (url, jobs) => {
    if (rows.some(r => sameRelay(r.url, url))) return
    setRows([...rows, { url, ...jobs }]); setErr(""); setStatus("")
  }
  const save = async () => {
    setBusy(true); setErr(""); setStatus("")
    try {
      const { event, relays } = await publishList(ctx, 10002, relayTags(rows, loaded.event), { previous: loaded.event, also: rows.filter(r => r.write).map(r => r.url) })
      setLoaded({ event, checked: true }); setRows(relayEntries(event)); keepList(ctx, 10002, event)
      setStatus(`${publishedLine(relays)} Reload to use the new list here.`)
    } catch (e) {
      if (e instanceof ListNotSaved && e.checked) { setLoaded({ event: e.latest, checked: true }); setRows(relayEntries(e.latest)); keepList(ctx, 10002, e.latest) }
      setErr(String(e?.message ?? e))
    } finally { setBusy(false) }
  }

  const saveRow = !readOnly && dirty && <>
    <div class="settings-note row">
      <button class="primary" disabled={busy || !!problem || !loaded.checked} onClick={save} aria-busy={busy || undefined}>{busy ? "Publishing…" : "Save and publish"}</button>
      <button disabled={busy} onClick={() => { setRows(saved); setErr("") }}>Discard changes</button>
    </div>
    {problem && <p class="settings-note small error">{problem}</p>}
  </>

  const openRow = openUrl ? rows.find(r => sameRelay(r.url, openUrl)) ?? null : null
  const page = openUrl && (
    <RelayStatusPage url={openUrl} row={openRow} inMessages={messageUrls.some(u => sameRelay(u, openUrl))} probe={probes[openUrl]}
      checking={checking} onCheck={() => checkNow(openUrl)} locked={locked}
      setJob={readOnly ? undefined : (job, on) => setRows(setJob(rows, openRow.url, job, on))}
      onRemove={readOnly ? undefined : () => { setRows(removeRelay(rows, openRow.url)); location.hash = "#/settings/relays" }} />
  )
  // A Messages row: the host with its dot and line, opening the relay's page.
  const messageName = u => (
    <a class="relay-simple-open" href={relayPageHash(u)}>
      <RelayStatusName url={u} status={rowStatus({ probe: probes[u], live: live(u) })} />
      <span class="relay-chevron" aria-hidden="true">›</span>
    </a>
  )

  return (
    <>
      {page}
      {page && loaded && saveRow}
      <div class="relays-main" hidden={!!openUrl}>
      <div class="segmented" role="tablist" aria-label="Relays">
        <button role="tab" aria-selected={tab === "relays"} class={tab === "relays" ? "on" : ""} onClick={() => setTab("relays")}>Your Relays</button>
        <button role="tab" aria-selected={tab === "recommended"} class={tab === "recommended" ? "on" : ""} onClick={() => setTab("recommended")}>Recommended</button>
      </div>
      {tab === "recommended" && <>
        <RelaysRecommended ctx={ctx} rows={rows} probes={probes} probe={probe} RelayName={RelayName} add={addSuggested}
          locked={!loaded || locked} readOnly={readOnly} />
        {loaded && saveRow}
        {status && <p class="settings-note muted small">{status}</p>}
        {err && <p class="settings-note small error">{err}</p>}
      </>}
      {/* Your Relays stays mounted behind Recommended (hidden, not unmounted), so an unsaved DM or Never Connect edit
          survives a look at Recommended (W4). */}
      <div class="relays-yours" hidden={tab !== "relays"}>
      {!loaded ? <SkeletonList count={4} rowClass="settings-row static" avatar={0} lines={1} label="Loading your relays…" /> : !advanced ? <>
      {loaded.pending && <p class="settings-note muted small" role="status">Checking your relays for a newer list…</p>}
      {!loaded.checked && !loaded.pending && <p class="settings-note small error">Your relays couldn't be checked, so this may not be your newest list. Go online before you change it.</p>}
      <RelaysSimple rows={rows} setRows={rows => { setRows(rows); setErr(""); setStatus("") }} probes={probes} locked={locked} readOnly={readOnly}
        typed={typed} setTyped={setTyped} add={add} messages={messages}
        onReset={() => setMessagesReset({ urls: [...RECOMMENDED_RELAYS], at: Date.now() })} />
      {!readOnly && saveRow}
      {status && <p class="settings-note muted small">{status}</p>}
      {err && <p class="settings-note small error">{err}</p>}
      </> : <>
      <p class="settings-note muted small">{ADVANCED_WORDS.intro}</p>
      {loaded.pending && <p class="settings-note muted small" role="status">Checking your relays for a newer list…</p>}
      {!loaded.checked && !loaded.pending && <p class="settings-note small error">Your relays couldn't be checked, so this may not be your newest list. Go online before you change it.</p>}
      {!loaded.event && loaded.checked && <p class="settings-note muted small">No relays yet. Add one below.</p>}
      {rows.map(r => (
        <div key={r.url} class="settings-row static relay-edit-row">
          <RelayName url={r.url} result={probes[r.url]} />
          <span class="settings-tags">
            <Job on={r.write} label="My posts" hint={ADVANCED_WORDS.posts} disabled={locked} onClick={() => setRows(setJob(rows, r.url, "write", !r.write))} />
            <Job on={r.read} label="Mentions" hint={ADVANCED_WORDS.mentions} disabled={locked} onClick={() => setRows(setJob(rows, r.url, "read", !r.read))} />
            {!readOnly && <button type="button" class="small relay-remove" disabled={locked} aria-label={`Remove ${r.url}`} onClick={() => setRows(removeRelay(rows, r.url))}>Remove</button>}
          </span>
        </div>
      ))}
      <p class="settings-note muted small">{ADVANCED_WORDS.footer}</p>
      {readOnly ? <p class="settings-note muted small">{READ_ONLY}</p> : (
        <>
          <form class="settings-row static relay-add" onSubmit={add}>
            <input type="text" inputmode="url" autocapitalize="off" autocorrect="off" spellcheck={false} placeholder="relay.example.com" aria-label="Relay address" value={typed} onInput={e => setTyped(e.currentTarget.value)} disabled={locked} />
            <button type="submit" class="small" disabled={locked || !typed.trim()}>Add</button>
          </form>
          {saveRow}
        </>
      )}
      {status && <p class="settings-note muted small">{status}</p>}
      {err && <p class="settings-note small error">{err}</p>}
      </>}
      <RelayUrlList ctx={ctx} kind={10050} title="Messages" needsOne onCount={setMessages} onUrls={setMessageUrls} reset={messagesReset}
        name={advanced ? undefined : messageName}
        note={advanced ? "Where private messages arrive. Your DM inbox (kind 10050); Messages here read from these relays too." : "Where private messages arrive. Two is safer than one."}
        empty="No messages list of yours was found, so people send to your Mentions relays." />
      {advanced && <RelayUrlList ctx={ctx} kind={10006} title="Never Connect" removeLabel="Unblock"
        note="The app won't open a connection to these, even when someone you follow uses them (your bunker's own relay excepted). Published as your blocked relay list (10006)."
        empty="No relays are on your never-connect list." />}
      <label class="settings-row static notify-switch">
        <span class="settings-title">{SIMPLE_WORDS.advanced}</span>
        <input type="checkbox" role="switch" checked={advanced} onChange={e => setAdvanced(e.currentTarget.checked)} />
      </label>
      </div>
      </div>
    </>
  )
}

/** The relay's host, with a dot and a line saying how it answers from this browser (RelayMatrixView: health dot,
 *  "120 ms", "slow", or why it didn't connect). */
function RelayName({ url, result, detail }) {
  const line = probeLine(result)
  return (
    <span class="settings-title relay-name" title={url}>
      <span class="mono">{host(url)}</span>
      <span class={`relay-probe ${line.tone}`} role="status"><span class="relay-dot" aria-hidden="true" />{line.text}{detail && ` · ${detail}`}</span>
    </span>
  )
}

/** The phone shows a relay by its host (RelayMatrix's label): the address without wss://. */
const host = url => url.replace(/^wss:\/\//, "")

const Job = ({ on, label, hint, disabled, onClick }) => (
  <button type="button" class={`tag job ${on ? "on" : ""}`} aria-pressed={on} disabled={disabled} title={hint} onClick={onClick}>{label}</button>
)

const ADVANCED_KEY = "nv-relays-advanced"
/** The grid's approved words (outbox model §2). The web saves the relay list and the message inbox with their own
 *  Save buttons, so the apps' "Save publishes both." isn't said here. */
export const ADVANCED_WORDS = {
  intro: "Each relay can do a different job. Inbox and Outbox are the Nostr names for Mentions and My posts.",
  posts: "Where your posts are published. Others read you here.",
  mentions: "Where people reach you with replies and tags.",
  footer: "My posts and Mentions are your relay list (NIP-65, kind 10002). Messages is your DM inbox (kind 10050).",
}
