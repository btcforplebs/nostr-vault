// Settings › Appearance (iPhone AppearanceSettingsView): Mode (dark, light or auto), Accent colour, Feed Text, Tab Bar,
// Translation, Posts (Carded or Uncarded, and the logo), Post buttons and Reactions, with the phone's headers and footers.
// Text size is the browser's own zoom on the web; the iPhone's New Posts Pill and Zaps Only aren't settings here.
import { LineLimitSteppers } from "../../components/LineLimitSteppers.jsx"
import { NostrVaultLogoSwitch } from "../../components/NostrVaultLogoSwitch.jsx"
import { PostButtonsSwitch } from "../../components/PostButtonsSwitch.jsx"
import { DefaultReactionRow } from "../../components/DefaultReactionRow.jsx"
import { CollapseMenuSwitch } from "../../components/CollapseMenuSwitch.jsx"
import { AppearanceModePicker } from "../../components/AppearanceModePicker.jsx"
import { AccentColorPicker } from "../../components/AccentColorPicker.jsx"
import { TranslationSettings } from "../../components/TranslationSettings.jsx"
import { PostStylePicker } from "../../components/PostStylePicker.jsx"
import { Section } from "./Section.jsx"

export function AppearancePage() {
  return (
    <>
      <Section label="Appearance"><AppearanceModePicker /></Section>
      <Section label="Accent"><AccentColorPicker /></Section>
      <Section label="Feed Text"><LineLimitSteppers /></Section>
      <Section label="Tab Bar" note="On a phone-size window."><CollapseMenuSwitch /></Section>
      <Section label="Translation"><TranslationSettings /></Section>
      <Section label="Posts"><PostStylePicker /><NostrVaultLogoSwitch /></Section>
      <Section label="Post buttons"><PostButtonsSwitch /></Section>
      <Section label="Reactions"><DefaultReactionRow /></Section>
      <p class="settings-note muted small">Text size follows your browser's zoom (⌘ + and ⌘ − on a Mac, Ctrl + and Ctrl − elsewhere).</p>
    </>
  )
}
