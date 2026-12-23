// A Lightning invoice in a message, as a card under the words (Apple LightningInvoiceCard): its amount, note and time left
// are read from the invoice itself (net/message-money.js), so drawing it asks nobody, the wallet included. Pay only opens
// the wallet's own Send with the invoice in it (MessagePaySheet.jsx); its confirm step is the one thing that pays. `pay`
// false (a request you haven't answered): the amount and Copy.
import { useEffect, useState } from "preact/hooks"
import { lazyScreen } from "../screens/lazy.jsx"
import { CopyButton } from "./CopyButton.jsx"
import { amountText, expiryText } from "../net/message-money.js"
import { onPaidState, paidState } from "../net/message-paid.js"
import { clean } from "../net/clean-mode.js"
if (import.meta.env) import("../styles/message-card.css")

const Sheet = lazyScreen("MessagePaySheet", () => import("./MessagePaySheet.jsx"), { fallback: () => null, failed: () => null })
const SAYS = { paying: "Paying…", paid: "Paid", unsure: "May be paid. Check History in Wallet" }
const seconds = () => Math.floor(Date.now() / 1000)

export function MessageInvoice({ invoice, details, pay = false }) {
  const [now, setNow] = useState(seconds)
  const [sheet, setSheet] = useState(false)
  const [state, setState] = useState(() => paidState(invoice)) // paid from here, or on its way
  useEffect(() => { const look = () => setState(paidState(invoice)); look(); return onPaidState(look) }, [invoice])
  const expired = details.expires <= now
  useEffect(() => { if (!pay || expired) return; const t = setInterval(() => setNow(seconds()), 30_000); return () => clearInterval(t) }, [pay, expired])
  const open = e => { e.stopPropagation(); setNow(seconds()); if (details.expires > seconds() && !paidState(invoice)) setSheet(true) }
  return (
    <span class={`msg-card msg-invoice${pay ? "" : " asked"}`}>
      <span class="msg-card-label">{details.test ? "Test invoice, not real sats" : "Lightning invoice"}</span>
      <span class="msg-invoice-amount">{amountText(details.amount)}</span>
      {pay && <span class="msg-invoice-note"><bdi>{clean(details.memo)}</bdi></span>}
      {pay && <span class="msg-invoice-time">{SAYS[state] ?? expiryText(details.expires, now)}</span>}
      <span class="msg-invoice-acts">
        {pay && !expired && !state && !details.test && <button type="button" class="small primary" onClick={open}>Pay</button>}
        <CopyButton text={invoice} label="Copy the invoice" />
      </span>
      {sheet && <Sheet invoice={invoice} onClose={() => setSheet(false)} />}
    </span>
  )
}
