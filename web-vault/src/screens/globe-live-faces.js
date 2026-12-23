// Live people on the Web of Trust globe: a still ring at their face's normal size, red for a stream and purple for a
// HiveTalk room, no glow and no pulse. The web twin of Apple GlobeScene's live faces and Android GlobeLiveFaces.kt.
// `live`: Map(pk -> session) (net/wot-live-sessions.js byPerson).

/** Ring, dot and badge colours by session kind; styles/wot-live.css has the same two. */
export const LIVE_COLOUR = { stream: "rgb(255 59 48)", room: "rgb(168 102 255)" }

/** Someone who is a star becomes a face while live, but only on the inner globe's everyday picture: with a path traced
 *  only its people are faces, and someone a layer or filter puts back stays back. */
export const liveFace = (live, pk, { traced, shade }) => !traced && shade === 1 && !!live?.has(pk)

/** The live ring round a face just drawn at (x, y). */
export function drawLiveRing(g, session, x, y, r) {
  g.beginPath(); g.arc(x, y, r, 0, 2 * Math.PI)
  g.lineWidth = Math.max(2, r * 0.2); g.strokeStyle = LIVE_COLOUR[session.kind]; g.stroke()
}
