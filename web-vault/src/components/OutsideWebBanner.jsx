// A profile of someone outside your web (RESEARCH/NV_WEB_PROFILE_OUTSIDE_WEB_AUDIT.md item 7, Logen 2026-11-28): their
// notes and media stay hidden behind this banner until Show anyway is tapped, like the blocked banner. outside-web.js
// profileVeil decides when it shows.
export function OutsideWebBanner({ name, onShow }) {
  return (
    <div class="outside-banner" role="status">
      <span>{name} is outside your web, so their notes and media are hidden.</span>
      <button type="button" class="small" onClick={onShow}>Show anyway</button>
    </div>
  )
}
