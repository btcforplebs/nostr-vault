// Settings › Privacy (iPhone PrivacySettingsView), with the phone's words. Follower Counts from Vertex lives in
// Settings › Appearance on the web (Logen 2026-12-02, AppearancePage.jsx). Fanfares isn't asked on the web (a locked
// article links out to Fanfares, readers/ArticlesScreen.jsx), so that switch shows off and can't be turned on yet. Then
// Podcasts' "Share my shows" (PodcastSharingSection.jsx), which the web does have.
import { useState } from "preact/hooks"
import { SettingInfo } from "../../components/SettingInfo.jsx"
import { PRIVACY_SECTIONS, PRIVACY_SETTERS, WEB_NOTE, privacySwitch } from "./privacy-sections.js"
import { PodcastSharingSection } from "./PodcastSharingSection.jsx"
import { Section } from "./Section.jsx"

export { PRIVACY_SECTIONS, WEB_NOTE, privacySwitch }

export const Row = ({ s, on, can, onChange }) => (
  <label class="settings-row static notify-switch">
    <span class="settings-title">{s.title}<SettingInfo topic={s.info} /></span>
    {can
      ? <input type="checkbox" role="switch" checked={on} onChange={e => onChange(e.currentTarget.checked)} />
      : <input type="checkbox" role="switch" checked={false} disabled aria-describedby="privacy-web-note" />}
  </label>
)

export function PrivacyPage({ ctx }) {
  const [, bump] = useState(0)
  return (
    <>
      {PRIVACY_SECTIONS.map(s => {
        const { on, can } = privacySwitch(s)
        return (
          <Section key={s.label} label={s.label} note={s.note}>
            <Row s={s} on={on} can={can} onChange={v => { PRIVACY_SETTERS[s.key]?.(v); bump(n => n + 1) }} />
          </Section>
        )
      })}
      <p class="settings-note muted small" id="privacy-web-note">{WEB_NOTE}</p>
      {ctx?.session?.pubkey && <PodcastSharingSection ctx={ctx} />}
    </>
  )
}
