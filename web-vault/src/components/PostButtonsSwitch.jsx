// Wallet & Zaps › Zaps › "Zap buttons on posts" (plan W-W1; it was Settings › Appearance › Post buttons). A real switch,
// live everywhere at once (net/post-buttons.js tells every bolt). `disabled`: no wallet yet, so there is nothing to zap
// from; it reads off until one is connected, then the first wallet turns it on (autoOnZapButtons).
import { setZapButton } from "../net/post-buttons.js"
import { useZapButtonOn } from "./ZapButton.jsx"

export function PostButtonsSwitch({ disabled = false }) {
  const on = useZapButtonOn()
  return (
    <label class="wallet-row notify-switch">
      <span>Zap buttons on posts</span>
      <input type="checkbox" role="switch" checked={on && !disabled} disabled={disabled}
        aria-describedby="zap-buttons-note" onChange={e => setZapButton(e.currentTarget.checked)} />
    </label>
  )
}
