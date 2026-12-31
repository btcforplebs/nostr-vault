// What a tap on the Dashboard's lightning pill opens: the last 24 hours' zaps one way, newest first, with a switch to
// the other (net/dashboard-zaps.js). Reading only.
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { AuthorName } from "./NoteCard.jsx"
import { ZapArrow, fullSats } from "./ZapsPill.jsx"
import { fetchProfiles } from "../net/profiles.js"
import { pool, uniq } from "../net/pool.js"
import { sumSats } from "../net/dashboard-zaps.js"
import { isMutedNote } from "../net/web-gate.js"
import { previewOf } from "../net/vault-lists.js"

const ROWS = 100
const PERSON = "M12 12a4 4 0 1 0 0-8 4 4 0 0 0 0 8zM4 21a8 8 0 0 1 16 0z"

/** "just now", "12 min ago", "1 hour ago", "23 hours ago". */
export function agoText(at, now = Date.now() / 1000) {
  const min = Math.floor((now - at) / 60), h = Math.floor(min / 60)
  return min < 1 ? "just now" : min < 60 ? `${min} min ago` : `${h} hour${h === 1 ? "" : "s"} ago`
}

/** A row's words: { who (a pubkey) or name, what, href }. `inWeb`: words from outside your web, from someone you blocked
 *  or with a muted word stay out, as in the Vault's list. */
export function zapWords(row, side, { me, blocked = new Set(), inWeb = () => true, posts = new Map() }) {
  const other = side === "in" ? row.from : row.to
  if (side === "in" && other && blocked.has(other)) return { name: "Someone you blocked", what: "", href: null }
  const post = row.noteId ? posts.get(row.noteId) : null
  const said = row.comment && (side === "out" || (other && (other === me || inWeb(other)))) && !isMutedNote({ content: row.comment, tags: [] }, blocked) ? row.comment : ""
  const text = post && !blocked.has(post.pubkey) && !isMutedNote(post, blocked) ? previewOf(post) : ""
  const known = side === "in" || !!other
  const what = said ? `“${said}”` : text ? `on: ${text}` : row.address?.startsWith("30311:") ? "on a live stream" : row.noteId || row.address ? "on a post"
    : !known ? "" : side === "in" ? "on your profile" : "on their profile"
  return { who: other, name: other ? null : side === "in" ? "Anonymous zap" : "A zap you sent", what,
    href: row.noteId ? `#/thread/${row.noteId}` : other ? `#/profile/${other}` : null }
}

export function DashboardZaps({ ctx, side, toYou, youSent, blocked, network, onSide, onRetry, go }) {
  const me = ctx.session?.pubkey, relays = ctx.account.relays.read
  const rows = side === "in" ? toYou : youSent, shown = (rows ?? []).slice(0, ROWS)
  const [posts, setPosts] = useState(() => new Map())
  const ids = uniq(shown.map(r => r.noteId).filter(Boolean)).filter(id => !posts.has(id))
  useEffect(() => {
    const people = uniq(shown.map(r => (side === "in" ? r.from : r.to)).filter(Boolean))
    if (people.length) fetchProfiles(ctx.vault, people, relays, { save: false }).catch(() => {})
    if (!ids.length) return
    let on = true
    const f = { ids, limit: ids.length }
    const put = evs => { if (on && evs?.length) setPosts(p => new Map([...p, ...evs.map(e => [e.id, e])])) }
    for (const route of ["outbox", "feed"]) ctx.vault?.[route]?.query?.(f).then(put, () => {})
    pool.querySync(relays, f, { maxWait: 6000 }).then(put, () => {})
    return () => { on = false }
  }, [side, shown.map(r => r.key).join()])
  const inWeb = pk => pk === me || network.has(pk)
  const tab = (id, list, label) => (
    <button type="button" class={`zpill-tab${id === side ? " on" : ""}`} aria-pressed={id === side} onClick={() => onSide(id)}
      aria-label={list ? `${fullSats(sumSats(list))} sats ${label}` : list === null ? `${label}: couldn’t check` : `Looking for sats ${label}`}>
      <strong><ZapArrow side={id} size={16} />{list ? fullSats(sumSats(list)) : list === null ? "–" : "…"}</strong><span>{label}</span></button>
  )
  return <>
    <div class="zpill-tabs" role="group" aria-label="Which zaps">{tab("in", toYou, "zapped to you")}{tab("out", youSent, "you zapped")}</div>
    {shown.length ? (
      <section class="fdash-card zpill-list">
        {shown.map(r => <Row key={r.key} row={r} words={zapWords(r, side, { me, blocked, inWeb, posts })} inWeb={inWeb} go={go} />)}
        {rows.length > ROWS && <p class="zpill-note">The newest {ROWS} of {rows.length}</p>}
      </section>
    ) : (
      <section class="fdash-card">
        <p class="zpill-note" role="status">{rows === undefined ? "Looking at the last 24 hours…" : rows === null ? "Couldn’t check the last 24 hours."
          : side === "in" ? "Nobody has zapped you in the last 24 hours." : "You haven’t zapped anyone in the last 24 hours."}</p>
        {rows === null && <button type="button" class="zpill-wide" onClick={onRetry}>Try again</button>}
      </section>
    )}
    <button type="button" class="zpill-wide" onClick={() => go(`#/vault/zaps/${side === "in" ? "received" : "given"}`)}>See all in your Vault</button>
    <p class="zpill-fine">{side === "in" ? "Zaps only. Other payments into your wallet aren’t counted."
      : "Zaps only, without fees. Other payments from your wallet aren’t counted. Zaps you sent from another app show up when they left a public receipt."}</p>
  </>
}

function Row({ row, words, inWeb, go }) {
  const body = <>
    {words.who ? <Avatar pubkey={words.who} size={36} load={inWeb(words.who)} stars liveTap={false} />
      : <span class="zpill-anon"><svg viewBox="0 0 24 24" width="18" height="18" fill="currentColor" aria-hidden="true"><path d={PERSON} /></svg></span>}
    <span class="fdash-row-text"><strong>{words.who ? <AuthorName pubkey={words.who} /> : words.name}</strong>
      <span>{[agoText(row.at), words.what].filter(Boolean).join(" · ")}</span></span>
    <span class="zpill-sats">{fullSats(row.sats)}<span class="zpill-hidden"> sats</span></span>
  </>
  return words.href ? <button type="button" class="fdash-row" onClick={() => go(words.href)}>{body}</button> : <div class="fdash-row">{body}</div>
}
