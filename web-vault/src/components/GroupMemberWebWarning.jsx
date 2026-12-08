// Who is in a group, judged before you join it (Logen 2026-12-08): how many of its members (39002) are outside your
// web, and how many are people you blocked or muted, shown on the join screen as a warning line. Join keeps working.
// - Judged with the one gate (net/web-gate.js judge via useWebTrust), reach "web", on the open account's web: the same
//   hops and block list as the chat's Reveal fold (RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md), so a member the chat
//   would fold as "outside your web" counts as outside here and one it folds as "blocked or muted" counts as blocked.
// - Your own accounts are inside (the gate's own) and never counted. Fails closed while the web loads, like every surface.
// - No member list (the relay hides it) is null, never "nobody outside".
// Apple twin: HavenApp/Models/Groups/GroupMemberWebCheck.swift + Views/Groups/GroupMemberWebWarning.swift;
// Android: data/model/groups/GroupMemberWebCheck.kt + ui/screens/groups/GroupMemberWebWarning.kt.
import { useWebTrust } from "./useWebTrust.js"
import { VERDICTS } from "../net/web-gate.js"

/** Members counted against your web. `verdict(pubkey)` is the gate's word for one key. Pure, for tests.
 *  -> { outside, blocked } or null when the member list is hidden. */
export function memberWebCounts(members, verdict) {
  if (!Array.isArray(members)) return null
  const seen = new Set()
  let outside = 0, blocked = 0
  for (const raw of members) {
    const key = String(raw ?? "").toLowerCase()
    if (!key || seen.has(key)) continue
    seen.add(key)
    const v = verdict(key)
    if (v === VERDICTS.blocked) blocked++
    else if (v !== VERDICTS.inside) outside++
  }
  return { outside, blocked }
}

/** "12 members are outside your web · 2 people you blocked or muted are here", or "" when there is nothing to warn about. */
export function memberWebLine({ outside = 0, blocked = 0 } = {}) {
  const parts = []
  if (outside > 0) parts.push(outside === 1 ? "1 member is outside your web" : `${outside} members are outside your web`)
  if (blocked > 0) parts.push(blocked === 1 ? "1 person you blocked or muted is here" : `${blocked} people you blocked or muted are here`)
  return parts.join(" · ")
}

/** Shown in place of the counts when the relay hides the member list. */
export const HIDDEN_LINE = "Members hidden by the relay, so they can't be checked against your web"

/** The warning line itself. `members`: the 39002 pubkeys, or null when the relay sent none. */
export function GroupMemberWebWarning({ ctx, members }) {
  const { verdict } = useWebTrust(ctx)
  if (members == null) return <p class="small group-preview-members">{HIDDEN_LINE}</p>
  const line = memberWebLine(memberWebCounts(members, pk => verdict(pk)) ?? {})
  return line ? <p class="small group-preview-web-warning" role="note">{line}</p> : null
}
