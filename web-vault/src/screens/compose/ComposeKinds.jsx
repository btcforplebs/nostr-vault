// What New Post writes: a note, an article, a recipe, a poll or a highlight. The iPhone picks the composer from the feed you're on
// (Views/FeedActions.swift); the web has one Post button, so the choice sits at the top of the sheet instead.
// Each kind keeps its own draft, so switching never loses what's written.
// Vite only: the node tests load this file without a CSS loader.
if (import.meta.env) import("../../styles/compose-kinds.css")

import { COMPOSE_TYPES } from "./compose-types.js"
import { addressRelays, composeHrefFor } from "../../net/relays-feed.js"
export { COMPOSE_TYPES, composeHref, composeType } from "./compose-types.js"

/** Replaces the address, so Back still closes Compose instead of stepping through the kinds. A Relays-feed post keeps
 *  its relays when switching between a note and a poll (relays-feed.js composeHrefFor); other kinds go the usual way. */
export function ComposeKinds({ type }) {
  return (
    <nav class="segmented compose-kinds" aria-label="What to post">
      {COMPOSE_TYPES.map(([t, label]) => (
        <button key={t} type="button" class={t === type ? "on" : ""} aria-current={t === type ? "page" : undefined}
          onClick={() => { if (t !== type) location.replace(composeHrefFor(t, addressRelays())) }}>{label}</button>
      ))}
    </nav>
  )
}
