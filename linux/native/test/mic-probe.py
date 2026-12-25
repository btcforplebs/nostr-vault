"""Can the desktop window's own web view get the mic, as a voice room does?
  python3 -I mic-probe.py <path to nostr-vault-desktop>     (inside a Flatpak: python3 -I - <path> < mic-probe.py)
Loads the window's script as a module, builds its window (make_window: the same web view, settings and permission
handler), loads a page at the vault's origin and calls navigator.mediaDevices.getUserMedia({audio: true}). Then it
reads the track's sound (Web Audio, up to 10 s) and puts the track in an RTCPeerConnection offer, as LiveKit does.
Prints one line per result:
  GUM ok <track label> | GUM fail <error name>
  LEVEL <peak 0..1>                 (the loudest sample heard; a sine source gives well above 0)
  RTC ok | RTC none | RTC fail <error>   (none: this WebKitGTK has no RTCPeerConnection)
Never asks for video: the window gives the mic alone. Needs a display and a sound server (mic-test.sh starts a fake
one). Exits 0 if getUserMedia succeeded, 1 if not."""
import importlib.machinery
import importlib.util
import json
import os
import sys

path = sys.argv[1]
loader = importlib.machinery.SourceFileLoader("nv_desktop", path)
spec = importlib.util.spec_from_loader("nv_desktop", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
from gi.repository import GLib, Gtk, WebKit2  # noqa: E402

if not Gtk.init_check()[0]:
    print("mic-probe: no display", file=sys.stderr)
    sys.exit(1)

PAGE = """<!doctype html><p>mic</p><script>
window.nvMic = null;
(async () => {
  const r = {};
  let stream;
  try {
    stream = await navigator.mediaDevices.getUserMedia({audio: true});
    const t = stream.getAudioTracks()[0];
    r.gum = "ok " + (t ? t.label + " " + t.readyState + (t.muted ? " muted" : "") : "no track");
  } catch (e) { r.gum = "fail " + (e && e.name) + ": " + (e && e.message); window.nvMic = r; return; }
  try {
    const ctx = new AudioContext();
    const an = ctx.createAnalyser();
    ctx.createMediaStreamSource(stream).connect(an);
    const mute = ctx.createGain();  // the graph only runs toward the speakers: silently, through a 0 gain
    mute.gain.value = 0;
    an.connect(mute).connect(ctx.destination);
    const buf = new Float32Array(an.fftSize);
    let peak = 0;
    for (let i = 0; i < 100 && peak < 0.01; i++) {  // up to 10 s: WebKitGTK 2.54's capture takes a few to start
      await new Promise(ok => setTimeout(ok, 100));
      an.getFloatTimeDomainData(buf);
      for (const v of buf) peak = Math.max(peak, Math.abs(v));
    }
    r.level = peak.toFixed(3) + " (" + ctx.state + ")";
  } catch (e) { r.level = "fail " + e; }
  if (typeof RTCPeerConnection === "undefined") { r.rtc = "none"; }
  else {
    try {
      const pc = new RTCPeerConnection();
      for (const t of stream.getTracks()) pc.addTrack(t, stream);
      const o = await pc.createOffer();
      r.rtc = /m=audio/.test(o.sdp) ? "ok" : "fail no m=audio in the offer";
      pc.close();
    } catch (e) { r.rtc = "fail " + e; }
  }
  window.nvMic = r;
})();
</script>"""

m.nv_port.held = lambda *_a: True  # this page stands in for the vault's: no one holds its port (nv_port.py)
app = m.App()
app.register(None)  # runs its start-up (tray, actions) as a real launch does
app.make_window()
view = app.view
loop = GLib.MainLoop()
out = {}


def got(v, res, _data):
    try:
        s = v.run_javascript_finish(res).get_js_value().to_string()
    except GLib.Error as e:
        out["err"] = e.message
        loop.quit()
        return
    if s and s not in ("null", "undefined"):  # not yet: the page's script is still running
        out.update(json.loads(s))
        loop.quit()


def poll():
    view.run_javascript("JSON.stringify(window.nvMic)", None, got, None)
    return True


view.load_html(PAGE, app.origin() + "/")  # the vault's origin: the only one the window gives the mic
GLib.timeout_add(500, poll)
GLib.timeout_add_seconds(60, lambda: (out.setdefault("err", "timed out"), loop.quit()))
loop.run()
if "gum" not in out:
    print("mic-probe:", out.get("err"), file=sys.stderr)
    os._exit(1)
print("GUM " + out["gum"])
if "level" in out:
    print("LEVEL " + out["level"])
if "rtc" in out:
    print("RTC " + out["rtc"])
sys.stdout.flush()  # os._exit skips it
os._exit(0 if out["gum"].startswith("ok") else 1)
