// Settings › Privacy's words and switches (PrivacyPage.jsx), plain JS so the node tests read them. Follower Counts from
// Vertex moved to Settings › Appearance (Logen 2026-12-02, AppearancePage.jsx VertexSection), its words kept here.
import { vertexLookups } from "../../net/vertex.js"
import { linkPreviews, setLinkPreviews } from "../../components/link-preview.js"

/** The page's sections: a label, its note, and the one switch. `key`: the setting it changes; none = not on the web yet. */
export const PRIVACY_SECTIONS = [
  { label: "Articles", note: "Off, a locked Fanfares article links out to Fanfares, where you open it.", title: "Check Fanfares Articles", info: "privacy.fanfares" },
  { label: "Links", note: "Previews are fetched by this device from the linked site. That site sees your IP address. Off, a link shows only its domain and nothing is fetched.", title: "Load Link Previews", key: "linkPreviews" },
]

/** Settings › Appearance › Profiles: the Vertex switch (off by default). Off, a profile's followers are those in your
 *  web of trust; on, every follower Vertex counts. */
export const VERTEX_SECTION = { label: "Profiles", note: "Off, a profile shows how many people in your web of trust follow them. On, it shows how many follow them across the network.", title: "Follower Counts from Vertex", info: "privacy.vertex", key: "vertex" }

export const WEB_NOTE = "Nostr Vault on the web doesn't check Fanfares articles yet, so that one stays off here."

/** Under the Vertex switch when it's on but this sign-in can't use it (the iPhone asks only with a local key too). */
export const VERTEX_KEY_NOTE = "Vertex is asked only with a key kept in this browser, so an extension or bunker isn't asked to sign for every profile you open."

/** The value a section's switch shows, and whether it can change. */
export const privacySwitch = (s, read = { vertex: vertexLookups, linkPreviews }) => (s.key && read[s.key] ? { on: !!read[s.key](), can: true } : { on: false, can: false })

/** The setters for the switches Privacy can change. */
export const PRIVACY_SETTERS = { linkPreviews: setLinkPreviews }
