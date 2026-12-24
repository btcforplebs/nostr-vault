// An account's name and sign-in method as the account switcher, Accounts and the Sidebar show them. Their own file so
// the tab bar's switcher doesn't pull the sign-in screen (and its QR code) into the boot bundle.
import { npubEncode } from "nostr-tools/nip19"

export const accountName = (account, profile) => profile?.name || npubEncode(account.pubkey).slice(0, 16) + "…"
export const methodLabel = account => account.method === "nip46" ? "Remote signer (bunker)" : account.method === "readonly" ? "Read-only" : account.method === "local" ? "Key in this browser" : account.method === "app" ? "Key on this computer" : "Browser extension"
