// Settings › Recover a List › Follows › Restore: put one old follow list back whole, or follow single people from it
// again. Shows who it would follow again and who it would unfollow, against the newest list (asked for as this opens),
// and which list it replaces. The rules are follow-backup.js restoreList: the list now is saved first, and nothing is
// sent when a newer one turned up meanwhile.
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "../components/Avatar.jsx"
import { AuthorName } from "../components/NoteCard.jsx"
import { READ_ONLY } from "../signer/readonly.js"
import { fetchProfiles } from "../net/profiles.js"
import { DEFAULT_RELAYS, uniq } from "../net/pool.js"
import { followsOf, setFollow } from "../net/follows.js"
import { snapshotStore, diffLists, restoreBase, restoreList } from "../net/follow-backup.js"
import { changeTitles } from "../net/list-version-labels.js"

const day = at => new Date(at * 1000).toLocaleString(undefined, { year: "numeric", month: "short", day: "numeric", hour: "numeric", minute: "2-digit" })
const follows = ev => { const n = followsOf(ev).length; return `${n.toLocaleString("en-US")} follow${n === 1 ? "" : "s"}` }

/** `list`: the old kind 3, with `from` (list-versions.js). `current`: the list the page found, shown until the relays
 *  answer. `onDone(text)` after a restore; `onBack(changed)`. */
export function FollowRestore({ ctx, list, current, onDone, onBack }) {
  const me = ctx.session.pubkey
  const readOnly = !!ctx.signer?.readOnly
  const [store] = useState(() => snapshotStore(me))
  const [shown, setShown] = useState(null) // the newest list: what Restore replaces, and refuses when it changes
  const [latest, setLatest] = useState(current) // the newest list known here, also when Restore's check was refused
  const [changed, setChanged] = useState(false) // something was followed: the versions page looks again on Back
  const [against, setAgainst] = useState(current) // what "follow again" compares with: a Re-follow keeps its row in place
  const [refollowed, setRefollowed] = useState(() => new Set())
  const [busy, setBusy] = useState("check")
  const [msg, setMsg] = useState("")
  // Who goes is against the newest list, which a Re-follow may just have found: Restore replaces that one.
  const { removed } = diffLists(against, list), { added } = diffLists(latest, list)
  const titles = changeTitles(3)
  const kept = !!list.from?.includes("browser")

  const check = async () => {
    setBusy("check"); setShown(null)
    try { const ev = await restoreBase({ ctx }); setShown(ev); setLatest(ev); setAgainst(ev); setRefollowed(new Set()) }
    catch (e) { setMsg(String(e?.message ?? e)) } finally { setBusy("") }
  }
  useEffect(() => { check() }, [list.id])
  useEffect(() => {
    const pks = [...removed, ...added].slice(0, 200)
    if (pks.length) fetchProfiles(ctx.vault, pks, uniq([...ctx.account.relays.read, ...DEFAULT_RELAYS])).catch(() => {})
  }, [list.id, against?.id, latest?.id])

  // The rest of the app follows from ctx.account: left on the old list, it wouldn't show the change, and its next
  // follow would be refused.
  const reload = () => Promise.resolve(ctx.reloadAccount?.()).catch(() => {})
  // Re-follow doesn't wait for Restore's check: setFollow has its own guard, which leaves dead relays out of the count.
  const refollow = async pk => {
    setBusy(pk); setMsg("")
    try {
      const { event } = await setFollow({ vault: ctx.vault, signer: ctx.signer, pubkey: me, target: pk, follow: true, readRelays: ctx.account.relays.read, writeRelays: ctx.account.relays.write, ownRelays: ctx.account.relays.listed, known: latest, appCount: followsOf(latest).length })
      setShown(was => was && event) // a refused check stays refused: only check() lets Restore go
      setLatest(event); setChanged(true)
      setRefollowed(s => new Set([...s, pk]))
      await reload()
    } catch (e) { setMsg(String(e?.message ?? e)) } finally { setBusy("") }
  }
  const restore = async () => {
    setBusy("restore"); setMsg("")
    try {
      const { event, relays } = await restoreList({ ctx, old: list, shown, store })
      await reload()
      onDone(`Restored: ${follows(event)}, sent to ${relays.filter(r => r.ok).length} of ${relays.length} relays.${followsOf(shown).length ? " The list you had is saved here." : ""}`)
    } catch (e) {
      setMsg(String(e?.message ?? e))
      await check() // the newest list may be another one now: show the change against that before a second try
    }
  }
  const drop = async () => {
    try { await store.remove(list.id); onDone("Deleted this browser's copy. A version your vault or relays also hold stays in the list.") } catch (e) { setMsg(String(e?.message ?? e)) }
  }

  const same = shown && !diffLists(shown, list).removed.length && !diffLists(shown, list).added.length
  return (
    <>
      <div class="settings-note"><button class="small" disabled={busy === "restore"} onClick={() => onBack(changed)}>‹ Follows versions</button></div>
      <div class="card">
        <h3>{day(list.created_at)}</h3>
        <p class="muted small">{follows(list)}{kept ? ", saved in this browser" : ""}.</p>
        {busy === "check" && <p class="muted small">Checking your relays for your newest list…</p>}
        {shown && (same ? <p class="small">You already follow exactly these people.</p>
          : readOnly ? <p class="small">Your follow list now is from {day(shown.created_at)}: {follows(shown)}.</p>
          : <p class="small">Restore replaces your {shown.created_at > list.created_at ? "newer " : ""}follow list from {day(shown.created_at)}: {follows(shown)}.{followsOf(shown).length > 0 && " That one is saved in this browser first."}</p>)}
        {msg && <p class="small" role="status">{msg}</p>}
        {readOnly ? <p class="muted small">{READ_ONLY}</p> : (
          <div class="row">
            {shown || busy ? <button class="danger" disabled={!!busy || !shown || same} onClick={restore} aria-busy={busy === "restore" || undefined}>{busy === "restore" ? "Restoring…" : "Restore This List"}</button>
              : <button onClick={() => { setMsg(""); check() }}>Check again</button>}
          </div>
        )}
        {kept && <button class="small link" disabled={!!busy} onClick={drop}>Delete this browser's copy</button>}
      </div>
      <People title={titles.back} pubkeys={removed} right={pk => refollowed.has(pk) ? <span class="tag">✓</span>
        : !readOnly && <button class="small" disabled={!!busy} onClick={() => refollow(pk)} aria-busy={busy === pk || undefined}>{busy === pk ? "Following…" : "Re-follow"}</button>} />
      <People title={titles.gone} pubkeys={added} />
    </>
  )
}

function People({ title, pubkeys, right }) {
  if (!pubkeys.length) return null
  return (
    <section class="settings-group">
      <div class="section-label">{title} ({pubkeys.length.toLocaleString("en-US")})</div>
      {pubkeys.map(pk => (
        <div key={pk} class="person-row">
          <Avatar pubkey={pk} size={34} />
          <span class="person-names"><a href={`#/profile/${pk}`}><AuthorName pubkey={pk} /></a></span>
          {right?.(pk)}
        </div>
      ))}
    </section>
  )
}
