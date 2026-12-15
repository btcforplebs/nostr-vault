// The "Live" marks for group voice rooms (net/group-live.js): a small badge on the Messages button while any joined
// group's room has someone in it, and a "Live · N" pill on that group's row. Room screens are not drawn here.
import { useEffect, useState } from "preact/hooks"
import { getGroups, onGroups } from "../net/groups.js"
import { liveGroups, livePillText } from "../net/group-live.js"

/** Live groups for the signed-in account, redrawn as 39004s land. -> Map(group key -> people in the room) */
export function useLiveGroups(ctx) {
  const [, tick] = useState(0)
  useEffect(() => onGroups(() => tick(n => n + 1)), [])
  return liveGroups(getGroups(), ctx?.session?.pubkey)
}

/** The Messages button's badge: "Live", on the icon's top right where the unread dot sits. */
export const LiveTabBadge = ({ class: cls = "" }) => <span class={`live-badge ${cls}`.trim()} aria-hidden="true">Live</span>

/** A group row's "Live · N" pill. */
export const LivePill = ({ n }) => <span class="live-pill" aria-label={`Voice room live, ${n} in it`}>{livePillText(n)}</span>
