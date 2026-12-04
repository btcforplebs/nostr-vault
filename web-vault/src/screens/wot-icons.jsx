// The Web of Trust's icons (TrustMap.Layer.symbolName look-alikes and the WoT bar's buttons), on their own so the tab
// bar's hold menu (DockTabMenu.jsx) can draw them without pulling WotTopBar.jsx into the boot bundle.
import { FEED_ICON } from "../components/FeedPickerMenu.jsx"

/** A circle as path data, for the icons drawn from dots. */
const dot = (x, y, r) => `M${x - r} ${y}a${r} ${r} 0 1 0 ${2 * r} 0a${r} ${r} 0 1 0 ${-2 * r} 0`
// SF Symbol look-alikes for TrustMap.Layer.symbolName and the bar's buttons.
export const WOT_ICON = {
  everyone: [dot(12, 12, 2), dot(12, 5.5, 2), dot(12, 18.5, 2), dot(6.4, 8.8, 2), dot(17.6, 8.8, 2), dot(6.4, 15.2, 2), dot(17.6, 15.2, 2)].join(""), // circle.hexagongrid
  following: FEED_ICON.following, // person.2.fill
  close: "M12 10a3 3 0 1 0 0-6 3 3 0 0 0 0 6zM6.5 20v-.5a5.5 5.5 0 0 1 11 0v.5M5 11a2.4 2.4 0 1 0 0-4.8M19 11a2.4 2.4 0 1 1 0-4.8M2 18v-.4A4 4 0 0 1 5 13.7M22 18v-.4a4 4 0 0 0-3-3.9", // person.3.sequence.fill
  furtherOut: "M12 3a9 9 0 1 1 0 18 9 9 0 0 1 0-18z", // circle.dashed (dashed when drawn)
  search: "M11 18a7 7 0 1 0 0-14 7 7 0 0 0 0 14zM20.5 20.5 16 16",
  followsBack: "M7 4 3 8l4 4M3 8h18M17 12l4 4-4 4M21 16H3", // arrow.left.arrow.right
  rebuild: "M21 12a9 9 0 1 1-3-6.7L21 8M21 3v5h-5", // arrow.clockwise
  clear: "M15 9l-6 6M9 9l6 6",
}
/** Hop 3, 4 and 5: the digit in a circle (SF Symbol 3.circle). */
const HopIcon = ({ digit, size }) => (
  <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" stroke-width="2" aria-hidden="true">
    <circle cx="12" cy="12" r="9" />
    <text x="12" y="16.2" text-anchor="middle" font-size="11.5" font-weight="700" fill="currentColor" stroke="none" font-family="-apple-system, system-ui, sans-serif">{digit}</text>
  </svg>
)
export const WotIcon = ({ name, size = 18 }) => /^hop\d$/.test(name) ? <HopIcon digit={name.slice(3)} size={size} /> : (
  <svg viewBox="0 0 24 24" width={size} height={size} fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round"
    stroke-linejoin="round" stroke-dasharray={name === "furtherOut" ? "2.6 2.4" : undefined} aria-hidden="true"><path d={WOT_ICON[name]} /></svg>
)
