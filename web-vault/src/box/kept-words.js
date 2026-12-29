// What stays and what goes, said for a box (the Linux app, Start9, Umbrel, Docker). There the notes, messages and
// files live in the box's vault, not in this browser: signing out drops only this window's sign-in, drafts and caches
// (haven/vault.js forgetThisBrowser), and there may be no phone at all.
import { clientName, LINUX_CLIENT_NAME } from "../net/client-tag.js"
import { BOX } from "./mode.js"

/** Where the vault is, for someone reading this page: in the Linux app's window, this computer; else the box. */
const place = ua => (clientName(ua) === LINUX_CLIENT_NAME ? "this computer" : "this box")

/** null in a build for a browser, whose words stay as they are. `app`: this account's key is kept by the Linux app;
 *  `method`: how it signs in (session.js); `name`: its name, for removeNote. */
export function keptWords({ box = BOX, ua, method, app = method === "app", name = "this account" } = {}) {
  if (!box) return null
  const at = place(ua), here = at === "this computer" ? "here" : "in this browser"
  const stay = `Your notes, messages and files stay in the vault on ${at}.`
  return {
    signIn: `Your notes, messages and files are kept in the vault on ${at}.`,
    offline: `Offline: showing what the vault on ${at} holds`,
    signOutNote: `Signing out deletes your sign-in and drafts ${here}${app ? ", with your key. The app asks you about the key first" : ""}. ${stay}`,
    signOutAsk: `Sign out? This deletes your sign-in and drafts ${here}${app ? ", with your key: the app asks you about it first" : ""}. ${stay}`,
    removeNote: `This removes ${name} from Nostr Vault ${here}, with its drafts${app ? " and its key (the app asks you about the key first)" : method === "nip46" ? " and its bunker connection" : method === "local" ? " and the locked key kept here, which nobody can get back for you (switch to it first to copy it)" : ""}. ${stay} You will need ${app ? "the copy of its key you saved" : "its signer"} again to sign back in.`,
    resetNote: `Reset Everything signs every account out, deletes their drafts and any key kept ${here}, and puts every setting back. ${stay}`,
    resetAsk: `Reset everything? This signs every account out and deletes their drafts, their settings and the key of any account kept only here. A key with no backup elsewhere can't be recovered. ${stay}`,
  }
}
