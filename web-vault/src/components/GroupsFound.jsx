// The groups a Messages search found (net/group-search.js): on the Groups tab in place of the list, on DM under the
// conversations. A row shows the newest matching message, or the group's last line when only its name matched, and
// opens the group's chat.
import { groupKey } from "../net/group-ref.js"
import { GroupRow } from "./GroupsSection.jsx"
import { useUnreadGroups } from "./MessagesTabs.jsx"

/** `found`: searchGroups' answer. `title`: a visible heading (under the conversations), else for screen readers only. */
export function GroupsFound({ g, found, foldOf, title = false }) {
  const unread = useUnreadGroups(g)
  if (!found.length) return null
  return (
    <section class="groups-section" aria-label="Groups found">
      <div class={title ? "groups-head" : "sr-only"}><h3>Groups</h3></div>
      {found.map(({ entry, hit }) => <GroupRow key={groupKey(entry.ref)} g={g} e={entry} me={g.me} unread={unread.has(groupKey(entry.ref))} foldOf={foldOf} hit={hit} />)}
    </section>
  )
}
