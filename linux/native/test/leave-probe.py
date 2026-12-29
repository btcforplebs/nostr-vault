"""Closing or quitting asks before a filled-in form is lost (nv_close.py), in a real window.
  python3 -I leave-probe.py <path to nostr-vault-desktop>
Shows the window a page of its own at the vault's origin, with one text field that guards itself as the web app's forms
do (beforeunload while it isn't empty). Prints "LEAVE {json}": each case's outcome, and ok when all are as wanted:
  clean   nothing typed: closes without a question
  keep    typed, Close, Keep Editing: the window and the words stay
  quit    then Quit asks as well; Keep Editing again
  again   then Close and Quit while the question shows: one question, and it is the Quit that happens
  hung    a page that never answers: closes all the same
Needs a display; xdotool types into the field (a page nobody touched may not ask)."""
import http.server
import importlib.machinery
import importlib.util
import json
import subprocess
import sys
import threading

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
spec = importlib.util.spec_from_loader("nv_desktop", loader)
m = importlib.util.module_from_spec(spec)
loader.exec_module(m)
from gi.repository import GLib, Gtk  # noqa: E402

if not Gtk.init_check()[0]:
    print("leave-probe: no display", file=sys.stderr)
    sys.exit(1)
PAGE = b"""<!doctype html><title>Nostr Vault</title><input id=f autofocus style="position:fixed;inset:0;width:100%;height:100%">
<script>addEventListener("beforeunload", e => { if (f.value) { e.preventDefault(); e.returnValue = "" } })</script>"""


class Page(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        self.send_response(200)
        self.send_header("Content-Type", "text/html")
        self.send_header("Content-Length", str(len(PAGE)))
        self.end_headers()
        self.wfile.write(PAGE)

    def log_message(self, *_a):
        pass


srv = http.server.ThreadingHTTPServer(("127.0.0.1", 0), Page)
threading.Thread(target=srv.serve_forever, daemon=True).start()
PORT = srv.server_address[1]
m.vault_port = lambda _env: PORT
m.nv_port.held = lambda *_a: True  # this page stands in for the vault's: no one holds its port (nv_port.py)
m.service_state = lambda: "active"
m.read_env = lambda: {"NV_OWNER": "npub1probe", "NV_PORT": str(PORT)}
app = m.App()
app.register(None)
app.indicator = type("Tray", (), {"set_label": lambda *_a: None, "set_title": lambda *_a: None})()
app.restart_as_tray = lambda: False
out, quits = {}, []
app.quit = lambda *_a: quits.append(1)
ctx = GLib.MainContext.default()


def until(cond, seconds):
    end = GLib.get_monotonic_time() + int(seconds * 1e6)
    tick = GLib.timeout_add(50, lambda: True)
    while not cond() and GLib.get_monotonic_time() < end:
        ctx.iteration(True)
    GLib.source_remove(tick)
    return bool(cond())


def js(code):
    got = []
    app.view.run_javascript(code, None, lambda v, r, _d: got.append(v.run_javascript_finish(r).get_js_value().to_string()), None)
    until(lambda: got, 5)
    return got[0] if got else None


def open_page(text=""):
    app.show("feed")
    if not until(lambda: app.view and app.page == "vault" and not app.view.is_loading() and (app.view.get_uri() or "").startswith(app.origin()), 60):
        raise SystemExit("leave-probe: the page never loaded")
    until(lambda: False, 1)
    if text:
        app.window.present()
        app.view.grab_focus()
        js("f.focus()")
        x, y = app.window.get_window().get_origin()[1:]
        subprocess.run(["xdotool", "mousemove", str(x + 200), str(y + 200), "click", "1"], check=True)
        until(lambda: False, 0.5)
        subprocess.run(["xdotool", "type", text], check=True)
        if not until(lambda: js("f.value") == text, 10):
            raise SystemExit("leave-probe: the words weren't typed")


def act(name):
    app.lookup_action(name).activate(None)


def question(seconds=5):
    return until(lambda: app.closer.box is not None, seconds)


def answer(response):
    app.closer.box.response(response)


open_page()
app.window.close()  # its close button
out["clean"] = until(lambda: app.window is None or app.closer.box, 10) and app.window is None

open_page("half a form")
act("close")
asked = question()
if asked:
    answer(Gtk.ResponseType.CANCEL)
until(lambda: False, 4)  # past NO_ANSWER_S
out["keep"] = asked and app.window is not None and js("f.value") == "half a form"

act("quit")
asked = question()
if asked:
    answer(Gtk.ResponseType.CANCEL)
until(lambda: False, 4)
out["quit"] = asked and not quits and app.window is not None and js("f.value") == "half a form"

act("close")
asked = question()
first = app.closer.box
act("quit")
until(lambda: False, 1)
one = asked and app.closer.box is first
if one:
    answer(Gtk.ResponseType.YES)
out["again"] = one and until(lambda: quits, 6) and app.window is not None  # this probe's quit() only counts
if app.window is not None:
    app.close_window()

open_page("words")
app.view.run_javascript("for (;;) {}", None, None, None)
until(lambda: False, 1)
act("close")
out["hung"] = until(lambda: app.window is None, 12)
out["ok"] = all(out.values())
print("LEAVE " + json.dumps(out), flush=True)
sys.exit(0 if out["ok"] else 1)
