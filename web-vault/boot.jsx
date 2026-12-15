// The page's entry (NU9, bug+perf board 12-05). Someone signed in gets the app (main.jsx) as before. A visitor who
// isn't gets only Welcome, sign-in and Create an account (src/guest/guest-boot.jsx): main.jsx's static graph was 36
// JS files, 547 KB gzipped, before Welcome could draw. Signing in there hands over to main.jsx with the signer it
// made, in the same page.
// The boot stylesheet is the app's (main.jsx imports the same sheets, in the same order), so Welcome looks as it did.
// First, before anything draws: no link may carry a javascript: URL (src/security/href-guard.js).
import "./src/security/href-guard.js"
import "./src/styles/app.css"
import "./src/styles/quotes.css"
import "./src/styles/dms.css"
import "./src/styles/groups.css"
import "./src/styles/group-voice.css"
import "./src/styles/group-live.css"
import "./src/styles/group-admin.css"
import "./src/styles/settings.css"
import "./src/styles/boot-sheets.js"
import { loadSession } from "./src/session.js"
import { BOX } from "./src/box/mode.js"

const app = () => import("./main.jsx")
// A box always opens its app: its vault is the box (src/box/mode.js).
if (loadSession() || BOX) app().then(m => m.start())
else import("./src/guest/guest-boot.jsx").then(g => g.startGuest(document.getElementById("app"), app))
