"""key-window-test.sh's "crash": the real window with a key made and its password typed again, then a crash.
  python3 -I key-window-crash.py <path to nostr-vault-desktop> <file for what to search for>
The key and the password are made up here and written only to that file, for the search."""
import importlib.machinery
import importlib.util
import os
import secrets
import signal
import sys
import time

loader = importlib.machinery.SourceFileLoader("nv_desktop", sys.argv[1])
m = importlib.util.module_from_spec(importlib.util.spec_from_loader("nv_desktop", loader))
sys.dont_write_bytecode = True
loader.exec_module(m)
from gi.repository import Gtk  # noqa: E402

password = "typed-" + secrets.token_hex(12)
if m.fp:
    m.fp.setup(os.environ["NV_TEST_NPUB"], m.read_env())
app = m.App()
app.register(None)
app.show("feed")


def spin(until, wait=40):
    end = time.monotonic() + wait
    while not until():
        if time.monotonic() > end:
            print("FAIL: waited too long", flush=True)
            os._exit(1)
        Gtk.main_iteration_do(False)
        time.sleep(0.002)


def inside(w, kind):
    out = [w] if isinstance(w, kind) else []
    for c in w.get_children() if isinstance(w, Gtk.Container) else []:
        out += inside(c, kind)
    return out


def click(text):
    next(b for b in inside(app.bridge.screens.current, Gtk.Button) if b.get_label() == text).clicked()


def type_in():
    for e in inside(app.bridge.screens.current, Gtk.Entry):
        e.set_text(password)


spin(lambda: app.page == "vault")
app.bridge.start()
screens, saved = app.bridge.screens, []
screens.under(m.nv_bridge.Ask("0" * 32, True, print), screens.add)(saved.append)
click("Make a new key")
type_in()
click("Make my key")
spin(lambda: screens.current.get_title() == "Save your secret key")
click("Show")
nsec = next(w.get_text() for w in inside(screens.current, Gtk.Label) if w.get_text().startswith("nsec1"))
with open(sys.argv[2], "w", encoding="ascii") as f:
    f.write(f"password {password}\nkey {nsec}\n")
inside(screens.current, Gtk.CheckButton)[0].set_active(True)
click("Continue")
spin(lambda: saved)

# Typed again, not sent: the moment the window holds it.
screens.under(m.nv_bridge.Ask("1" * 32, True, print), screens.back_up)(saved[0].pubkey, print)
spin(lambda: screens.current is not None and screens.current.get_title() == "Back up your key")
type_in()
spin(lambda: True)
kids = ["self"] + [str(p) for p in m.children()[0]]
seen = b""
for pid in kids:
    for name in ("cmdline", "environ"):
        try:
            with open(f"/proc/{pid}/{name}", "rb") as f:
                seen += f.read()
        except OSError:
            pass  # nv-signer can't be read at all, which is right
print("FAIL: in the arguments or environment" if password.encode() in seen or nsec.encode() in seen
      else f"PASS: not in the arguments or environment of the window and its {len(kids) - 1} children", flush=True)
print("READY", flush=True)
import faulthandler  # noqa: E402

assert faulthandler.is_enabled()  # as in the app: a crash writes its Python stack to window.log
os.kill(os.getpid(), signal.SIGSEGV)
time.sleep(5)
