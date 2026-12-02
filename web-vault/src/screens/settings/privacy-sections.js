// Settings › Privacy's words and switches (PrivacyPage.jsx), plain JS so the node tests read them.
import { vertexLookups } from "../../net/vertex.js"

/** The page's sections: a label, its note, and the one switch. `key`: the setting it changes; none = not on the web yet. */
export const PRIVACY_SECTIONS = [
  { label: "Profiles", note: "Off, a profile's follower count comes from your relays, which may count fewer.", title: "Follower Counts from Vertex", info: "privacy.vertex", key: "vertex" },
  { label: "Articles", note: "Off, a locked Fanfares article links out to Fanfares, where you open it.", title: "Check Fanfares Articles", info: "privacy.fanfares" },
]

export const WEB_NOTE = "Nostr Vault on the web doesn't check Fanfares articles yet, so that one stays off here."

/** Under the Vertex switch when it's on but this sign-in can't use it (the iPhone asks only with a local key too). */
export const VERTEX_KEY_NOTE = "Vertex is asked only with a key kept in this browser, so an extension or bunker isn't asked to sign for every profile you open."

/** The value a section's switch shows, and whether it can change. */
export const privacySwitch = (s, read = { vertex: vertexLookups }) => (s.key && read[s.key] ? { on: !!read[s.key](), can: true } : { on: false, can: false })
