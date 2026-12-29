// Settings › Relays as one plain page (RESEARCH/NV_RELAY_SETTINGS_SIMPLE_2026_12_11.md, Logen go 2026-12-11): the
// health line, the intro, three lists (Where your posts go / Where you read: the relay list, NIP-65 kind 10002; Where
// your messages arrive: the DM inbox, kind 10050), Your Vault, Recommended, and a link to Advanced. One draft holds
// both lists and one Save bar publishes them, after one confirm. The lists draw from Haven's copy or the first relay
// to answer; editing waits until the newest copy is known (`pending`, list-edit.js latestList). Every relay on the page
// is probed once (net/relay-probe.js, kept 5 minutes by relays-open-cache.js). "#/settings/relays/<url>" opens a
// relay's page and "#/settings/relays/advanced" Advanced, over this page, which stays mounted so the draft survives.
import { useEffect, useRef, useState } from "preact/hooks"
import { READ_ONLY } from "../signer/readonly.js"
import { BOX } from "../box/BoxLink.jsx"
import { cachedList, keepList, cachedProbe, forgetProbe } from "../net/relays-open-cache.js"
import { useUrlList, NEEDS_ONE } from "./RelayUrlList.jsx"
import { RelaysRecommended } from "./RelaysRecommended.jsx"
import { RelaysSimple } from "./RelaysSimple.jsx"
import { RelayStatusPage, useRelayStatusBook } from "./RelayStatusPage.jsx"
import { RelaysHealth, RelaysFixDialog, RelaysPublishDialog } from "./settings/RelaysHealth.jsx"
import { RelaysAdvanced, ADVANCED_HASH } from "./settings/RelaysAdvanced.jsx"
import { WellKnownRelaysSection } from "./settings/WellKnownRelaysSection.jsx"
import { BoxWellKnownRelaysSection } from "./settings/BoxWellKnownRelaysSection.jsx"
import { RELAYS_WORDS as W, firstListOf, relaysHealth, fixProblem, changeCount, rebased, addRecommended, setRowJob, setMessage, startOver } from "./settings/relays-draft.js"
import { rowStatus, relayFromHash } from "../net/relay-row-status.js"
import { publishList, ListNotSaved, relayEntries, relayTags, relayProblem, sameRows, sameRelay, publishedLine } from "../net/list-edit.js"
import { useLeaveDraft } from "../components/LeaveDraft.jsx"
import { SkeletonList } from "../components/Loading.jsx"

export function RelaysPage({ ctx }) {
  const readOnly = !!ctx.signer?.readOnly
  const [loaded, setLoaded] = useState(null) // { event, checked, pending }
  const [rows, setRows] = useState([])
  const inbox = useUrlList(ctx, 10050, { needsOne: true })
  const [busy, setBusy] = useState(false)
  const [status, setStatus] = useState("")
  const [err, setErr] = useState("")
  const [probes, setProbes] = useState({}) // url -> { ms } | { why }, absent while probing
  const [asking, setAsking] = useState(null) // null | { publish: true } | { fix, rows, urls, added }
  const asked = useRef(new Set())
  const [openUrl, setOpenUrl] = useState(() => relayFromHash(globalThis.location?.hash))
  useEffect(() => { const f = () => setOpenUrl(relayFromHash(location.hash)); addEventListener("hashchange", f); return () => removeEventListener("hashchange", f) }, [])
  const advanced = openUrl === "advanced"
  const live = useRelayStatusBook()
  const [online, setOnline] = useState(globalThis.navigator?.onLine !== false)
  useEffect(() => {
    const on = () => setOnline(true), off = () => setOnline(false)
    globalThis.addEventListener?.("online", on); globalThis.addEventListener?.("offline", off)
    return () => { globalThis.removeEventListener?.("online", on); globalThis.removeEventListener?.("offline", off) }
  }, [])

  // Each copy that arrives, Check again's too, goes under the draft: what was changed on screen stays changed.
  const base = useRef(undefined) // the event the draft was last put on
  const arrived = r => {
    const was = relayEntries(base.current), now = relayEntries(r.event)
    base.current = r.event
    setLoaded(r); setRows(rows => rebased(rows, was, now))
  }
  const early = ({ event }) => arrived({ event, checked: false, pending: true })
  const load = () => cachedList(ctx, 10002, { on: early }).then(arrived).catch(e => { arrived({ event: base.current, checked: false }); setErr(String(e?.message ?? e)) })
  useEffect(() => { load() }, [])

  const mounted = useRef(true)
  useEffect(() => () => { mounted.current = false }, [])
  const probe = list => {
    for (const url of list) {
      if (asked.current.has(url)) continue
      asked.current.add(url)
      cachedProbe(url).then(r => { if (mounted.current) setProbes(p => ({ ...p, [url]: r })) })
    }
  }
  const pageUrls = [...rows.map(r => r.url), ...inbox.urls]
  useEffect(() => { probe(pageUrls) }, [pageUrls.join(" ")])
  useEffect(() => { if (openUrl && !advanced) probe([openUrl]) }, [openUrl])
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
  const rowsDirty = !!loaded && !sameRows(rows, saved)
  const changes = loaded ? changeCount(rows, saved, inbox.urls, inbox.saved) : 0
  const leave = useLeaveDraft({ dirty: changes > 0 && !busy, stays: hash => /^#\/settings\/relays(?=[/?]|$)/.test(hash), title: "Discard your relay changes?", note: "They haven't been saved or published." })
  const problem = (rowsDirty && relayProblem(rows)) || (inbox.dirty && inbox.problem) || ""
  const locked = readOnly || busy || !!loaded?.pending || !!inbox.loaded?.pending
  const checked = !!loaded?.checked && (!inbox.dirty || !!inbox.loaded?.checked)
  // No relay list or DM inbox anywhere, though a relay answered: Save may still publish a first one, after its own
  // confirm (Logen 2026-12-16, 98fe1822). A copy found on any relay is known (`checked`); nothing answered still holds.
  const firstRelays = firstListOf(loaded), firstInbox = inbox.dirty && firstListOf(inbox.loaded)
  const firstList = (!!loaded?.checked || firstRelays) && (!inbox.dirty || !!inbox.loaded?.checked || firstInbox) && (firstRelays || firstInbox)
  const canSave = checked || firstList
  const noListWords = firstRelays ? { ...W, publishTitle: W.noListTitle, publishBody: W.noListBody } : { ...W, publishTitle: W.noInboxTitle, publishBody: W.noInboxBody }

  // The health line reads the lists as last published, never the draft.
  const listed = [...saved.filter(r => r.read || r.write).map(r => r.url), ...inbox.saved.filter(u => !saved.some(r => sameRelay(r.url, u)))]
  const inboxKnown = !!inbox.loaded && !inbox.loaded.pending
  const unchecked = (!!loaded && !loaded.pending && !loaded.checked) || (inboxKnown && !inbox.loaded.checked)
  const health = relaysHealth({ online, loading: !loaded || !!loaded.pending, unchecked, saved, savedUrls: inboxKnown && inbox.loaded.checked ? inbox.saved : null,
    statuses: listed.map(u => rowStatus({ probe: probes[u], live: live(u) })) })

  const edit = fn => (...a) => { fn(...a); setErr(""); setStatus("") }
  const setDraftRows = edit(setRows), setDraftUrls = edit(inbox.setUrls)

  /** Publish the relay list and the DM inbox, each only if it changed, each reported on its own: one that went out is
   *  never called unchanged because the other failed (Tron #3508 1). */
  const publish = async (nextRows = rows, nextUrls = inbox.urls, { confirmedNoList = false } = {}) => {
    setBusy(true); setErr(""); setStatus("")
    const done = [], failed = []
    const also = nextRows.filter(r => r.write).map(r => r.url)
    if (!sameRows(nextRows, saved)) {
      try {
        const { event, relays } = await publishList(ctx, 10002, relayTags(nextRows, loaded.event), { previous: loaded.event, also, confirmedNoList })
        base.current = event; setLoaded({ event, checked: true }); setRows(relayEntries(event)); keepList(ctx, 10002, event)
        done.push(W.published(W.relayList, publishedLine(relays)))
      } catch (e) {
        if (e instanceof ListNotSaved && e.checked) { base.current = e.latest; setLoaded({ event: e.latest, checked: true }); setRows(relayEntries(e.latest)); keepList(ctx, 10002, e.latest) }
        failed.push(W.notSaved(W.relayList, String(e?.message ?? e)))
      }
    }
    if (!sameRows(nextUrls, inbox.saved)) {
      try { done.push(W.published(W.dmInbox, await inbox.save({ urls: nextUrls, also, confirmedNoList }))) }
      catch (e) { failed.push(W.notSaved(W.dmInbox, String(e?.message ?? e))) }
    }
    if (done.length) setStatus(`${done.join(" ")} ${W.reload}`)
    if (failed.length) setErr(failed.join(" "))
    setBusy(false); setAsking(null)
  }

  const askFix = fix => {
    const next = addRecommended(rows, inbox.urls, fix)
    if (!next.added.length) return checkAgain() // the recommended relays are already there: ask them again
    // The fix publishes the whole draft, so it keeps the Save bar's rules (Tron #3508 3).
    const why = fixProblem(next, { relayProblem, needsOne: inbox.loaded ? NEEDS_ONE : "" })
    if (why) { setStatus(""); return setErr(why) }
    // No list anywhere: the fix leads to the same "found nowhere" confirm as Save, with its relays in the draft.
    if (!checked && firstList) { setRows(next.rows); inbox.setUrls(next.urls); setErr(""); setStatus(""); return setAsking({ publish: true, firstList: true }) }
    setAsking({ fix, ...next, others: changes })
  }
  const addPick = (url, target) => {
    if (target === "all") { setDraftRows(setRowJob(setRowJob(rows, url, "write", true), url, "read", true)); setDraftUrls(setMessage(inbox.urls, url, true)) }
    else if (target === "fast") setDraftRows(setRowJob(setRowJob(rows, url, "write", true), url, "read", true))
    else setDraftRows(setRowJob(rows, url, "read", true))
  }
  const checkAgain = () => {
    listed.forEach(checkNow)
    if (loaded && !loaded.pending && !loaded.checked) load()
    if (inboxKnown && !inbox.loaded.checked) inbox.reload()
  }

  const saveBar = !readOnly && loaded && changes > 0 && <>
    <div class="settings-note row relays-save">
      <button class="primary" disabled={busy || !!problem || !canSave} onClick={() => setAsking({ publish: true, firstList: !checked && firstList })} aria-busy={busy || undefined}>{busy ? W.saving : W.save(changes)}</button>
      <button disabled={busy} onClick={() => { setRows(saved); inbox.discard(); setErr("") }}>{W.discard}</button>
    </div>
    {problem && <p class="settings-note small error">{problem}</p>}
  </>
  const notes = <>
    {status && <p class="settings-note muted small" role="status">{status}</p>}
    {err && <p class="settings-note small error">{err}</p>}
  </>

  const openRow = openUrl && !advanced ? rows.find(r => sameRelay(r.url, openUrl)) ?? null : null
  const page = openUrl && (advanced
    ? <RelaysAdvanced ctx={ctx} locked={locked} readOnly={readOnly} onStartOver={() => {
        const next = startOver(rows); setDraftRows(next.rows); setDraftUrls(next.urls); location.hash = "#/settings/relays"
      }} />
    : <RelayStatusPage url={openUrl} row={openRow} inMessages={inbox.urls.some(u => sameRelay(u, openUrl))} probe={probes[openUrl]}
        checking={checking} onCheck={() => checkNow(openUrl)} locked={locked}
        setJob={readOnly ? undefined : (job, on) => job === "messages" ? setDraftUrls(setMessage(inbox.urls, openUrl, on)) : setDraftRows(setRowJob(rows, openRow?.url ?? openUrl, job, on))}
        onRemove={readOnly ? undefined : () => {
          setDraftRows(rows.map(r => sameRelay(r.url, openUrl) ? { ...r, read: false, write: false } : r)); setDraftUrls(setMessage(inbox.urls, openUrl, false))
          location.hash = "#/settings/relays"
        }} />)

  return (
    <>
      {leave.dialog}
      {page}
      {page && !advanced && <>{saveBar}{notes}</>}
      <div class="relays-main" hidden={!!openUrl}>
        <RelaysHealth health={health} onFix={askFix} onCheck={checkAgain} locked={locked || !canSave} readOnly={readOnly} />
        <p class="settings-note muted small">{W.intro}</p>
        {!loaded ? <SkeletonList count={4} rowClass="settings-row static" avatar={0} lines={1} label="Loading your relays…" /> : <>
          {notes}
          <RelaysSimple rows={rows} saved={saved} urls={inbox.urls} savedUrls={inbox.saved} setRows={setDraftRows} setUrls={setDraftUrls}
            probes={probes} locked={locked} fixLocked={locked || !canSave} readOnly={readOnly} onFix={askFix} />
          {readOnly && <p class="settings-note muted small">{READ_ONLY}</p>}
        </>}
        {!BOX && <VaultSection />}
        {BOX ? <BoxWellKnownRelaysSection ctx={ctx} /> : <WellKnownRelaysSection />}
        {loaded && <RelaysRecommended ctx={ctx} rows={rows} urls={inbox.urls} probes={probes} probe={probe} add={addPick} locked={locked} readOnly={readOnly} />}
        <section class="settings-group">
          <div class="settings-rows">
            <a class="settings-row relays-advanced-link" href={ADVANCED_HASH}>
              <span class="settings-title">{W.advanced}<span class="settings-sub muted small">{W.advancedSub}</span></span>
              <span class="relay-chevron" aria-hidden="true">›</span>
            </a>
          </div>
        </section>
        {saveBar}
      </div>
      {asking?.publish && <RelaysPublishDialog words={asking.firstList ? noListWords : W} busy={busy}
        onConfirm={() => publish(rows, inbox.urls, { confirmedNoList: !!asking.firstList })} onClose={() => !busy && setAsking(null)} />}
      {asking?.fix && <RelaysFixDialog {...asking} busy={busy} onClose={() => !busy && setAsking(null)}
        onConfirm={() => { setRows(asking.rows); inbox.setUrls(asking.urls); publish(asking.rows, asking.urls) }} />}
    </>
  )
}

/** Your Vault (§1.1 section 4): this browser's own relay, never a relay choice. */
function VaultSection() {
  return (
    <section class="settings-group relay-list relays-section" aria-labelledby="relays-vault">
      <h3 class="section-label relays-head" id="relays-vault"><span>{W.vault}</span></h3>
      <div class="settings-rows">
        <a class="settings-row relays-vault-row" href="#/settings">
          <span class="settings-title">{W.vaultHere}</span>
          <span class="relay-probe ok"><span class="relay-dot" aria-hidden="true" />{W.vaultRunning}</span>
          <span class="relay-chevron" aria-hidden="true">›</span>
        </a>
      </div>
      <p class="settings-note muted small">{W.vaultFooter}</p>
    </section>
  )
}
