// A group you're not in (one-tap Join part 1, RESEARCH/NV_ONE_TAP_JOIN_2026_12_04.md §2; Logen go 12-04): what it is
// (photo, name, about, members, open or closed, people you follow in it) and one way in. Opening it publishes nothing
// (net/groups.js previewGroup reads the relay's 39000-39002 and signs nothing): the Join tap is the consent, because a
// join is a signed event that says you're a member.
// - Open group: Join (one tap).
// - Closed group: Join with code (the link's code already filled in) or Request to join. A request the relay took but no
//   admin has approved stays here as "Requested · waiting for an admin", with Cancel (Logen's call, Q2).
// - Details the relay hides (a private group before sign-in): the code field and both buttons; an open group still
//   lets the request straight in.
import { useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { GroupFace } from "./GroupsSection.jsx"
import { GroupMemberWebWarning } from "./GroupMemberWebWarning.jsx"
import { cancelRequest, forgetRequest, joinGroup, READ_ONLY } from "../net/groups.js"
import { canonicalId, groupKey } from "../net/group-ref.js"

/** At most this many faces of people you follow who are in the group. */
export const FOLLOW_FACES = 3

/** What the preview shows, from the group's state (net/groups.js) and your follows. Pure, for tests.
 *  -> { name, about, picture, members (count, or null: hidden), follows (pubkeys, newest-listed first, ≤3), followCount,
 *       kind: "open" | "closed" | "unknown", isPrivate, loading } */
export function previewFacts(st, ref, follows = []) {
  const info = st?.info ?? null
  const mine = new Set(follows)
  const inIt = (st?.members ?? []).map(m => m.pubkey).filter(pk => mine.has(pk))
  return {
    name: info?.name ?? ref.id,
    about: info?.about ?? "",
    picture: info?.picture ?? "",
    members: st?.members ? st.members.length : null,
    follows: inIt.slice(0, FOLLOW_FACES),
    followCount: inIt.length,
    kind: !info ? "unknown" : info.isClosed ? "closed" : "open",
    isPrivate: !!info?.isPrivate,
    loading: !st?.metadataLoaded && !info,
  }
}

/** The buttons the preview offers: Join for an open group; Join with code and Request for a closed one (or one whose
 *  details are hidden); the waiting request instead of both once one is in. Pure, for tests. */
export function previewActions({ kind, requested, canSign }) {
  if (!canSign) return { join: false, code: false, request: false, readOnly: true }
  if (requested) return { join: false, code: false, request: false, waiting: true }
  if (kind === "open") return { join: true, code: false, request: false }
  return { join: false, code: true, request: true }
}

const followLine = n => n === 1 ? "1 person you follow is here" : `${n} people you follow are here`

export function GroupPreview({ ctx, groupRef: ref, st, g, code: given = "", join = joinGroup }) {
  const [code, setCode] = useState(given)
  const [busy, setBusy] = useState("") // "" | "join" | "request" | "cancel"
  const [err, setErr] = useState("")
  const [cancelFailed, setCancelFailed] = useState(false)
  const facts = previewFacts(st, ref, ctx.account?.follows ?? [])
  const requested = g.requests.some(r => groupKey(r.ref) === groupKey(ref))
  const acts = previewActions({ kind: facts.kind, requested, canSign: g.canSign })
  const go = async (what, withCode) => {
    setBusy(what); setErr("")
    const r = await join(ref, withCode)
    setBusy("")
    // Joined: the page turns into the chat by itself (the group is a row now). Requested: the waiting line shows.
    if (r.state === "failed") setErr(r.reason)
  }
  const cancel = async () => {
    setBusy("cancel"); setErr(""); setCancelFailed(false)
    const r = await cancelRequest(ref)
    setBusy("")
    if (r.state !== "sent") { setErr(r.reason); setCancelFailed(true) }
  }
  const flags = [facts.kind === "open" ? "Open" : facts.kind === "closed" ? "Closed" : "", facts.isPrivate ? "Private" : ""].filter(Boolean)
  return (
    <section class="group-info group-preview" aria-label={`Preview of ${facts.name}`}>
      <div class="group-info-head">
        <GroupFace name={facts.name} picture={facts.picture} size={64} />
        <div>
          <h3>{facts.name}</h3>
          <p class="muted small">{canonicalId(ref)}{flags.map(f => ` · ${f}`).join("")}</p>
        </div>
      </div>
      {facts.about && <p class="group-about">{facts.about}</p>}
      {facts.loading && <p class="status-line muted small">Loading the group's details…</p>}
      {!facts.loading && facts.kind === "unknown" && <p class="status-line muted small">The relay doesn't show this group's details to people outside it.</p>}
      {!facts.loading && facts.members != null && <p class="small group-preview-members">{facts.members === 1 ? "1 member" : `${facts.members} members`}</p>}
      {!facts.loading && <GroupMemberWebWarning ctx={ctx} members={st?.members ? st.members.map(m => m.pubkey) : null} membersLoaded={!!st?.metadataLoaded} />}
      {facts.followCount > 0 && (
        <p class="group-preview-follows small">
          <span class="group-preview-faces" aria-hidden="true">{facts.follows.map(pk => <Avatar key={pk} pubkey={pk} size={24} load />)}</span>
          {followLine(facts.followCount)}
        </p>
      )}
      {acts.readOnly && <><button type="button" class="primary" disabled>Join</button><p class="status-line muted small">{READ_ONLY}</p></>}
      {acts.join && <button type="button" class="primary group-preview-join" disabled={!!busy} aria-busy={busy === "join" || undefined} onClick={() => go("join", code.trim())}>{busy === "join" ? "Joining…" : "Join"}</button>}
      {acts.code && (
        <form class="group-join group-preview-code" onSubmit={e => { e.preventDefault(); if (code.trim()) go("join", code.trim()) }}>
          <label>Invite code<input value={code} onInput={e => setCode(e.currentTarget.value)} autocomplete="off" spellcheck={false} placeholder="From the group's invite" /></label>
          <button type="submit" class="primary" disabled={!!busy || !code.trim()} aria-busy={busy === "join" || undefined}>{busy === "join" ? "Joining…" : "Join with code"}</button>
        </form>
      )}
      {acts.request && <button type="button" disabled={!!busy} aria-busy={busy === "request" || undefined} onClick={() => go("request", "")}>{busy === "request" ? "Asking the relay…" : "Request to join"}</button>}
      {acts.waiting && (
        <div class="mod-row group-preview-waiting">
          <span class="small" role="status">Requested · waiting for an admin</span>
          <button type="button" disabled={!!busy} aria-busy={busy === "cancel" || undefined} onClick={cancel}>{busy === "cancel" ? "Cancelling…" : "Cancel request"}</button>
        </div>
      )}
      {err && <p class="error small" role="alert">{err}{cancelFailed && <> <button type="button" class="link" onClick={() => { forgetRequest(ref); setErr(""); setCancelFailed(false) }}>Remove it from this list anyway</button></>}</p>}
    </section>
  )
}
