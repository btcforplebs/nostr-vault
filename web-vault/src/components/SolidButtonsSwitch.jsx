// Settings › Appearance › Buttons › Solid Buttons (net/solid-buttons.js): the glassy chrome turns opaque. Off until
// turned on; the same switch row as Collapse Menu on Scroll.
import { useState } from "preact/hooks"
import { setSolidButtons, solidButtons } from "../net/solid-buttons.js"

export function SolidButtonsSwitch() {
  const [on, setOn] = useState(() => solidButtons())
  return (
    <label class="settings-row static notify-switch">
      <span class="settings-title">Solid Buttons</span>
      <input type="checkbox" role="switch" checked={on} onChange={e => { setSolidButtons(e.currentTarget.checked); setOn(solidButtons()) }} />
    </label>
  )
}
