// Who is in a group, judged before you join it (Logen 2026-12-08): how many of its members (39002) are outside your
// web, and how many are people you blocked or muted, shown on the join screen as a warning line. Join keeps working.
// - Judged with the one gate (net/web-gate.js judge via useWebTrust), reach "web", on the open account's web: the same
//   hops and block list as the chat's Reveal fold (RESEARCH/NV_GROUP_WOT_REVEAL_2026_12_08.md), so a member the chat
//   would fold as "outside your web" counts as outside here and one it folds as "blocked or muted" counts as blocked.
// - Your own accounts are inside (the gate's own) and never counted. No count until it is final (Tron #3262): while the
//   follows' lists (gate.ready), the block list or the 39002 are still loading it says "Checking…", since the fail-closed
//   gate would call every hop-2 member outside and no blocked one blocked. Signed out there is no web: nothing shows.
// - No member list once the relay has answered (it hides it) is null, never "nobody outside".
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

/** Shown while the web, the block list or the member list is still loading. */
export const CHECKING_LINE = "Checking members against your web…"

/** What the warning shows. Pure, for tests. -> { show: "nothing" | "checking" | "hidden" | "counts", line }
 *  `signedIn`; `membersLoaded`: the relay has answered the 39002 request; `ready`: the gate's follows' lists are in;
 *  `blocksLoaded`: the block list's first load is done. */
export function memberWebView({ signedIn, members, membersLoaded, ready, blocksLoaded, verdict }) {
  if (!signedIn) return { show: "nothing", line: "" }
  if (members == null && !membersLoaded) return { show: "checking", line: CHECKING_LINE }
  if (members == null) return { show: "hidden", line: HIDDEN_LINE }
  if (!ready || !blocksLoaded) return { show: "checking", line: CHECKING_LINE }
  const line = memberWebLine(memberWebCounts(members, verdict) ?? {})
  return line ? { show: "counts", line } : { show: "nothing", line: "" }
}

/** The warning line itself. `members`: the 39002 pubkeys, or null when the relay sent none. */
export function GroupMemberWebWarning({ ctx, members, membersLoaded }) {
  const { gate, blocksLoaded, verdict } = useWebTrust(ctx)
  const v = memberWebView({ signedIn: !!ctx.session?.pubkey, members, membersLoaded, ready: !!gate.ready, blocksLoaded, verdict: pk => verdict(pk) })
  if (v.show === "nothing") return null
  if (v.show === "counts") return <p class="small group-preview-web-warning" role="note">{v.line}</p>
  return <p class={`small group-preview-members${v.show === "checking" ? " muted" : ""}`}>{v.line}</p>
}
