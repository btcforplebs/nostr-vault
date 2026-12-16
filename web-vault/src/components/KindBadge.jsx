// The kind's badge leading a Notifications or Vault row (VaultActivityRow.style): SF Symbols there, the same shapes
// here. Its colour comes from the row's notif-<type> class (styles/notifications.css).
const svg = (...d) => <svg viewBox="0 0 24 24" width="16" height="16" fill="none" stroke="currentColor" stroke-width="2.2" stroke-linecap="round" stroke-linejoin="round">{d.map(x => typeof x === "string" ? <path d={x} /> : x)}</svg>
const solid = d => <svg viewBox="0 0 24 24" width="16" height="16" fill="currentColor"><path d={d} /></svg>
export const BADGES = {
  reply: svg("M9 14 4 9l5-5", "M4 9h10.5a5.5 5.5 0 0 1 0 11H11"),
  mention: svg(<circle cx="12" cy="12" r="4" />, "M16 8v5a3 3 0 0 0 6 0v-1a10 10 0 1 0-4 8"),
  quote: solid("M5 3h14a3 3 0 0 1 3 3v9a3 3 0 0 1-3 3H9l-5 4v-4H5a3 3 0 0 1-3-3V6a3 3 0 0 1 3-3Zm3 5v4h2.2c0 1-.6 1.6-1.6 1.8v1.4c2.1-.2 3.4-1.6 3.4-3.6V8Zm6 0v4h2.2c0 1-.6 1.6-1.6 1.8v1.4c2.1-.2 3.4-1.6 3.4-3.6V8Z"),
  reaction: solid("M12 21s-7.5-4.6-9.6-9.3C.9 8.4 2.9 4.5 6.6 4.5c2.1 0 3.9 1.2 5.4 3.1 1.5-1.9 3.3-3.1 5.4-3.1 3.7 0 5.7 3.9 4.2 7.2C19.5 16.4 12 21 12 21Z"),
  repost: svg("m17 2 4 4-4 4", "M3 11v-1a4 4 0 0 1 4-4h14", "m7 22-4-4 4-4", "M21 13v1a4 4 0 0 1-4 4H3"),
  zap: solid("M13.5 2 4 13.5h6.5L9.5 22 20 9.5h-6.5L13.5 2Z"),
  article: svg("M14 2H6a2 2 0 0 0-2 2v16a2 2 0 0 0 2 2h12a2 2 0 0 0 2-2V8Z", "M14 2v6h6", "M16 13H8", "M16 17H8", "M10 9H8"),
  highlight: svg("m9 11-6 6v3h9l3-3", "m22 12-4.6 4.6a2 2 0 0 1-2.8 0l-5.2-5.2a2 2 0 0 1 0-2.8L14 4"),
  follow: svg("M16 21v-2a4 4 0 0 0-4-4H6a4 4 0 0 0-4 4v2", <circle cx="9" cy="7" r="4" />, "M19 8v6", "M22 11h-6"),
}

/** `type`: a Notifications row type (reply, mention, quote, reaction, repost, zap, article, highlight, follow). */
export const KindBadge = ({ type }) => BADGES[type] ? <span class="notif-badge" aria-hidden="true">{BADGES[type]}</span> : null
