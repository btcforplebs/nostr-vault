"""The tray's "something new" (nv_alerts.py) with a real window: quiet while it is open, one alert per burst once it is
closed, a click opens it, and nothing once the web app says alerts are off.
  python3 -I - <path to nostr-vault-desktop> < alerts-probe.py      (with alerts-daemon.py on the same session bus)
Prints a line per step ("ALERTS <step>") around what the daemon prints, and at the end whether the click opened a window.
The web app is a page of the probe's own, which says what web-vault/src/net/notify-window.js says."""
import http.server
import importlib.machinery
import importlib.util
import json
import os
import sys
import tempfile
import threading
import time

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
loader.exec_module(m)
from gi.repository import GLib, Gtk  # noqa: E402

if not Gtk.init_check()[0]:
    sys.exit("alerts-probe: no display")
A = m.nv_alerts
A.POLL_S, A.GAP_S = 1, 5
want = {"on": True, "mentions": True, "replies": True, "dms": True}


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        body = ("<!doctype html><title>Nostr Vault</title><p>alerts<script>window.webkit.messageHandlers.nvAlerts.postMessage("
                + json.dumps(json.dumps(want)) + ")</script>").encode()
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
tmp = tempfile.mkdtemp()
m.vault_port = lambda _env: PORT
m.nv_port.held = lambda *_a: True  # and the one who should hold the port (nv_port.py)
m.service_state = lambda: "active"
m.read_env = lambda: {"NV_OWNER": "npub1probe", "NV_PORT": str(PORT)}
A.news_file = lambda *_a: tmp + "/news.json"
A.state_file = lambda: tmp + "/alerts.json"


class Tray:
    def set_label(self, *_a):
        pass

    def set_title(self, *_a):
        pass


app = m.App()
app.start_flatpak_vault = lambda: None
app.restart_as_tray = lambda: (setattr(app, "restart_timer", 0), False)[1]
m.RESTART_AFTER_CLOSE_S = 1
app.register(None)
app.indicator = Tray()
loop = GLib.MainLoop()


def wait(s):
    GLib.timeout_add(int(s * 1000), lambda: (loop.quit(), False)[1])
    loop.run()


def say(step):
    print("ALERTS " + step, flush=True)


def news(kind="mentions"):
    with open(tmp + "/news.json.tmp", "w") as f:
        json.dump({"v": 1, "mentions": 0, "replies": 0, "dms": 0, kind: int(time.time())}, f)
    os.replace(tmp + "/news.json.tmp", tmp + "/news.json")


def until(what, s=30):
    end = time.monotonic() + s
    while time.monotonic() < end and not what():
        wait(0.2)
    return what()


app.show(None)
if not until(lambda: app.alerts.state.get("on") is True):
    say("the page's choice never arrived")
say("open")
news()
wait(3)
app.close_window()
say("closed")
wait(3.5)
news("dms")
wait(3)
say("more")
news("replies")
wait(1.2)
say("later")
opened = until(lambda: app.window is not None, 12)
say(f"clicked {opened}")


def there():
    return app.page == "vault" and (app.view.get_uri() or "").startswith(app.origin() + "/") and not app.view.is_loading()


def missed(what):
    say(f"{what} (page {app.page}, address {app.view and app.view.get_uri()}, loading {app.view and app.view.is_loading()})")


if opened and not until(there):  # nobody touched it: that window would be blank for its owner too
    missed("the clicked window's page never loaded")
want["on"] = False
if opened:
    app.view.reload()
if not until(lambda: app.alerts.state.get("on") is False):
    missed("the page's off never arrived")
app.close_window()
say("off")
wait(2.5)
news("dms")
wait(3)
say("end")
