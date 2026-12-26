"""Does Join in a voice room hand the room to the default browser from the Linux window?
  python3 -I voice-handoff-probe.py <path to nostr-vault-desktop> [handoff.js]
No packaged WebKitGTK can join a voice room, Arch's included, which has RTCPeerConnection. So the web app's Join always
opens the group's page at nostrvault.app in the browser from this window (web-vault/src/net/voice-handoff.js).
This builds the window (make_window: its web view, user agent and decide-policy), loads a page at the vault's origin
with [handoff.js] (that module, bundled to set window.nvHandoff; without it, STAND_IN below does the same), and taps a Join that does what the app's does. The
window's nv_heal.launch_uri is swapped for a recorder, so nothing really opens. Prints one line per result:
  UA <yes|no>         the page sees the window's NostrVaultLinux mark
  RTC <none|present>  typeof RTCPeerConnection
  NEEDS <true|false>  voiceNeedsBrowser() on this page
  LAUNCH <uri>        each address the window handed to the system (none: no line)
  WEBRTC <uri|none>   the same tap with a stand-in RTCPeerConnection: must hand off the same address
  CONTROL <uri|none>  the same tap with a browser's user agent (no NostrVaultLinux mark): must hand nothing off
Exits 0 when both taps launched the nostrvault.app address, once each, and the control launched nothing."""
import importlib.machinery
import importlib.util
import json
import os
import sys

# What web-vault/src/net/voice-handoff.js does, for a run with no bundle (CI's mic-test.sh): its own tests are in
# web-vault/test/voice-handoff.test.mjs; this one is about the window, which must let the tap's window.open out.
STAND_IN = """window.nvHandoff = {
  ref: "wss://pyramid.example'talk",
  voiceNeedsBrowser: () => /(^|\\s)NostrVaultLinux\\//.test(navigator.userAgent),
  voiceHandoffUrl: ref => "https://nostrvault.app/vault/#/group/" + encodeURIComponent(ref),
  openVoiceInBrowser: ref => { try { window.open(window.nvHandoff.voiceHandoffUrl(ref), "_blank", "noopener") } catch (e) {} },
};"""
path = sys.argv[1]
js = open(sys.argv[2]).read() if len(sys.argv) > 2 else STAND_IN
loader = importlib.machinery.SourceFileLoader("nv_desktop", path)
spec = importlib.util.spec_from_loader("nv_desktop", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
from gi.repository import GLib, Gtk  # noqa: E402

if not Gtk.init_check()[0]:
    print("voice-handoff-probe: no display", file=sys.stderr)
    sys.exit(1)

launched = []
m.nv_heal.launch_uri = lambda uri: launched.append(uri)

PAGE = """<!doctype html><button id="join">Join</button><script>%s</script><script>
window.nvTap = (as) => {
  const h = window.nvHandoff;
  if (as === "webrtc") window.RTCPeerConnection = function () {};
  if (as === "browser") Object.defineProperty(navigator, "userAgent", { configurable: true, value: navigator.userAgent.replace(/ ?NostrVaultLinux\\/\\S*/, "") });
  const r = { ua: /(^|\\s)NostrVaultLinux\\//.test(navigator.userAgent), rtc: typeof RTCPeerConnection === "function" ? "present" : "none",
              needs: h.voiceNeedsBrowser(), url: h.voiceHandoffUrl(h.ref) };
  document.getElementById("join").onclick = () => { if (h.voiceNeedsBrowser()) h.openVoiceInBrowser(h.ref) };
  document.getElementById("join").click();
  return JSON.stringify(r);
};
</script>""" % js.replace("</script", "<\\/script")

m.nv_port.held = lambda *_a: True  # this page stands in for the vault's: no one holds its port (nv_port.py)
app = m.App()
app.register(None)
app.make_window()
view = app.view
loop = GLib.MainLoop()
out = {}


def run(code, then):
    def done(v, res, _d):
        try:
            then(v.run_javascript_finish(res).get_js_value().to_string())
        except GLib.Error as e:
            out["err"] = e.message
            loop.quit()
    view.run_javascript(code, None, done, None)


def tapped(s):
    out.update(json.loads(s))
    GLib.timeout_add(1500, webrtc)  # the new-window policy decision comes back through the main loop


def webrtc():
    out["launched"] = list(launched)
    del launched[:]
    run("nvTap('webrtc')", lambda _s: GLib.timeout_add(1500, control))
    return False


def control():
    out["webrtc"] = list(launched)
    del launched[:]
    run("nvTap('browser')", control_tapped)
    return False


def control_tapped(s):
    out["control_ua"] = json.loads(s)["ua"]  # still marked: the control would prove nothing
    GLib.timeout_add(1500, finish)


def finish():
    out["control"] = list(launched)
    loop.quit()
    return False


def loaded(_v, ev):
    if ev == m.WebKit2.LoadEvent.FINISHED and "started" not in out:
        out["started"] = True
        run("nvTap('window')", tapped)


view.connect("load-changed", loaded)
view.load_html(PAGE, app.origin() + "/")
GLib.timeout_add_seconds(60, lambda: (out.setdefault("err", "timed out"), loop.quit()))
loop.run()
if "needs" not in out:
    print("voice-handoff-probe:", out.get("err"), file=sys.stderr)
    sys.stdout.flush()
    os._exit(1)
print("UA " + ("yes" if out["ua"] else "no"))
print("RTC " + out["rtc"])
print("NEEDS " + str(out["needs"]).lower())
for u in out.get("launched", []):
    print("LAUNCH " + u)
print("WEBRTC " + (" ".join(out.get("webrtc", [])) or "none"))
print("CONTROL " + ("still marked as the window" if out.get("control_ua", True) else " ".join(out.get("control", [])) or "none"))
sys.stdout.flush()
good = out.get("launched") == [out["url"]] == out.get("webrtc") and out.get("control_ua") is False and not out.get("control")
os._exit(0 if good else 1)
