// Settings › Appearance (iPhone AppearanceSettingsView): Mode (dark, light or auto), Accent colour, Feed Text, Buttons
// (Solid Buttons), Tab Bar,
// Translation, Posts (Carded or Uncarded, and the logo) and Reactions, with the phone's headers and footers.
// Then Profiles: Follower Counts from Vertex (Logen 2026-12-02, moved here from Privacy with the same words; net/vertex.js,
// this device only, off by default), which asks Vertex only with a key kept in this browser.
// Post buttons (the zap switch) moved to the Wallet screen's Zaps card (plan W-W1).
// Text size is the browser's own zoom on the web; the iPhone's New Posts Pill and Zaps Only aren't settings here.
import { LineLimitSteppers } from "../../components/LineLimitSteppers.jsx"
import { NostrVaultLogoSwitch } from "../../components/NostrVaultLogoSwitch.jsx"
import { DefaultReactionRow } from "../../components/DefaultReactionRow.jsx"
import { CollapseMenuSwitch } from "../../components/CollapseMenuSwitch.jsx"
import { SolidButtonsSwitch } from "../../components/SolidButtonsSwitch.jsx"
import { AppearanceModePicker } from "../../components/AppearanceModePicker.jsx"
import { AccentColorPicker } from "../../components/AccentColorPicker.jsx"
import { TranslationSettings } from "../../components/TranslationSettings.jsx"
import { PostStylePicker } from "../../components/PostStylePicker.jsx"
import { Section } from "./Section.jsx"
import { useState } from "preact/hooks"
import { setVertexLookups } from "../../net/vertex.js"
import { VERTEX_KEY_NOTE, VERTEX_SECTION, privacySwitch } from "./privacy-sections.js"
import { Row } from "./PrivacyPage.jsx"

/** Profiles › Follower Counts from Vertex: off, a profile counts followers in your web of trust; on, Vertex's count. */
function VertexSection({ ctx }) {
  const [, bump] = useState(0)
  const s = VERTEX_SECTION, { on, can } = privacySwitch(s)
  return (
    <Section label={s.label} note={s.note}>
      <Row s={s} on={on} can={can} onChange={v => { setVertexLookups(v); bump(n => n + 1) }} />
      {on && ctx?.signer?.method !== "local" && <p class="settings-note muted small">{VERTEX_KEY_NOTE}</p>}
    </Section>
  )
}

export function AppearancePage({ ctx }) {
  return (
    <>
      <Section label="Appearance"><AppearanceModePicker /></Section>
      <Section label="Accent"><AccentColorPicker /></Section>
      <Section label="Feed Text"><LineLimitSteppers /></Section>
      <Section label="Buttons" note="Bars, menus and floating buttons get a solid fill instead of see-through glass, easier to read over photos."><SolidButtonsSwitch /></Section>
      <Section label="Tab Bar" note="On a phone-size window."><CollapseMenuSwitch /></Section>
      <Section label="Translation"><TranslationSettings /></Section>
      <Section label="Posts"><PostStylePicker /><NostrVaultLogoSwitch /></Section>
      <Section label="Reactions"><DefaultReactionRow /></Section>
      <VertexSection ctx={ctx} />
      <p class="settings-note muted small">Text size follows your browser's zoom (⌘ + and ⌘ − on a Mac, Ctrl + and Ctrl − elsewhere).</p>
    </>
  )
}
