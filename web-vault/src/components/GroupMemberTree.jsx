// A group's members in group info, as a read-only tree of who invited whom (Logen 12-16; Apple #3779
// GroupRelayMembersSection.swift). net/group-member-tree.js asks the relay (pyramid's NIP-86 `listallowedpubkeys`);
// until it answers, or when it can't (an account that can't sign, another kind of relay, an error), the list is flat.
// Nothing here adds anyone: there is no Join row (group chat never needed one).
// - A key kept in this browser signs the read by itself. A signer app or extension would ask each time, so it waits
//   for "Show who invited whom".
import { useEffect, useState } from "preact/hooks"
import { Avatar } from "./Avatar.jsx"
import { MessageName } from "./MessageName.jsx"
import { RemoveMemberButton } from "./GroupAdminTools.jsx"
import { getProfile } from "../net/profiles.js"
import { npubEncode } from "nostr-tools/nip19"
import { checkSigned } from "../net/sync.js"
import { cachedInviters, flatRows, inviterLine, loadInviters, treeRows } from "../net/group-member-tree.js"

/** More rows than this end with "and N more". */
export const ROW_CAP = 100

const nameOf = pk => getProfile(pk)?.name || npubEncode(pk).slice(0, 12) + "…"

/** What the tree section does with this session: "auto" reads at once, "ask" waits for a tap, "none" stays flat. */
export function treeMode(session, canSign) {
  if (!canSign || session?.method === "readonly") return "none"
  return session?.method === "local" ? "auto" : "ask"
}

export function GroupMemberTree({ ctx, groupRef: ref, rows, admin, canSign }) {
  const me = ctx.session.pubkey
  const mode = treeMode(ctx.session, canSign)
  const [inviters, setInviters] = useState(() => cachedInviters(me, ref.relay))
  const [state, setState] = useState("") // "" | "loading" | "failed"
  const follows = new Set(ctx.account?.follows ?? [])
  const load = async () => {
    setState("loading")
    const signer = ctx.session.method === "readonly" ? { readOnly: true } : ctx.signer
    const got = await loadInviters({ relay: ref.relay, account: me, signer, checkSigned })
    setInviters(got)
    setState(got ? "" : "failed")
  }
  useEffect(() => {
    setInviters(cachedInviters(me, ref.relay)); setState("")
    if (mode === "auto" && !cachedInviters(me, ref.relay)) load()
  }, [me, ref.relay, mode])
  const roles = new Map(rows.map(r => [r.pubkey, r.roles]))
  const members = rows.map(r => r.pubkey)
  const shown = inviters ? treeRows(members, inviters) : flatRows(members)
  return (
    <>
      <ul class={`group-members${inviters ? " group-member-tree" : ""}`}>
        {shown.slice(0, ROW_CAP).map(r => {
          const line = inviters ? inviterLine(r, nameOf) : ""
          const rr = roles.get(r.pubkey) ?? []
          return (
            <li key={r.pubkey} style={r.depth ? { paddingInlineStart: `${(r.depth - 1) * 18}px` } : undefined}>
              {r.depth > 0 && <span class="tree-arrow muted" aria-hidden="true">↳</span>}
              <a href={`#/profile/${r.pubkey}`} aria-label={r.parent ? `${nameOf(r.pubkey)}, invited by ${nameOf(r.parent)}` : undefined}>
                <Avatar pubkey={r.pubkey} size={28} load={follows.has(r.pubkey)} />
                <span class="tree-name"><MessageName pubkey={r.pubkey} />{line && <span class="muted small tree-also">{line}</span>}</span>
              </a>
              {rr.length > 0 && <span class="group-role small">{rr.join(", ")}</span>}
              {admin && r.pubkey !== me && <RemoveMemberButton groupRef={ref} pubkey={r.pubkey} />}
            </li>
          )
        })}
      </ul>
      {shown.length > ROW_CAP && <p class="muted small">and {shown.length - ROW_CAP} more</p>}
      {state === "loading" && !inviters && <p class="status-line muted small" role="status">Loading who invited whom…</p>}
      {mode === "ask" && !inviters && state !== "loading" && <button type="button" class="link small" onClick={load}>Show who invited whom</button>}
      {state === "failed" && mode === "ask" && <p class="muted small">This group's relay doesn't say who invited whom.</p>}
      {inviters && <p class="muted small">Each person sits under the person who invited them.</p>}
    </>
  )
}
