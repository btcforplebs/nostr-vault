"""The window's ties to the desktop (nv_shell.py), in a real window: alerts, saved files, links, the unread count.
  python3 -I shell-probe.py <path to nostr-vault-desktop> [control]     (inside a Flatpak: python3 -I - <path> < shell-probe.py)
Loads the window's script as a module and shows it a page of its own at the vault's origin. Prints "SHELL {json}":
  alerts     Notification.permission in the first window, and in the one opened after a close
  saved      two downloads of the same name: each file's name and text, as they ended up in Downloads
  notices    what the window said about them
  titles     the window's title with 3 new in the page's title, with none, and the tray's label for each
  link       the page's address after "nostr-vault-desktop nostr:…" is launched, as a browser would launch it
With "control", the window doesn't hand WebKit the alert permission back: the window opened again must have lost it, or
this can't tell. Needs a display and D-Bus. A Flatpak's downloads ask where first, so `saved` stays empty there."""
import http.server
import importlib.machinery
import importlib.util
import json
import os
import subprocess
import sys
import threading

path = sys.argv[1]
control = "control" in sys.argv[2:]
loader = importlib.machinery.SourceFileLoader("nv_desktop", path)
spec = importlib.util.spec_from_loader("nv_desktop", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
from gi.repository import GLib, Gtk  # noqa: E402

if not Gtk.init_check()[0]:
    print("shell-probe: no display", file=sys.stderr)
    sys.exit(1)


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        body = b"<!doctype html><title>Nostr Vault</title><p>shell"
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *_a):
        pass


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
threading.Thread(target=srv.serve_forever, daemon=True).start()
PORT = srv.server_address[1]
m.vault_port = lambda _env: PORT
m.nv_port.held = lambda *_a: True  # and the one who should hold the port (nv_port.py)
m.service_state = lambda: "active"
m.read_env = lambda: {"NV_OWNER": "npub1probe", "NV_PORT": str(PORT)}
if control:
    m.nv_shell.allow_alerts = lambda *_a: None


class Tray:
    label = ""

    def set_label(self, text, _guide):
        self.label = text

    def set_title(self, _text):
        pass


out = {"alerts": [], "saved": {}, "notices": [], "titles": [], "link": ""}
app = m.App()
app.start_flatpak_vault = lambda: None
app.register(None)
app.indicator = Tray()  # as if the tray were up: closing the window keeps the app running
app.restart_as_tray = lambda: False
app.notify = lambda title, body: out["notices"].append(title)
loop = GLib.MainLoop()


def wait(ms):
    GLib.timeout_add(ms, lambda: (loop.quit(), False)[1])
    loop.run()


def js(code):
    got = {}

    def done(v, res, _d):
        try:
            got["v"] = v.run_javascript_finish(res).get_js_value().to_string()
        except GLib.Error as e:
            got["v"] = "error: " + e.message
        loop.quit()
    app.view.run_javascript(code, None, done, None)
    loop.run()
    return got["v"]


def until(check, tries=40):
    for _ in range(tries):
        v = check()
        if v:
            return v
        wait(250)
    return check()


def open_window():
    app.show("feed")
    until(lambda: app.page == "vault" and js("document.readyState + location.hash") == "complete#/feed")


GLib.timeout_add_seconds(100, lambda: (print("shell-probe: timed out", json.dumps(out), file=sys.stderr, flush=True), os._exit(1)))
open_window()
js("Notification.requestPermission(); 1")
until(lambda: js("Notification.permission") == "granted")
out["alerts"].append(js("Notification.permission"))

for title in ("(3) Nostr Vault", "Nostr Vault"):
    js(f"document.title = {json.dumps(title)}; 1")
    until(lambda t=title: app.window.get_title() == t, 12)
    out["titles"].append([app.window.get_title(), app.indicator.label])

if not m.fp:
    for text in ("one", "two"):
        said = len(out["notices"])
        js("(() => { const a = document.createElement('a'); a.href = URL.createObjectURL(new Blob([%s])); "
           "a.download = 'nv-probe.zip'; document.body.append(a); a.click(); return 1 })()" % json.dumps(text))
        until(lambda n=said: len(out["notices"]) > n)
    folder = m.nv_shell.downloads_folder()
    for name in sorted(os.listdir(folder)):
        if name.startswith("nv-probe"):
            with open(os.path.join(folder, name), encoding="utf-8") as f:
                out["saved"][name] = f.read()
            os.unlink(os.path.join(folder, name))

js("document.title = '(5) Nostr Vault'; 1")
until(lambda: app.indicator.label == "5", 12)
app.close_window()
app.stop_restart_timer()
out["titles"].append(["closed", app.indicator.label])
wait(2500)
open_window()
out["alerts"].append(js("Notification.permission"))

LINK = "nostr:npub1" + "q" * 58
p = subprocess.Popen([sys.executable, "-I", path, LINK], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
until(lambda: "open" in js("location.hash"))
out["link"] = js("location.hash")
p.wait(20)
print("SHELL " + json.dumps(out), flush=True)
os._exit(0)
