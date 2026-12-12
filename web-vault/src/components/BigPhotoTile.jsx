// A feed photo over the cap (small-image.js PHOTO_CAP_BYTES, Logen ec8e012e): its size and one tap to load it, in
// place of a download nobody asked for. The tile keeps the photo's shape when the note says it (imeta dim), so the
// card doesn't jump when it loads. One tap loads that photo only; nothing is remembered past the screen.
// Its look is in media.css (.big-photo-tile), which every photo path already loads (boot-sheets.js pins it).

/** Bytes as the tile says them: "9.8 MB"; -1 (the server didn't say) is "over 1 MB" (`cap`), or "size unknown" when
 *  there was no cap to go over (cap 0: the server wouldn't say at all). */
export function photoSize(bytes, cap = 1_000_000) {
  if (!(bytes > 0)) return cap > 0 ? `over ${Math.round(cap / 1e6)} MB` : "size unknown"
  return bytes >= 10e6 ? `${Math.round(bytes / 1e6)} MB` : `${(bytes / 1e6).toFixed(1)} MB`
}

/** `size`: bytes (-1 unknown); `item`: { width?, height? } for the shape; `onLoad`: the tap; `cap`: the cap it went
 *  over (Low data's 5 MB, media-policy.js). */
export function BigPhotoTile({ size, item, onLoad, maxH = 400, cap = 1_000_000 }) {
  const said = photoSize(size, cap)
  const shape = item?.width > 0 && item?.height > 0 ? { aspectRatio: `${item.width} / ${item.height}`, maxHeight: maxH } : null
  return (
    <button type="button" class={`media-tap big-photo-tile${shape ? " shaped" : ""}`} style={shape ?? undefined}
      onClick={e => { e.stopPropagation(); e.preventDefault?.(); onLoad() }} aria-label={`Load photo, ${said}`}>
      <span class="big-photo-icon" aria-hidden="true">
        <svg viewBox="0 0 24 24" width="22" height="22" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><rect x="3" y="5" width="18" height="14" rx="2.5" /><circle cx="9" cy="10" r="1.6" /><path d="m21 16-5-5-9 8" /></svg>
      </span>
      <span class="big-photo-label" aria-hidden="true">Photo · {said}</span>
      <span class="big-photo-hint" aria-hidden="true">Tap to load</span>
    </button>
  )
}

/** The condensed row's square: the size only (the row's tap opens the thread, where the full tile is). */
export function BigPhotoThumb({ size, px }) {
  return <span class="big-photo-thumb" style={{ width: px, height: px }} title={`Photo, ${photoSize(size)}`}>{photoSize(size).replace("over ", ">")}</span>
}
