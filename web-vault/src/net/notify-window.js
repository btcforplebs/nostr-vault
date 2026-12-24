// The Linux app's tray says "something new" while its window is closed (linux/native/desktop/nv_alerts.py). It can't
// read this page's storage, so the page tells the window what the user picked in Settings › Notifications: whether
// alerts are on, and for mentions, replies and messages. Nothing else is sent: no account, no counts. A browser has no
// such window, so there this does nothing.
import { notifyOn, onNotifyPref } from "./notify-watch.js"
import { readTypes, onTypes } from "./notify-prefs.js"

/** Tells the window now, and again on each change, until the returned stop() (signed out), which says "off". */
export function tellWindow(win = globalThis) {
  const post = on => {
    const { mentions, replies, dms } = readTypes()
    try { win.webkit?.messageHandlers?.nvAlerts?.postMessage(JSON.stringify({ on, mentions, replies, dms })) } catch {}
  }
  const tell = () => post(notifyOn())
  const offs = [onNotifyPref(tell), onTypes(tell)]
  tell()
  return () => { for (const off of offs) off(); post(false) }
}
