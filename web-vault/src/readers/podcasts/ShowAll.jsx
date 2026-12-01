// The "Show all" / "Show less" under a capped Podcasts section (Podcasts page plan 2026-12-01).
export function ShowAll({ more, open, onToggle }) {
  if (!more) return null
  return <button type="button" class="link small podcast-more" aria-expanded={open} onClick={onToggle}>{open ? "Show less" : "Show all"}</button>
}
