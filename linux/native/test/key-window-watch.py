"""key-window-test.sh's "stopped": the installed window, saying "PAGE <what it shows>" each time that changes, and doing
what $XDG_RUNTIME_DIR/do says (close-and-open, quit).
  python3 -I key-window-watch.py <path to nostr-vault-desktop>"""
import importlib.machinery
import importlib.util
import os
import sys

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
sys.dont_write_bytecode = True
loader.exec_module(m)
from gi.repository import GLib  # noqa: E402

app, said, orders = m.App(), [None], os.path.join(os.environ["XDG_RUNTIME_DIR"], "do")


def look():
    if app.page != said[0]:
        said[0] = app.page
        print(f"PAGE {app.page}", flush=True)
    try:
        with open(orders, encoding="ascii") as f:
            order = f.read().strip()
        os.unlink(orders)
    except OSError:
        return True
    if order == "close-and-open":
        app.indicator = app.indicator or type("Tray", (), {"set_label": lambda *_a: None, "set_title": lambda *_a: None})()
        app.restart_as_tray = lambda: False
        app.close_window()
        GLib.timeout_add(1500, lambda: app.show("feed") and False)
    elif order == "quit":
        app.quit()
    return True


GLib.timeout_add(300, look)
sys.exit(app.run([sys.argv[1], "--open", "feed"]))
