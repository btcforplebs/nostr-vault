// Lighter media during the guide and on slow links (Logen go ee12548d, item 5 of the first-run plan): thumbnails only
// and no autoplay. On a slow first connection, full photos and autoplaying videos used 112 MB in 13 minutes on the
// iPhone and starved the follow checks (RESEARCH/NV_FIRST_RUN_APPLE_2026_12_03.md Break 5). A photo then draws its
// imeta `thumb` (NIP-92/94) when the note names one, else a tap-to-load tile; a video waits for its play control with
// preload="none" and its poster if any (components/LiteMedia.jsx).
// - The guide: a new account made in this browser until its tour is closed, or any account still under the Everyone
//   lock (fewer than 5 follows: global-trust.js everyoneLocked), which is when the screened hashtag page shows.
//   main.jsx keeps it up to date (setGuide).
// - Low data (net/low-data.js): Settings › Media & Cache › Low Data, On, or Auto when the browser says the link is slow
//   or metered (Save-Data, 3g or slower, cellular). Safari and Firefox don't say, so there it is the switch.

import { lowDataOn } from "./low-data.js"

let guide = false
export const setGuide = on => { guide = !!on }
export const inGuide = () => guide

const SLOW = new Set(["slow-2g", "2g", "3g"])
/** Does this browser say its link is slow? `connection`: navigator.connection (tests pass their own). */
export function slowLink(connection = globalThis.navigator?.connection) {
  if (!connection) return false
  return !!connection.saveData || SLOW.has(connection.effectiveType)
}

/** Thumbnails only and no autoplay, now? Read as each picture or video mounts (like media-prefs.js autoplayOn). */
export const liteMedia = (connection) => guide || lowDataOn(connection)

/** Is this account in the guide? `tourOpen`: a new account made here whose tour isn't closed yet (main.jsx `tour`);
 *  `locked`: fewer than 5 follows. */
export const guideFor = ({ tourOpen, locked }) => !!(tourOpen || locked)
