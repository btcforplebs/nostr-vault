"""A locked key saved to a file from the real window, through the desktop's own save dialog: in a Flatpak, the only way
out of the sandbox. key-window-flatpak.sh runs it and works the dialog.
  python3 -I key-window-backup.py <path to nostr-vault-desktop>
Says "PUBKEY <hex>", then "DIALOG" when the dialog is asked for, then PASS or FAIL. Keys are made up here."""
import importlib.machinery
import importlib.util
import os
import sys
import time

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
sys.dont_write_bytecode = True
loader.exec_module(m)
from gi.repository import GLib, Gtk  # noqa: E402

PW = "a password for tests"
if m.fp:
    m.fp.setup(os.environ["NV_TEST_NPUB"], m.read_env())
app = m.App()
app.register(None)
app.show("feed")


def spin(until, wait=40):
    end = time.monotonic() + wait
    while not until():
        if time.monotonic() > end:
            s = app.bridge.screens and app.bridge.screens.current
            print("FAIL: waited too long at", s and s.get_title(), s and [w.get_text() for w in inside(s, Gtk.Label)], flush=True)
            os._exit(1)
        Gtk.main_iteration_do(False)
        time.sleep(0.002)


def inside(w, kind):
    out = [w] if isinstance(w, kind) else []
    for c in w.get_children() if isinstance(w, Gtk.Container) else []:
        out += inside(c, kind)
    return out


def words():
    return [w.get_text() for w in inside(app.bridge.screens.current, Gtk.Label)]


def button(text):
    return next(b for b in inside(app.bridge.screens.current, Gtk.Button) if b.get_label() == text)


spin(lambda: app.page == "vault")
app.bridge.start()
screens, done = app.bridge.screens, []
pubkey = screens.keys.make(PW).pubkey
print("PUBKEY", pubkey, flush=True)
screens.under(m.nv_bridge.Ask("1" * 32, True, print), screens.back_up)(pubkey, lambda _none: done.append(1))
spin(lambda: screens.current is not None)
inside(screens.current, Gtk.Entry)[0].set_text(PW)
button("Continue").clicked()
spin(lambda: screens.current.get_title() == "Your locked key")
GLib.timeout_add(500, lambda: print("DIALOG", flush=True))
button("Save it to a file…").clicked()  # comes back when the dialog is closed
spin(lambda: any(t.startswith("Saved as ") or "couldn't be saved" in t for t in words()))
said = next(t for t in words() if t.startswith("Saved as ") or "couldn't be saved" in t)
print("PASS:" if said.startswith("Saved as ") else "FAIL:", "the app says:", said, flush=True)
button("Done").clicked()
spin(lambda: done)
app.bridge.close()
os._exit(0)
