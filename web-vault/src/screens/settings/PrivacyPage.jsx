// Settings › Privacy (iPhone PrivacySettingsView): the two lookups that send a request signed by your key to a third
// party, with the phone's words. Follower Counts from Vertex works here as on the phone (net/vertex.js, this device
// only, off by default) and needs a key kept in this browser; Fanfares isn't asked on the web (a locked article links
// out to Fanfares, readers/ArticlesScreen.jsx), so that switch shows off and can't be turned on yet. Then Podcasts'
// "Share my shows" (PodcastSharingSection.jsx), which the web does have.
import { useState } from "preact/hooks"
import { SettingInfo } from "../../components/SettingInfo.jsx"
import { setVertexLookups } from "../../net/vertex.js"
import { PRIVACY_SECTIONS, VERTEX_KEY_NOTE, WEB_NOTE, privacySwitch } from "./privacy-sections.js"
import { PodcastSharingSection } from "./PodcastSharingSection.jsx"
import { Section } from "./Section.jsx"

export { PRIVACY_SECTIONS, WEB_NOTE, VERTEX_KEY_NOTE, privacySwitch }

const Row = ({ s, on, can, onChange }) => (
  <label class="settings-row static notify-switch">
    <span class="settings-title">{s.title}<SettingInfo topic={s.info} /></span>
    {can
      ? <input type="checkbox" role="switch" checked={on} onChange={e => onChange(e.currentTarget.checked)} />
      : <input type="checkbox" role="switch" checked={false} disabled aria-describedby="privacy-web-note" />}
  </label>
)

export function PrivacyPage({ ctx }) {
  const [, bump] = useState(0)
  const set = { vertex: v => setVertexLookups(v) }
  const local = ctx?.signer?.method === "local"
  return (
    <>
      {PRIVACY_SECTIONS.map(s => {
        const { on, can } = privacySwitch(s)
        return (
          <Section key={s.label} label={s.label} note={s.note}>
            <Row s={s} on={on} can={can} onChange={v => { set[s.key](v); bump(n => n + 1) }} />
            {s.key === "vertex" && on && !local && <p class="settings-note muted small">{VERTEX_KEY_NOTE}</p>}
          </Section>
        )
      })}
      <p class="settings-note muted small" id="privacy-web-note">{WEB_NOTE}</p>
      {ctx?.session?.pubkey && <PodcastSharingSection ctx={ctx} />}
    </>
  )
}
