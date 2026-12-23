// Pay on an invoice in a message (MessageInvoice.jsx): the Wallet page's Send (screens/WalletSend.jsx) as it is there, with
// the invoice already in its box. That screen shows the amount, asks once more, and is the only thing here that pays: once per invoice, and the card keeps the answer if this closes (net/message-paid.js).
import { createPortal } from "preact/compat"
import { Dialog } from "./Moderation.jsx"
import { useWallet } from "./ZapButton.jsx"
import { WalletSend } from "../screens/WalletSend.jsx"

/** On the page, not in the bubble: holding or swiping in it must not reach the message under it. */
export const MessagePaySheet = props => createPortal(<PaySheet {...props} />, document.body)

function PaySheet({ invoice, onClose }) {
  const wallet = useWallet()
  return (
    <Dialog label="Pay a Lightning invoice" onClose={onClose}>
      {wallet.status === "loading" ? <p class="muted">Opening your wallet…</p>
        : wallet.status === "ready" ? <WalletSend wallet={wallet} initial={invoice} />
        : <p>Connect a wallet in the Wallet tab to pay invoices here.</p>}
      <button type="button" onClick={onClose}>Close</button>
    </Dialog>
  )
}
