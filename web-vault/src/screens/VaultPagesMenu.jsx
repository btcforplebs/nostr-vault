// The Vault tab's top-left menu (iPhone VaultTabView's mode pill): the Vault's lists, then Bookmarks, Emoji and
// Notifications, then the Vault Dashboard. Messages is a tab of its own now (Logen 12-02), not one of the Vault's pages.
import { MODES } from "../net/vault-lists.js"
import { openDashboard } from "../net/dashboard-route.js"
import { ICONS, Icon, Chevron, Menu, MenuItem } from "./vault-ui.jsx"

/** Bookmarks (kind 10003, BookmarksScreen.jsx), a page of its own too (parity N1). */
export const BOOKMARKS_PAGE = { id: "bookmarks", title: "Bookmarks", href: "#/bookmarks" }
/** Custom emoji (kind 10030 and its sets, emoji/EmojiScreen.jsx): a page like Media, for emoji images. */
export const EMOJI_PAGE = { id: "emoji", title: "Emoji", href: "#/emoji" }
/** Notifications (NotificationsScreen.jsx), reached from the Vault on a phone (parity #31). */
export const NOTIFICATIONS_PAGE = { id: "notifications", title: "Notifications", href: "#/notifications" }

/** What the closed pill says, from the page open (`current`: a Vault mode or page) and the modes with news (`fresh`).
 *  Pure, for the tests. */
export function pagesMenuText(current, fresh) {
  const page = [BOOKMARKS_PAGE, EMOJI_PAGE, NOTIFICATIONS_PAGE].find(x => x.id === current) ?? MODES.find(x => x.id === current) ?? MODES[0]
  return { page, elsewhere: fresh.size > 0, title: `Vault: ${page.title}` }
}

/**
 * `current`: the page open. `onPick(mode)`: a Vault list picked (the Vault tab switches in place); without it the list
 * opens at #/vault/<mode>. No Refresh item: the Vault pages look again on their own (Logen 2026-11-04).
 */
export function VaultPagesMenu({ ctx, current, fresh = new Set(), onPick }) {
  const { page, elsewhere, title } = pagesMenuText(current, fresh)
  const pick = id => (onPick ? onPick(id) : (location.hash = `#/vault/${id}`))
  return (
    <Menu label={<><Icon d={ICONS[page.id]} /><b>{page.title}</b>{elsewhere && <span class="vault-new-dot" aria-label="new on another page" />}<Chevron /></>} title={title}>
      {MODES.map(x => <MenuItem key={x.id} on={x.id === current} onClick={() => pick(x.id)}><Icon d={ICONS[x.id]} />{x.title}{fresh.has(x.id) && <span class="vault-new">New</span>}</MenuItem>)}
      <MenuItem on={current === BOOKMARKS_PAGE.id} onClick={() => { if (current !== BOOKMARKS_PAGE.id) location.hash = BOOKMARKS_PAGE.href }}>
        <Icon d={ICONS.bookmarks} />{BOOKMARKS_PAGE.title}
      </MenuItem>
      <MenuItem on={current === EMOJI_PAGE.id} onClick={() => { if (current !== EMOJI_PAGE.id) location.hash = EMOJI_PAGE.href }}>
        <Icon d={ICONS.emoji} />{EMOJI_PAGE.title}
      </MenuItem>
      <MenuItem on={current === NOTIFICATIONS_PAGE.id} onClick={() => { if (current !== NOTIFICATIONS_PAGE.id) location.hash = NOTIFICATIONS_PAGE.href }}>
        <Icon d={ICONS.bell} />{NOTIFICATIONS_PAGE.title}
      </MenuItem>
      <hr />
      <MenuItem onClick={openDashboard}><Icon d={ICONS.dashboard} />Vault Dashboard</MenuItem>
    </Menu>
  )
}
