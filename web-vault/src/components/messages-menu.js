// Messages' top-left menu (Logen 079b2e26 + 82a62fad; Apple #3012 Views/DM/MessagesPickerMenu.swift): DM first, then
// each joined group by name, then All groups, which keeps the Groups list (and Join a group) one pick away. A red dot
// marks DM or a group with something unread, from the state the app already keeps (the DM unread count, the per-group
// read marker in net/group-seen.js); a group muted here (net/group-mute.js) wears a bell-slash instead of the dot, as
// the dock's hold menu leaves it out of the red. Nothing here talks to a relay.
import { groupKey } from "../net/group-ref.js"
import { groupMutes } from "../net/group-mute.js"
import { unreadGroups } from "../net/group-seen.js"

/** The row that opens the Groups list. */
export const ALL_GROUPS_ROW = "groups"

/** GroupsSection.jsx's groupHash, without pulling its sheets into the boot bundle. */
export const groupHref = ref => `#/group/${encodeURIComponent(groupKey(ref))}`

/** The joined groups as the menu lists them, in the Groups list's order: name, unread, muted. */
export function menuGroups(g, { unread = unreadGroups(g), mutes = groupMutes(g?.me) } = {}) {
  return (g?.entries ?? []).map(e => {
    const key = groupKey(e.ref)
    return { ref: e.ref, name: g.groups?.get(key)?.info?.name ?? e.name ?? e.ref.id, unread: unread.has(key), muted: mutes?.[key]?.mode === "muted" }
  })
}

/** The menu's rows. `tab` is the list shown ("direct" | "groups"); a group row is never current, as a group opens on
 *  its own page. A row has a `tab` to show or an `href` to open. */
export function messagesMenuRows({ tab, directUnread = false, groups = [] }) {
  return [
    { id: "direct", label: "DM", tab: "direct", unread: !!directUnread, current: tab === "direct" },
    ...groups.map(g => ({ id: `group:${groupKey(g.ref)}`, label: g.name, href: groupHref(g.ref), unread: !!g.unread && !g.muted, muted: !!g.muted })),
    { id: ALL_GROUPS_ROW, label: "All groups", tab: "groups", unread: false, current: tab === "groups" },
  ]
}
